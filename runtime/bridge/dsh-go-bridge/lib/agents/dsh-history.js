// DSH's ACP list omits metadata and session/resume does not replay the conversation.
// Only read the requested session directories. Never use client-supplied ids as paths.
import { createReadStream } from 'node:fs';
import { readdir, stat } from 'node:fs/promises';
import { join } from 'node:path';
import { pipeline } from 'node:stream';
import { StringDecoder } from 'node:string_decoder';
import * as zlib from 'node:zlib';

async function entries(dir) {
  return readdir(dir, { withFileTypes: true }).catch(() => []);
}

export async function* dshLogs(home, ids) {
  const root = join(home, 'sessions');
  for (const project of await entries(root)) {
    if (!project.isDirectory()) continue;
    const folder = join(root, project.name);
    for (const session of await entries(folder)) {
      if (!session.isDirectory() || !ids.has(session.name)) continue;
      const dir = join(folder, session.name);
      const file = (await entries(dir)).find(item => item.isFile() && /^session\.v4\.jsonl(?:\.zstd)?$/.test(item.name));
      if (file) yield [session.name, join(dir, file.name)];
    }
  }
}

const textOf = blocks => blocks.filter(b => b.type === 'text').map(b => b.text).join('');

function message({ type, data: d, seq }) {
  switch (type) {
    case 'turn/start':
      return { type: 'turn.start', turn: d.turn };
    case 'turn/end':
      return { type: 'turn.end', turn: d.turn, reason: d.reason ?? { kind: 'completed' } };
    case 'user/message': {
      if (d.source?.kind && d.source.kind !== 'user') break;
      const text = textOf(d.content);
      if (text.trim()) return { type: 'user.message', id: d.id ?? `dsh:${seq}`, text, source: 'user' };
      break;
    }
    case 'assistant/message': {
      const blocks = d.message.content.filter(b => b.type === 'text' || b.type === 'reasoning')
        .map(({ type, text }) => ({ type, text }));
      if (blocks.length) return { type: 'assistant.message', attemptId: d.message.id ?? `dsh:${seq}`, blocks, canonical: true, model: d.message.source?.model };
      break;
    }
    case 'tool/call':
      return { type: 'tool.call', callId: d.callId, name: d.name, turn: d.turn,
        argsJson: typeof d.arguments === 'string' ? d.arguments : JSON.stringify(d.arguments ?? {}) };
    case 'tool/result':
      return { type: 'tool.result', callId: d.message.toolCallId ?? d.message.source?.callId,
        text: textOf(d.message.content), isError: d.message.isError === true, turn: d.turn };
  }
}

/** Not readline inside a pipeline: when its reader stops early or throws, that fails again where nobody can catch it. */
async function* linesOf(file, compressed) {
  const raw = createReadStream(file);
  // Whatever goes wrong comes out of the loop below; stopping it closes both.
  const source = compressed ? pipeline(raw, zlib.createZstdDecompress(), () => {}) : raw;
  const decoder = new StringDecoder('utf8');
  let rest = '';
  for await (const chunk of source) {
    const lines = (rest + decoder.write(chunk)).split(/\r?\n/);
    rest = lines.pop();
    yield* lines;
  }
  rest += decoder.end();
  if (rest) yield rest;
}

export async function readDshLog(file, id, limit) {
  let header, title, firstPrompt, openTurn, hasEarlier = false;
  const events = [];
  function trimTurns() {
    if (events.length <= limit) return;
    const cut = events.findLastIndex((item, i) => i <= events.length - limit && item.type === 'turn.start');
    if (cut > 0) {
      hasEarlier = true;
      events.splice(0, cut);
    }
  }
  const compressed = file.endsWith('.zstd');
  if (compressed && !zlib.createZstdDecompress) return;
  try {
    // Consecutive zstd frames form one JSONL stream. A frame boundary need not end a line.
    for await (const line of linesOf(file, compressed)) {
      if (!header) {
        header = JSON.parse(line);
        if (header.id !== id || header.origin === 'subagent') { header = undefined; return; }
        continue;
      }
      if (!limit && !line.includes('"session/title"') && (firstPrompt || !line.includes('"user/message"'))) continue;
      const record = JSON.parse(line);
      if (record.type === 'session/title') {
        title = record.data.title;
        continue;
      }
      const event = message(record);
      if (!event) continue;
      if (event.type === 'user.message') firstPrompt ??= event.text;
      if (!limit) continue;
      if (event.type === 'turn.start') openTurn = event.turn;
      if (event.type === 'turn.end') openTurn = undefined;
      events.push({ ...event, time: record.time });
      if (event.type === 'turn.end') trimTurns();
    }
  } catch { return; } // A missing, corrupt or concurrently replaced log is not an empty conversation.
  if (!header) return;
  if (openTurn !== undefined) {
    events.push({ type: 'turn.end', turn: openTurn, reason: { kind: 'interrupted' } });
    trimTurns();
  }
  if (title && limit) events.unshift({ type: 'session.title', title });
  return { title, firstPrompt, createdAt: header.createdAt, events, hasEarlier };
}

export async function dshPreview(home, id, limit = 200) {
  for await (const [, file] of dshLogs(home, new Set([id]))) {
    const page = await readDshLog(file, id, limit);
    if (page) return page;
  }
}
