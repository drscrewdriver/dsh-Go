import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { createHash } from 'node:crypto';
import fs, { mkdtemp, mkdir, realpath, readFile, writeFile, symlink, rm } from 'node:fs/promises';
import { syncBuiltinESMExports } from 'node:module';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { Config, CREDENTIAL_SLOTS } from '../src/config.js';
import { installMedia } from '../src/index.js';
import { readReferences } from '../src/media-engine.js';
import { createBudgetLedger } from '../src/budget-ledger.js';
import { prepareImageStore } from '../src/storage.js';
import { createHttpTransport } from '../src/http.js';

const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aZ6sAAAAASUVORK5CYII=', 'base64');

async function wiringFixture(t, { userQuestions, approvalRequest, mode = 'danger-full-access' } = {}) {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-media-cua-'));
  const workspace = join(dir, 'workspace');
  await mkdir(workspace);
  const home = join(dir, 'home');
  const server = createServer(async (req, res) => {
    for await (const _ of req) { /* drain */ }
    res.setHeader('content-type', 'application/json');
    res.end(JSON.stringify({ data: [{ b64_json: PNG.toString('base64') }] }));
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const origin = `http://127.0.0.1:${server.address().port}`;
  const local = createHttpTransport({ allowLoopback: true });
  const parsed = Config({
    services: [{ id: 'office', enabled: true, keyRef: CREDENTIAL_SLOTS[0], models: 'gpt-image-2' }],
  });
  const config = {
    dshHome: home,
    services: { get: () => parsed.services.get() },
    defaults: { get: () => parsed.defaults.get() },
    limits: { get: () => parsed.limits.get() },
    budget: { get: () => parsed.budget.get() },
  };
  const registered = new Map();
  const effects = [];
  const assertActive = () => {};
  const session = { id: 'session-cua', header: { cwd: workspace } };
  const agent = { session, ctx: { fiber: { assertActive } } };
  const ctx = {
    fiber: { assertActive },
    get(key) { return key === 'userQuestions' ? userQuestions : undefined; },
    effect(cb) { const d = cb(); effects.push(d); return d; },
    on() { return () => {}; },
    jobs: { events: { subscribe() { return () => {}; } } },
    approval: { request: approvalRequest ?? (async () => 'rejected') },
    tools: {
      register(def) { registered.set(def.name, def); return () => registered.delete(def.name); },
    },
    systemPrompt: { section() { return () => {}; } },
    credentials: {
      async describe() { return { configured: true, writable: true }; },
      async resolve() { return { value: 'synthetic-key', source: 'fixture' }; },
    },
    sandboxPolicy: { resolve: () => ({ mode, workspaceRoot: workspace }) },
    workingDirectory: { ensure: async () => workspace, get: () => workspace },
    fs: {
      async resolve(path) { const c = await realpath(path); return { targetKey: c, displayPath: c }; },
      processPath: target => target.targetKey,
      processPathFromHostPath: path => resolve(path),
    },
  };
  const installed = installMedia(ctx, config, {
    engineOptions: { transport: (url, options) => local(origin + new URL(url).pathname, options) },
  });
  await installed.ready;
  t.after(async () => {
    await installed.dispose();
    for (const d of effects.reverse()) await d();
    server.closeAllConnections();
    await new Promise(r => server.close(r));
    await rm(dir, { recursive: true, force: true });
  });
  return {
    dir, workspace, home, registered,
    exec: () => ({ callId: 'call-cua', name: 'generate_image', agent, signal: new AbortController().signal }),
  };
}

test('CUA userQuestions channel approves billable generation even when approval.policy is never (#918)', async t => {
  let asked;
  let approvalCalled = 0;
  const f = await wiringFixture(t, {
    approvalRequest: async () => { approvalCalled += 1; return 'rejected'; },
    userQuestions: {
      async ask(req) {
        asked = req;
        return { answers: [{ id: req.questions[0].id, selected: [req.questions[0].intent.approve] }] };
      },
    },
  });
  const result = await f.registered.get('generate_image').execute({ prompt: '一只蓝猫' }, f.exec());
  assert.equal(approvalCalled, 0);
  assert.equal(asked.wait, undefined);
  assert.equal(asked.timeout, undefined);
  assert.equal(asked.questions.length, 1);
  assert.equal(asked.questions[0].multiSelect, undefined);
  assert.equal(asked.questions[0].intent.kind, 'approval');
  assert.equal(asked.questions[0].options.length, 2);
  assert.ok(asked.questions[0].detail.includes('不是报价或供应商扣费上限'));
  assert.equal(result.meta.status, 'done');
  assert.deepEqual(await readFile(result.meta.items[0].path), PNG);
});

test('CUA approval rejects deny, custom text, ASK_CANCELLED and DELEGATED_CALLER without falling back', async t => {
  for (const [label, ask] of [
    ['deny option', async req => ({ answers: [{ id: req.questions[0].id, selected: [req.questions[0].intent.reject] }] })],
    ['custom text with approve', async req => ({ answers: [{ id: req.questions[0].id, selected: [req.questions[0].intent.approve], custom: 'only if free' }] })],
    ['ASK_CANCELLED', async () => { throw Object.assign(new Error('dismissed'), { code: 'ASK_CANCELLED' }); }],
    ['DELEGATED_CALLER', async () => { throw Object.assign(new Error('subagent'), { code: 'DELEGATED_CALLER' }); }],
  ]) {
    await t.test(label, async t => {
      let approvalCalled = 0;
      const f = await wiringFixture(t, {
        approvalRequest: async () => { approvalCalled += 1; return 'allowed-once'; },
        userQuestions: { ask },
      });
      await assert.rejects(f.registered.get('generate_image').execute({ prompt: '蓝猫' }, f.exec()), { code: 'approval_required' });
      assert.equal(approvalCalled, 0);
    });
  }
});

test('falls back to ctx.approval.request only when userQuestions has NO_PROVIDER or BAD_INTENT', async t => {
  for (const code of ['NO_PROVIDER', 'BAD_INTENT']) {
    await t.test(code, async t => {
      let approvalCalled = 0;
      const f = await wiringFixture(t, {
        approvalRequest: async () => { approvalCalled += 1; return 'allowed-once'; },
        userQuestions: { async ask() { throw Object.assign(new Error(code), { code }); } },
      });
      const result = await f.registered.get('generate_image').execute({ prompt: '蓝猫' }, f.exec());
      assert.equal(approvalCalled, 1);
      assert.equal(result.meta.status, 'done');
    });
  }
});

test('danger-full-access allows canonical non-symlink reference images outside workspaceRoot (#1643)', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-media-ref-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const workspace = await realpath(await mkdir(join(dir, 'ws'), { recursive: true }).then(() => join(dir, 'ws')));
  const outside = join(dir, 'external.png');
  await writeFile(outside, PNG);
  const canonicalOutside = await realpath(outside);
  const link = join(dir, 'link.png');
  await symlink(canonicalOutside, link);

  const makeCtx = mode => ({
    signal: new AbortController().signal,
    authorizeWorkspace: async () => ({ cwd: workspace, workspaceRoot: workspace, mode }),
  });

  // workspace-write still rejects outside workspace
  await assert.rejects(readReferences([canonicalOutside], makeCtx('workspace-write')), { code: 'permission' });
  // danger-full-access accepts canonical regular image outside workspace
  const refs = await readReferences([canonicalOutside], makeCtx('danger-full-access'));
  assert.equal(refs.length, 1);
  assert.ok(refs[0].startsWith('data:image/png;base64,'));
  // danger-full-access still rejects symlinks
  await assert.rejects(readReferences([link], makeCtx('danger-full-access')), { code: 'permission' });
});

test('budget ledger outputDate uses Asia/Shanghai date matching day (#530)', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-media-tz-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  // 2026-10-28T17:00:00Z is 2026-10-29 01:00:00 in Asia/Shanghai.
  const ledger = createBudgetLedger(join(dir, 'budget'), { clock: () => Date.parse('2026-10-28T17:00:00Z') });
  const payload = { kind: 'image', prompt: 'test' };
  const paramsHash = createHash('sha256').update(JSON.stringify(payload)).digest('hex');
  const { record } = await ledger.reserve({
    rid: 'm_01234567-89ab-4cde-8012-3456789abcde',
    estimateMicros: 1_000_000,
    payload,
    request: {
      sessionId: 's1', serviceId: 'svc', modelId: 'm1', profile: 'ark-image',
      region: 'cn-beijing', baseUrl: 'https://ark.cn-beijing.volces.com', keyRef: 'TEST_KEY',
      cwd: '/work', workspaceRoot: '/work', paramsHash,
    },
  });
  assert.equal(record.day, '2026-10-29');
  assert.equal(record.outputDate, '2026-10-29');
});

