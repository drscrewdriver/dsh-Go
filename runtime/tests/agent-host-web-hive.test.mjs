// Exercise the actual loopback protocol, Cordis hooks and room bindings without a model account.
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';
import { AgentHub } from '../agent-host/lib/agents/hub.js';
import { createDsh } from '../agent-host/lib/dsh.js';
import { createWebHive } from '../agent-host/lib/web-hive.js';
import { apply } from '../agent-host/lib/web-hive-plugin.js';

async function until(check) {
  for (let i = 0; i < 300; i++) {
    if (await check()) return;
    await delay(20);
  }
  assert.fail('timed out waiting for hive');
}

function web(dataRoot, origin, desktop = false) {
  const callbacks = {}, agents = new Map(), prompts = [];
  let dispose;
  function create(id, origin) {
    const tools = new Map();
    const history = [{ seq: 1, type: 'assistant/message', data: { message: { content: [{ type: 'text', text: 'private history' }] } } }];
    const agent = {
      session: { id, header: { cwd: dataRoot, origin }, snapshotEvents: () => history },
      ctx: { plugin: plugin => plugin.apply({ tools: { register: tool => tools.set(tool.name, tool) } }) },
      status: 'idle', tools,
      invoke: (name, args, signal) => tools.get(name).execute(args, { agent, signal }),
      emit(type, data = {}) {
        const event = { seq: history.length + 1, type, data };
        history.push(event);
        callbacks['session/event'](agent.session, event);
      },
    };
    agents.set(id, agent);
    callbacks['agent/created']({ agent });
    return agent;
  }
  let loaded = false;
  const services = {
    loader: { await: async () => { await delay(10); loaded = true; } },
    webApp: !!origin,
    webServer: { getOrigin: () => origin },
    agents: { get: id => agents.get(id), list: () => [...agents.values()] },
    sessionController: {
      create: () => ({ sessionId: create('new').session.id }),
      async prompt({ sessionId, requestId, content }) {
        const agent = agents.get(sessionId);
        prompts.push({ sessionId, content });
        agent.status = 'running';
        agent.emit('turn/start');
        agent.emit('user/message', { source: { kind: 'user', rpcId: requestId }, content });
        agent.emit('assistant/message', { message: { content: [{ type: 'text', text: 'Web answer' }] } });
        agent.status = 'idle';
        agent.emit('turn/end', { reason: { kind: 'completed' } });
        callbacks['agent/status']({ agent, status: 'idle' });
      },
    },
  };
  apply({
    emit: (_, name, base, entries) => {
      if (loaded && name === 'webserver/entry-url') entries.push({ label: 'dsh web', url: base + '/?token=fixture' });
    },
    get: key => services[key],
    on: (event, callback) => { callbacks[event] = callback; },
    inject: (_, fn) => fn({ effect: setup => { dispose = setup(); } }),
  }, { dataRoot, desktop });
  return { create, dispose, callbacks, prompts };
}

function backend(id) {
  return {
    id, descriptor: { label: id }, detect: async () => ({ installed: true, auth: 'ok' }),
    async open(target) {
      let emit;
      return {
        ref: { backendId: id, sessionId: 'one' }, cwd: target.cwd, status: 'idle', capabilities: { native: {} },
        history: async () => [], subscribe(fn) { emit = fn; return () => {}; },
        async submit(input) {
          emit([
            { type: 'turn.start', turn: 1 },
            { type: 'user.message', turn: 1, id: input.clientMessageId, text: input.text },
            { type: 'assistant.message', turn: 1, anchor: 'a', blocks: [{ type: 'text', text: 'Codex answer' }] },
            { type: 'turn.end', turn: 1, reason: { kind: 'completed' } },
          ]);
          return { accepted: true };
        },
        async dispose() {},
      };
    },
  };
}

async function setup(t) {
  const dataRoot = await mkdtemp(join(tmpdir(), 'web-hive-'));
  const hive = createWebHive(dataRoot);
  const hub = new AgentHub({
    dataRoot, peers: [hive.driver],
    load: async () => ({ claudeBackend: backend('claude'), codexBackend: backend('codex'),
      ACP_PRESETS: [], createAcpBackend: spec => backend('acp:' + spec.key) }),
  });
  await hive.start(hub);
  t.after(async () => {
    await hive.close();
    await hub.dispose();
    await rm(dataRoot, { recursive: true, force: true });
  });
  return { dataRoot, hive, hub, peers: hub.peers };
}

