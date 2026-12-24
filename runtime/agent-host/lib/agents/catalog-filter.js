// Post-processing for backend.catalog.list() rows before hub.sessions() caches and publishes them:
//   1. Non-positive or non-finite timestamps become undefined so clients never display 1970-01-01.
//   2. acp:dsh rows are enriched from local DSH storage (archived/blank filtering, title, timestamps,
//      model) because upstream @deepseek-ai/dsh-acp session/list only returns {sessionId, cwd}.
//   3. All-projects ACP listings drop one-shot sessions whose cwd is under a system temp root and
//      no longer exists on disk (never normal project dirs, never still-existing dirs).
import { readFile, stat } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { join, posix } from 'node:path';
import { dshLogs, readDshLog } from './dsh-history.js';

const MAX_PROMPT_TITLE_CHARS = 80;
const POSIX_TEMP_ROOTS = ['/tmp', '/private/tmp', '/var/folders', '/private/var/folders'];
const WINDOWS_APPDATA_TEMP = /^[a-z]:\/(?:[^/]+\/)*appdata\/local\/temp\/./i;
const WINDOWS_DRIVE = /^[a-z]:\//i;

export function positiveTimestamp(value) {
  return typeof value === 'number' && Number.isFinite(value) && value > 0 ? value : undefined;
}

function trimmedString(value) {
  return typeof value === 'string' ? value.trim() : '';
}

function firstLineTitle(value) {
  const raw = typeof value === 'string' ? value : typeof value?.text === 'string' ? value.text : '';
  const line = raw.trim().split(/\r?\n/, 1)[0]?.trim() ?? '';
  if (!line) return '';
  const chars = Array.from(line);
  return chars.length > MAX_PROMPT_TITLE_CHARS
    ? `${chars.slice(0, MAX_PROMPT_TITLE_CHARS - 1).join('')}…`
    : line;
}

function modelNameOf(value) {
  const raw = typeof value === 'string' ? value : typeof value?.model === 'string' ? value.model : '';
  return raw.trim() || undefined;
}

function normalizePathForMatch(value) {
  if (typeof value !== 'string') return '';
  const trimmed = value.trim();
  if (!trimmed) return '';
  const normalized = posix.normalize(trimmed.replace(/\\/g, '/'));
  return normalized.length > 1 ? normalized.replace(/\/+$/, '') : normalized;
}

function isDescendantPath(candidate, root) {
  if (!candidate || !root || root === '/') return false;
  const ignoreCase = process.platform === 'win32' || WINDOWS_DRIVE.test(candidate) || WINDOWS_DRIVE.test(root);
  const path = ignoreCase ? candidate.toLowerCase() : candidate;
  const base = ignoreCase ? root.toLowerCase() : root;
  return path.startsWith(`${base}/`);
}

export function isUnderTempRoot(cwd, tempRoots) {
  const normalized = normalizePathForMatch(cwd);
  if (!normalized) return false;
  if (tempRoots !== undefined) {
    for (const root of tempRoots) {
      if (isDescendantPath(normalized, normalizePathForMatch(root))) return true;
    }
    return false;
  }
  for (const root of [tmpdir(), ...POSIX_TEMP_ROOTS]) {
    if (isDescendantPath(normalized, normalizePathForMatch(root))) return true;
  }
  return WINDOWS_APPDATA_TEMP.test(normalized);
}

async function readJsonSafe(file) {
  try {
    return JSON.parse(await readFile(file, 'utf8'));
  } catch {
    return undefined;
  }
}

async function fillDshMetadata(home, rows, cache) {
  const missing = new Map(rows.filter(r => !r.title || !r.createdAt || !r.updatedAt).map(r => [r.id, r]));
  if (!missing.size) return;
  for await (const [id, file] of dshLogs(home, missing)) {
    const info = await stat(file).catch(() => undefined);
    if (!info) continue;
    let entry = cache.get(file);
    if (entry?.mtimeMs !== info.mtimeMs || entry.size !== info.size) {
      const log = await readDshLog(file, id);
      if (!log) continue;
      entry = { title: trimmedString(log.title) || firstLineTitle(log.firstPrompt), createdAt: positiveTimestamp(log.createdAt), mtimeMs: info.mtimeMs, size: info.size };
      cache.set(file, entry);
    }
    const row = missing.get(id);
    if (!row.title) row.title = entry.title;
    row.createdAt ??= entry.createdAt;
    row.updatedAt ??= Math.round(entry.mtimeMs);
    missing.delete(id);
    if (!missing.size) break;
  }
}