test('stageDownloaded closes file handle before rename to avoid Windows EPERM/EBUSY (#3485)', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-media-win-rename-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const cwd = join(dir, 'work');
  await mkdir(cwd);
  const store = await prepareImageStore({
    authorizeWorkspace: async () => ({ cwd, workspaceRoot: cwd, mode: 'workspace-write' }),
    hostStateDir: join(dir, 'state'),
    signal: new AbortController().signal,
    rid: 'm_01234567-89ab-4cde-8012-3456789abcdf',
    date: '2026-12-21',
  });
  const part = join(store.stagingDirectory, '.media-download-test.part');
  const payload = Buffer.from('synthetic-mp4-bytes');
  await writeFile(part, payload);
  const receipt = {
    kind: 'private-download', path: part, bytes: payload.length,
    sha256: createHash('sha256').update(payload).digest('hex'),
  };
  await store.ownDownload(receipt);
  const events = [];
  const origOpen = fs.open;
  const origRename = fs.rename;
  const openMock = t.mock.method(fs, 'open', async function (path, ...args) {
    const h = await origOpen.call(this, path, ...args);
    if (path === part) {
      const origClose = h.close.bind(h);
      h.close = async () => { events.push('close'); return origClose(); };
    }
    return h;
  });
  const renameMock = t.mock.method(fs, 'rename', async function (src, dst) {
    if (src === part) events.push('rename');
    return origRename.call(this, src, dst);
  });
  syncBuiltinESMExports();
  try {
    await store.stageDownloaded(receipt, 'mp4');
  } finally {
    openMock.mock.restore();
    renameMock.mock.restore();
    syncBuiltinESMExports();
  }
  assert.ok(events.includes('close'));
  assert.ok(events.includes('rename'));
  assert.ok(events.lastIndexOf('close') < events.indexOf('rename'), JSON.stringify(events));
});