test('WebDSH joins only invited chats, both sides can ask and wait, ACP returns on disconnect', async t => {
  const { dataRoot, hive, peers, hub } = await setup(t);
  const available = async () => (await peers.around()).agents.map(a => a.id);
  assert.ok((await available()).includes('acp:dsh'));
  const page = web(dataRoot);
  t.after(page.dispose);
  const active = page.create('active'), other = page.create('other');
  page.create('child', 'subagent');
  await until(hive.driver.available);
  assert.deepEqual((await available()).filter(id => id.endsWith('dsh')), ['dsh']);
  assert.equal(active.tools.size, 0);
  assert.deepEqual(hive.driver.sessions(), []);
  await assert.rejects(hive.driver.read('dsh/other'), /not in the hive/);
  await assert.rejects(hub.rooms.open({ members: [{ agent: 'dsh', session: 'dsh/child' }] }), /not available/);
  await hub.rooms.open({ title: 'review', members: [{ agent: 'dsh', session: 'dsh/active' }] });
  assert.equal(other.tools.size, 0);
  assert.equal(active.tools.size, 5);
  assert.match(await active.invoke('peers', {}), /You are dsh\/active/);
  assert.deepEqual(await hive.driver.read('dsh/active'), []);
  await active.invoke('peers_send', { to: 'codex', message: 'review this' });
  assert.match(await active.invoke('peers_wait', { seconds: 2 }), /Codex answer/);
  active.emit('turn/end', { reason: { kind: 'completed' } });
  await peers.call('codex/one', 'send', { to: 'dsh/active', message: 'follow up' });
  assert.match(await peers.call('codex/one', 'wait', { seconds: 2 }), /Web answer/);
  assert.equal(page.prompts[0].sessionId, 'active');
  const chat = await hive.driver.read('dsh/active');
  assert.equal(chat.length, 2);
  assert.match(chat[0].text, /follow up/);
  assert.equal(chat[1].text, 'Web answer');
  assert.equal(await peers.open('dsh', dataRoot), 'dsh/new');
  const decision = page.callbacks['approval/request']({ agent: active, toolName: 'shell' }, () => new Promise(() => {}));
  await until(() => peers.describe('dsh/active').waiting);
  const [ask] = peers.describe('dsh/active').asks;
  await peers.answer('dsh/active', ask.id, { option: 'rejected' });
  assert.equal(await decision, 'rejected');
  page.dispose();
  await until(() => !hive.driver.available());
  assert.deepEqual((await available()).filter(id => id.endsWith('dsh')), ['acp:dsh']);
});

test('an unauthenticated connection cannot register WebDSH or advertise a login endpoint', async t => {
  const { dataRoot, hive } = await setup(t);
  const { port } = JSON.parse(await readFile(join(dataRoot, 'dsh', 'hive.json')));
  const socket = new WebSocket(`ws://127.0.0.1:${port}/`);
  await once(socket, 'open');
  socket.send(JSON.stringify({ v: 1, auth: 'wrong' }));
  await once(socket, 'close');
  assert.equal(hive.driver.available(), false);
  assert.equal(hive.running(), undefined);
});

test('a separately launched Web endpoint is found after plugin loading and survives stop', async t => {
  const { dataRoot, hive } = await setup(t);
  const server = createServer((req, res) => {
    if (req.url === '/?token=fixture') res.writeHead(303, { 'Set-Cookie': 'dsh-auth-test=fixture' });
    else res.writeHead(req.headers.cookie === 'dsh-auth-test=fixture' ? 200 : 401);
    res.end();
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => server.close());
  const { port } = server.address();
  const page = web(dataRoot, 'http://127.0.0.1:' + port);
  t.after(page.dispose);
  const dsh = createDsh({ dataRoot, home: dataRoot, env: { PATH: '' }, webHive: hive, detectExternal: async () => [] });
  await until(hive.driver.available);
  const launch = await dsh.start();
  assert.equal(launch.managed, false);
  assert.equal(launch.port, port);
  await dsh.stop();
  assert.equal((await dsh.endpoint()).port, port);
});

test('Desktop and Web coexist with identical session IDs and independent tools, prompts and lifetimes', async t => {
  const { dataRoot, hive, hub, peers } = await setup(t);
  const desktop = web(dataRoot, 'http://127.0.0.1:31234', true);
  t.after(desktop.dispose);
  const native = desktop.create('same');
  native.tools.set('existing', { execute: () => 'still here' });
  await until(async () => (await hive.driver.agents()).some(row => row.id === 'dsh-desktop'));
  assert.equal(hive.running(), undefined);
  await hub.rooms.open({ title: 'Desktop', members: [{ agent: 'dsh-desktop', session: 'dsh-desktop/same' }] });
  assert.equal(native.invoke('existing'), 'still here');
  assert.match(await native.invoke('peers'), /You are dsh-desktop\/same/);
  assert.equal(await peers.open('dsh-desktop', dataRoot), 'dsh-desktop/new');
  const browser = web(dataRoot, 'http://127.0.0.1:34567');
  t.after(browser.dispose);
  const chat = browser.create('same');
  await until(hive.driver.available);
  assert.equal(hive.running().port, 34567);
  assert.equal(chat.tools.size, 0);
  await peers.join('dsh/same');
  await hub.setMode('dsh-desktop/same', 'bypassPermissions');
  assert.equal(peers.describe('dsh/same').mode, 'default');
  assert.equal(peers.describe('dsh-desktop/same').mode, 'bypassPermissions');
  await hive.driver.deliver('dsh-desktop/same', 'a', 'only desktop', []);
  assert.equal(desktop.prompts[0].content[0].text, 'only desktop');
  assert.equal(browser.prompts.length, 0);
  desktop.dispose();
  await until(() => !peers.describe('dsh-desktop/same'));
  assert.equal(hive.running().port, 34567);
  assert.ok(peers.describe('dsh/same'));
  await assert.rejects(hive.driver.read('dsh-desktop/same'), /offline/);
});