export function dshStoreHome(configured) {
  return configured?.trim() || process.env.DSH_HOME?.trim() || join(homedir(), '.dsh');
}

async function enrichDshRows(rawRows, home, cache) {
  if (rawRows.length === 0) return [];
  const workspace = await readJsonSafe(join(home, 'storages', 'workspace.json'));
  const archived = new Set(
    Array.isArray(workspace?.global?.archivedSessionIds)
      ? workspace.global.archivedSessionIds.filter(id => typeof id === 'string')
      : [],
  );
  const projDir = join(home, 'storages', 'session_projcache', 'sessions');
  const enriched = await Promise.all(rawRows.map(async row => {
    if (archived.has(row.id)) return null;
    const safeId = typeof row.id === 'string' && row.id && row.id !== '.' && row.id !== '..' && !/[/\\]/.test(row.id);
    const cached = safeId ? await readJsonSafe(join(projDir, `${row.id}.json`)) : undefined;
    const record = cached?.record && typeof cached.record === 'object' ? cached.record : cached;
    const r = record?.rows;
    const firstPrompt = firstLineTitle(r?.titleInput?.val?.first);
    if (r?.sessionListMetadata?.val?.blank === true || (r?.sessionStats?.val?.turns === 0 && !firstPrompt)) {
      return null;
    }
    const title = trimmedString(r?.title?.val)
      || firstPrompt
      || (row.title?.source === 'fallback' ? '' : (row.title?.text ?? ''));
    const createdAt = positiveTimestamp(row.createdAt) ?? positiveTimestamp(record?.identity?.createdAt);
    const updatedAt = positiveTimestamp(r?.sessionListMetadata?.val?.lastPromptAt)
      ?? positiveTimestamp(r?.timeContext?.val?.lastMessageTime)
      ?? positiveTimestamp(record?.identity?.createdAt)
      ?? positiveTimestamp(row.updatedAt);
    const model = modelNameOf(r?.modelSelection?.val?.lastUsed)
      ?? modelNameOf(r?.compactionAnsweredRoute?.val?.model)
      ?? modelNameOf(row.model);
    return { id: row.id, title, cwd: row.cwd, createdAt, updatedAt, model };
  }));
  const kept = enriched.filter(row => row !== null);
  await fillDshMetadata(home, kept, cache);
  kept.sort((a, b) => {
    if (a.updatedAt === undefined && b.updatedAt === undefined) return 0;
    if (a.updatedAt === undefined) return 1;
    if (b.updatedAt === undefined) return -1;
    return b.updatedAt - a.updatedAt;
  });
  return kept;
}

async function isMissingDir(dir) {
  try {
    await stat(dir);
    return false;
  } catch (error) {
    return error?.code === 'ENOENT' || error?.code === 'ENOTDIR';
  }
}

async function dropDeadTempRows(rows, tempRoots) {
  const missingByCwd = new Map();
  const checkMissing = cwd => {
    let pending = missingByCwd.get(cwd);
    if (!pending) {
      pending = isMissingDir(cwd);
      missingByCwd.set(cwd, pending);
    }
    return pending;
  };
  const keep = await Promise.all(rows.map(async row => {
    if (!isUnderTempRoot(row.cwd, tempRoots)) return true;
    return !(await checkMissing(row.cwd));
  }));
  return rows.filter((_, index) => keep[index]);
}

function mapRow(row) {
  return {
    id: row.id,
    title: row.title?.text ?? '',
    cwd: row.cwd,
    createdAt: positiveTimestamp(row.createdAt),
    updatedAt: positiveTimestamp(row.updatedAt),
    model: row.model,
  };
}

export async function normalizeCatalogRows(rawRows, { backendId, cwd, dshHome, dshCache, tempRoots } = {}) {
  let rows = backendId === 'acp:dsh'
    ? await enrichDshRows(rawRows, dshStoreHome(dshHome), dshCache ?? new Map())
    : rawRows.map(mapRow);
  if (typeof backendId === 'string' && backendId.startsWith('acp:') && !cwd) {
    rows = await dropDeadTempRows(rows, tempRoots);
  }
  return rows;
}