test('win32 skips directory fsync in budget-ledger and storage instead of failing with EPERM (#3485)', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-media-win32-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const cwd = join(dir, 'work');
  await mkdir(cwd);
  const originalPlatform = Object.getOwnPropertyDescriptor(process, 'platform');
  const origOpen = fs.open;
  const dirOpens = [];
  const openMock = t.mock.method(fs, 'open', async function (path, flags, ...rest) {
    if (typeof flags === 'number' && (flags & 0x10000 /* O_DIRECTORY on Linux */)) dirOpens.push(path);
    return origOpen.call(this, path, flags, ...rest);
  });
  syncBuiltinESMExports();
  Object.defineProperty(process, 'platform', { value: 'win32', configurable: true });
  try {
    const ledger = createBudgetLedger(join(dir, 'budget'));
    const snap = await ledger.snapshot();
    assert.equal(snap.v, 1);
    const store = await prepareImageStore({
      authorizeWorkspace: async () => ({ cwd, workspaceRoot: cwd, mode: 'workspace-write' }),
      hostStateDir: join(dir, 'state'),
      signal: new AbortController().signal,
      rid: 'm_01234567-89ab-4cde-8012-3456789abce0',
      date: '2026-12-21',
    });
    const out = await store.stage(PNG, 'png');
    const meta = {
      v: 1, rid: 'm_01234567-89ab-4cde-8012-3456789abce0', kind: 'image', status: 'done',
      items: [{ path: out, mime: 'image/png', width: 1, height: 1, bytes: PNG.length }],
      request: { provider: 'mock', model: 'mock', label: 'Mock', n: 1, refs: 0 }, prompt: 'win',
    };
    await store.commit(meta, { sessionId: 's-win', createdAt: '2026-12-21T00:00:00Z' });
    assert.deepEqual(await readFile(out), PNG);
  } finally {
    Object.defineProperty(process, 'platform', originalPlatform);
    openMock.mock.restore();
    syncBuiltinESMExports();
  }
  assert.deepEqual(dirOpens, []);
});
