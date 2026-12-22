// Multi-instance Hive room members, per-seat model/effort/cwd/name/mode config,
// built-in DSH peer model/effort selection, and regular-member work(invite) security.
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { setTimeout as sleep } from 'node:timers/promises';
import { AgentHub as HostHub } from '../agent-host/lib/agents/hub.js';
import { createAgentCommands as hostCommands, runAgentCommand as hostRun } from '../agent-host/lib/agents/commands.js';
import { AgentHub as BridgeHub } from '../bridge/dsh-go-bridge/lib/agents/hub.js';
import { createAgentCommands as bridgeCommands, runAgentCommand as bridgeRun } from '../bridge/dsh-go-bridge/lib/agents/commands.js';
import { mountDshPeer } from '../bridge/dsh-go-bridge/lib/agents/dsh-peer.js';
import { PeerDefaults } from '../agent-host/lib/agents/peer-defaults.js';
import { PEER_TOOLS as HOST_PEER_TOOLS } from '../agent-host/lib/agents/peer-tools.js';
import { PEER_TOOLS as BRIDGE_PEER_TOOLS } from '../bridge/dsh-go-bridge/lib/agents/peer-tools.js';
import { Node } from '../agent-host/lib/hive/node.js';
import { RoomLog } from '../agent-host/lib/hive/room.js';
import { fileClaudePrefs, fileCodexPrefs } from '../agent-host/lib/vendor/agent-backends/agent-backends.mjs';
import { offered, stage } from './fixtures/room-stage.mjs';

const ok = reply => { assert.equal(reply.ok, true, JSON.stringify(reply.error)); return reply.result; };

async function until(check, timeout = 3000) {
  const deadline = Date.now() + timeout;
  while (!check()) {
    assert.ok(Date.now() < deadline, `Timed out waiting for: ${check}`);
    await sleep(10);
  }
}

function linkNodes(a, b) {
  let up = true;
  const over = other => frame => { const text = JSON.stringify(frame); setImmediate(() => up && other().receive(JSON.parse(text))); };
  const lA = a.link(b.id, over(() => lB)), lB = b.link(a.id, over(() => lA));
  return () => { up = false; lA.down(); lB.down(); };
}

function makeRichModule({ rejectModels = new Set(), rejectEfforts = new Set(), onSubmit } = {}) {
  const sessions = [];
  const calls = [];
  let seq = 0;

  const makeBackend = (id, label, defaultModel) => ({
    id,
    descriptor: { label },
    detect: async () => ({ installed: true, auth: 'ok', version: '1.0.0' }),
    async open(target) {
      const sessionId = target.kind === 'resume' ? target.sessionId : `s${++seq}`;
      const key = `${id}/${sessionId}`;
      const listeners = new Set();
      let currentModel = defaultModel;
      let currentMode = 'default';
      let currentEffort = null;
      const emit = batch => { for (const listener of listeners) listener(batch); };
      const session = {
        ref: { backendId: id, sessionId },
        cwd: target.cwd,
        status: 'idle',
        resumed: target.kind === 'resume',
        submitted: [],
        get currentModel() { return currentModel; },
        get currentMode() { return currentMode; },
        get currentEffort() { return currentEffort; },
        capabilities: {
          native: {},
          models: {
            list: async () => [{ id: defaultModel }],
            current: () => ({ model: currentModel }),
            set: async ({ model }) => {
              calls.push([key, 'model', model]);
              if (rejectModels.has(model)) throw new Error(`unsupported model ${model}`);
              currentModel = model;
              emit([{ type: 'model.changed', model }]);
              return { kind: 'switched' };
            },
          },
          modes: {
            list: () => [{ id: 'default', label: 'Default' }, { id: 'acceptEdits', label: 'Accept Edits' }, { id: 'bypassPermissions', label: 'Bypass' }],
            current: () => currentMode,
            set: async mode => {
              calls.push([key, 'mode', mode]);
              currentMode = mode;
              emit([{ type: 'mode.changed', modeId: mode }]);
            },
          },
          effort: {
            levels: () => [{ id: 'low', label: 'Low' }, { id: 'medium', label: 'Medium' }, { id: 'high', label: 'High' }],
            current: () => currentEffort,
            set: async effort => {
              calls.push([key, 'effort', effort]);
              if (effort && rejectEfforts.has(effort)) throw new Error(`unsupported effort ${effort}`);
              currentEffort = effort ?? null;
            },
          },
        },
        history: async () => [],
        subscribe(listener) { listeners.add(listener); return () => listeners.delete(listener); },
        async submit(input) {
          session.submitted.push(input.text);
          const turn = session.submitted.length;
          session.status = 'running';
          const reply = (await onSubmit?.({ key, backendId: id, session, input })) ?? `${key}: ok`;
          emit([
            { type: 'turn.start', turn },
            { type: 'user.message', turn, id: input.clientMessageId, text: input.text },
            { type: 'assistant.message', turn, anchor: `a-${turn}`, blocks: [{ type: 'text', text: reply }] },
            { type: 'turn.end', turn, reason: { kind: 'completed' } },
          ]);
          session.status = 'idle';
          return { accepted: true };
        },
        async cancel() { return { outcome: 'confirmed' }; },
        async dispose() { session.status = 'disposed'; },
      };
      sessions.push(session);
      return session;
    },
  });

  return {
    sessions,
    calls,
    module: {
      claudeBackend: makeBackend('claude', 'Claude Code', 'claude-default'),
      codexBackend: makeBackend('codex', 'Codex', 'codex-default'),
      ACP_PRESETS: [],
      createAcpBackend: spec => makeBackend(`acp:${spec.key}`, spec.label, 'acp-default'),
      useClaudeSdkModule() {},
      closeAllCodexHubs() {},
    },
  };
}

function readRoomLog(hub, roomId) {
  const log = new RoomLog('check');
  for (const [, record] of hub.node.feed(`t/${roomId}`).entries.values()) log.know(record);
  return log;
}

test('room-open with structured members supports multi-instance same backend, per-seat overrides, and presence model/effort', async t => {
  const rootA = mkdtempSync(join(tmpdir(), 'room-members-multi-a-'));
  const rootB = mkdtempSync(join(tmpdir(), 'room-members-multi-b-'));
  const fakeA = makeRichModule();
  const fakeB = makeRichModule();
  fakeB.module.claudeBackend.detect = async () => ({ installed: false });
  const hubA = new HostHub({ dataRoot: rootA, maxLive: 8, load: async () => fakeA.module, peers: [] });
  const hubB = new HostHub({ dataRoot: rootB, maxLive: 8, load: async () => fakeB.module, peers: [] });
  t.after(async () => {
    await hubA.dispose().catch(() => {});
    await hubB.dispose().catch(() => {});
    rmSync(rootA, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
    rmSync(rootB, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
  });

  await hubA.list();
  await hubB.list();
  await hubA.keepPeerDefaults({ claude: { model: 'claude-global', mode: 'default', effort: 'low' } });

  const phone = new Node('phone');
  const cutA = linkNodes(phone, hubA.node);
  const cutB = linkNodes(phone, hubB.node);
  t.after(() => { cutA(); cutB(); });
  await until(() => hubA.rooms.others.agents().some(a => a.agent === 'codex'));
  const remoteCodex = hubA.rooms.others.agents().find(a => a.agent === 'codex').id;

  const opsA = hostCommands(hubA);

  // Validation: duplicate names (ASCII case-insensitive), >16 members, empty members all rejected cleanly.
  assert.equal((await hostRun(opsA, { op: 'room-open', text: 'bad', members: [] })).error.code, 'bad-request');
  assert.equal((await hostRun(opsA, {
    op: 'room-open', text: 'dup',
    members: [{ agent: 'claude', name: 'Lead' }, { agent: 'claude', name: 'lead' }],
  })).ok, false);
  assert.equal((await hostRun(opsA, {
    op: 'room-open', text: 'too many',
    members: Array.from({ length: 17 }, () => ({ agent: 'claude' })),
  })).error.code, 'bad-request');

  // Open multi-instance room: 2 local Claudes (with distinct model/effort/cwd/mode/name) + 1 remote Codex.
  const { room: roomId } = ok(await hostRun(opsA, {
    op: 'room-open',
    title: 'Multi-instance architecture',
    cwd: '/repo/root',
    text: 'Split and review',
    members: [
      { agent: 'claude', name: 'Architect', cwd: '/repo/arch', mode: 'bypassPermissions', model: 'claude-opus', effort: 'high', first: true },
      { agent: 'claude', name: 'Reviewer', cwd: '/repo/rev', mode: 'acceptEdits', model: 'claude-sonnet', effort: 'medium', first: true },
      { agent: remoteCodex, name: 'Remote Coder', cwd: '/remote/code', model: 'gpt-5-codex', effort: 'high', first: true },
    ],
  }));

  await until(() => fakeA.sessions.length === 2 && fakeB.sessions.length === 1);
  await until(() => fakeA.sessions.every(s => s.submitted.length >= 1) && fakeB.sessions[0].submitted.length >= 1);

  const logA = readRoomLog(hubA, roomId);
  assert.deepEqual([...logA.seats().keys()], ['claude', 'claude-2', 'codex']);
  assert.equal(logA.seats().get('claude').name, 'Architect');
  assert.equal(logA.seats().get('claude').model, 'claude-opus');
  assert.equal(logA.seats().get('claude').effort, 'high');
  assert.equal(logA.seats().get('claude').cwd, '/repo/arch');
  assert.equal(logA.seats().get('claude-2').name, 'Reviewer');
  assert.equal(logA.seats().get('claude-2').model, 'claude-sonnet');
  assert.equal(logA.seats().get('claude-2').effort, 'medium');
  assert.equal(logA.seats().get('claude-2').cwd, '/repo/rev');
  assert.equal(logA.seats().get('codex').name, 'Remote Coder');
  assert.equal(logA.seats().get('codex').model, 'gpt-5-codex');
  assert.equal(logA.seats().get('codex').effort, 'high');
  assert.equal(logA.seats().get('codex').cwd, '/remote/code');

  // Verify each live session received its independent per-seat overrides over global peerDefaults.
  const [s1, s2] = fakeA.sessions;
  assert.equal(s1.cwd, '/repo/arch');
  assert.equal(s1.currentModel, 'claude-opus');
  assert.equal(s1.currentEffort, 'high');
  assert.equal(s1.currentMode, 'bypassPermissions');

  assert.equal(s2.cwd, '/repo/rev');
  assert.equal(s2.currentModel, 'claude-sonnet');
  assert.equal(s2.currentEffort, 'medium');
  assert.equal(s2.currentMode, 'acceptEdits');

  const sRemote = fakeB.sessions[0];
  assert.equal(sRemote.cwd, '/remote/code');
  assert.equal(sRemote.currentModel, 'gpt-5-codex');
  assert.equal(sRemote.currentEffort, 'high');

  // Verify here.sessions & neighbours.describe() expose model & effort (live and asleep).
  const aroundA = await hubA.peers.around();
  const live1 = aroundA.sessions.find(s => s.key === `claude/${s1.ref.sessionId}`);
  const live2 = aroundA.sessions.find(s => s.key === `claude/${s2.ref.sessionId}`);
  assert.equal(live1.model, 'claude-opus');
  assert.equal(live1.effort, 'high');
  assert.equal(live2.model, 'claude-sonnet');
  assert.equal(live2.effort, 'medium');

  hubB.rooms.look();
  await until(() => hubA.rooms.others.describe(`room/${roomId}/codex@${hubB.rooms.self}`)?.model === 'gpt-5-codex');
  const remoteDesc = hubA.rooms.others.describe(`room/${roomId}/codex@${hubB.rooms.self}`);
  assert.equal(remoteDesc.model, 'gpt-5-codex');
  assert.equal(remoteDesc.effort, 'high');

  // Close one local session so it sleeps: hive `here.sessions` must still carry its seat model & effort.
  await hubA.close(`claude/${s2.ref.sessionId}`);
  hubA.rooms.look();
  await until(() => {
    const entries = [...hubA.node.feed('hive').entries.values()].map(([, b]) => b).filter(b => b.here);
    const latest = entries.at(-1)?.here;
    const asleep = latest?.sessions?.find(s => s.seat === 'claude-2');
    return asleep && asleep.busy === false && asleep.model === 'claude-sonnet' && asleep.effort === 'medium';
  });
});

test('room-seat-add supports local + cross-host add, 16-seat cap, tombstoned id non-reuse, and free task offers', async t => {
  const hostA = await stage(t, ['a'], async ({ text, call, key }) => {
    if (/opened a room/.test(text)) {
      await call('work', { add: [{ title: 'extra job' }] });
      return 'split';
    }
    const taskId = offered(text);
    if (taskId && key.startsWith('a/2')) {
      await call('work', { take: taskId });
      await call('work', { done: 'done by seat a-2' });
      return 'PASS';
    }
    return 'PASS';
  }, undefined, 'host-a');
  const hostB = await stage(t, ['b'], async ({ text, call }) => {
    const taskId = offered(text);
    if (taskId) {
      await call('work', { take: taskId });
      await call('work', { done: 'done by remote b' });
    }
    return 'PASS';
  }, undefined, 'host-b');

  const phone = new Node('phone');
  const cutA = linkNodes(phone, hostA.node);
  const cutB = linkNodes(phone, hostB.node);
  t.after(() => { cutA(); cutB(); });
  await until(() => hostA.rooms.others.agents().some(a => a.agent === 'b'));
  const remoteB = hostA.rooms.others.agents().find(a => a.agent === 'b').id;

  const cmdsA = hostCommands({ rooms: hostA.rooms });
  const id = await hostA.rooms.open({ agents: ['a'], cwd: '/work', text: 'add seats' });
  await hostA.settle();

  // Host B does not yet know this room because it has no seats on Host B.
  assert.equal(hostB.room(id).all().length, 0);

  // Add a 2nd local `a` seat AND a remote `b@hostB` seat.
  const added = ok(await hostRun(cmdsA, {
    op: 'room-seat-add',
    room: id,
    members: [
      { agent: 'a', name: 'Helper', model: 'fast-model', effort: 'low', cwd: '/work/sub' },
      { agent: remoteB, name: 'Desk Worker', model: 'deep-model', effort: 'high' },
    ],
  }));
  assert.equal(added.seats.length, 2);
  const helperId = added.seats[0].id;
  const remoteBId = added.seats[1].id;
  assert.match(helperId, /^a-[0-9a-z]{5}$/);
  assert.equal(added.seats[0].name, 'Helper');
  assert.equal(added.seats[0].model, 'fast-model');
  assert.equal(added.seats[0].effort, 'low');
  assert.equal(added.seats[0].cwd, '/work/sub');
  assert.match(remoteBId, /^b-[0-9a-z]{5}$/);
  assert.equal(added.seats[1].node, hostB.rooms.self);

  // #index(room) caused Host B to discover and join the room automatically!
  await until(() => hostB.room(id).seats().has(remoteBId));
  assert.equal(hostB.room(id).seats().get(remoteBId).model, 'deep-model');
  assert.equal(hostB.room(id).seats().get(remoteBId).effort, 'high');

  // Add a free task after adding seats: offer reaches the newly added seats.
  await hostA.rooms.add({ room: id, title: 'for remote', to: remoteBId });
  await until(() => hostA.tasks(id).some(line => line.includes(`for remote done ${remoteBId}`)));

  // Enforce 16 active seats cap, and verify removing a seat allows adding another without reusing its tombstoned ID.
  const fill = Array.from({ length: 13 }, () => ({ agent: 'a' }));
  const filled = ok(await hostRun(cmdsA, { op: 'room-seat-add', room: id, members: fill }));
  assert.equal(filled.seats.length, 13);
  assert.equal(hostA.room(id).seats().size, 16);

  // 17th active seat must reject!
  const overflow = await hostRun(cmdsA, { op: 'room-seat-add', room: id, members: [{ agent: 'a' }] });
  assert.equal(overflow.ok, false);
  assert.match(overflow.error.message, /at most 16/);

  // Remove `helperId`, then add another `a`: succeeds, total is 16 again, and new ID does NOT reuse tombstoned `helperId`.
  await hostA.rooms.removeSeat({ room: id, seat: helperId });
  const afterRemove = ok(await hostRun(cmdsA, { op: 'room-seat-add', room: id, members: [{ agent: 'a', name: 'Replacement' }] }));
  assert.match(afterRemove.seats[0].id, /^a-[0-9a-z]{5}$/);
  assert.notEqual(afterRemove.seats[0].id, helperId);
  assert.equal(hostA.room(id).seats().size, 16);
});

test('per-seat since guard prevents a newly added 2nd seat on the same host from waking on older messages', async t => {
  const wakes = [];
  const hostA = await stage(t, ['a'], async ({ key, text }) => {
    wakes.push({ key, line: text.split('\n')[0], text });
    return 'PASS';
  }, undefined, 'host-a');
  const hostB = await stage(t, ['b'], async () => 'PASS', undefined, 'host-b');

  const phone = new Node('phone');
  let cutA = linkNodes(phone, hostA.node);
  const cutB = linkNodes(phone, hostB.node);
  t.after(() => { cutA(); cutB(); });
  await until(() => hostA.rooms.others.agents().some(a => a.agent === 'b'));
  const remoteB = hostA.rooms.others.agents().find(a => a.agent === 'b').id;

  const id = await hostA.rooms.open({ agents: ['a', remoteB], cwd: '/work', text: 'initial' });
  await until(() => hostB.room(id).seats().has('b'));
  await hostA.settle();
  await hostB.settle();
  wakes.length = 0;

  // Partition Host A from Host B:
  // 1. Host B writes a broadcast user message at a LOWER Lamport clock (say clock C).
  // 2. Host A advances its clock (e.g. a couple of local ops) and adds a 2nd local seat `a-2` at a HIGHER clock (C + 3).
  // 3. Reconnect: Host A receives Host B's older message (clock < a-2's creation clock).
  //    Seat `a` MUST wake on it; seat `a-2` MUST NOT wake on it!
  cutA();
  await hostB.rooms.say({ room: id, text: 'older message from partition' });
  // Advance Host A's clock above Host B's message clock before adding `a-2`.
  await hostA.rooms.renameSeat({ room: id, seat: 'a', name: 'First' });
  await hostA.rooms.renameSeat({ room: id, seat: 'a', name: 'Original' });
  const { seats: [second] } = await hostA.rooms.addSeat({ room: id, members: [{ agent: 'a', name: 'Latecomer' }] });
  assert.match(second.id, /^a-[0-9a-z]{5}$/);

  const oldMsg = hostB.room(id).all().find(r => r.say === 'older message from partition');
  const seat2Rec = hostA.room(id).all().find(r => r.seat?.id === second.id);
  assert.ok(oldMsg.at[0] < seat2Rec.at[0], `expected oldMsg clock (${oldMsg.at[0]}) < seat2 clock (${seat2Rec.at[0]})`);

  // Reconnect and wait for Host A to receive Host B's older message.
  cutA = linkNodes(phone, hostA.node);
  await until(() => hostA.room(id).records.has(oldMsg.id));
  await hostA.settle();

  assert.equal(hostA.sessions.size, 1, 'latecomer a-2 must NOT open or wake on an older message');
  assert.ok(wakes.some(w => w.key === 'a/1' && /older message from partition/.test(w.text)), 'original seat a woke on older message');

  // Now send a NEW message after `a-2`'s creation: BOTH `a` and `a-2` must wake!
  wakes.length = 0;
  await hostA.rooms.say({ room: id, text: 'fresh message for all' });
  await until(() => wakes.filter(w => /fresh message for all/.test(w.text)).length === 2);
  assert.equal(hostA.sessions.size, 2, 'a-2 wakes cleanly on newer messages');
});

test('room-seat-add in unfinished each:true room creates its task and waits for it before synthesis; finished each room does not', async t => {
  let releaseFirst;
  const firstGate = new Promise(resolve => { releaseFirst = resolve; });
  t.after(() => releaseFirst());
  let synthesisPrompt = '';

  const s = await stage(t, ['a', 'b'], async ({ agent, key, text, call }) => {
    if (/Everybody in room\//.test(text)) {
      synthesisPrompt = text;
      return 'Combined all answers.';
    }
    if (/each on their own/.test(text)) {
      if (key === 'a/1') await firstGate;
      await call('work', { done: `${key} opinion` });
      return 'PASS';
    }
    return 'PASS';
  });

  const id = await s.rooms.open({ agents: ['a'], cwd: '/work', each: true, text: 'Evaluate plan' });
  await until(() => s.sessions.has('a/1'));

  // Room is unfinished: add a 2nd local seat `b` with custom name.
  const { seats } = await s.rooms.addSeat({ room: id, members: [{ agent: 'b', name: 'Second Opinion' }] });
  assert.match(seats[0].id, /^b-[0-9a-z]{5}$/);

  // Release `a/1`; both `a/1` and newly added `b` must complete and appear in synthesis!
  releaseFirst();
  await until(() => synthesisPrompt.length > 0);
  await s.settle();

  assert.match(synthesisPrompt, /## A\na\/1 opinion/);
  assert.match(synthesisPrompt, /## Second Opinion\nb\/2 opinion/);
  const taskCountAfterFinish = s.room(id).board().size;
  assert.equal(taskCountAfterFinish, 2);

  // Room is now finished: adding a 3rd seat must NOT create a new `each` task.
  await s.rooms.addSeat({ room: id, members: [{ agent: 'a', name: 'Late Observer' }] });
  await s.settle();
  assert.equal(s.room(id).board().size, 2, 'finished each room does not create a task for latecomers');
});

test('room-seat-config applies name/model/effort/mode in-place (local + cross-host + warning on unsupported) and resets on cwd/agent/reset', async t => {
  const rootA = mkdtempSync(join(tmpdir(), 'room-members-cfg-a-'));
  const rootB = mkdtempSync(join(tmpdir(), 'room-members-cfg-b-'));
  const warningsA = [], warningsB = [];
  const fakeA = makeRichModule({ rejectModels: new Set(['bad-local-model']) });
  const fakeB = makeRichModule({ rejectModels: new Set(['bad-remote-model']) });
  fakeB.module.claudeBackend.detect = async () => ({ installed: false });

  const hubA = new HostHub({ dataRoot: rootA, maxLive: 8, load: async () => fakeA.module, peers: [], logger: { warn: m => warningsA.push(m) } });
  const hubB = new HostHub({ dataRoot: rootB, maxLive: 8, load: async () => fakeB.module, peers: [], logger: { warn: m => warningsB.push(m) } });
  t.after(async () => {
    await hubA.dispose().catch(() => {});
    await hubB.dispose().catch(() => {});
    rmSync(rootA, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
    rmSync(rootB, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
  });

  await hubA.list();
  await hubB.list();
  const phone = new Node('phone');
  const cutA = linkNodes(phone, hubA.node);
  const cutB = linkNodes(phone, hubB.node);
  t.after(() => { cutA(); cutB(); });
  await until(() => hubA.rooms.others.agents().some(a => a.agent === 'codex'));
  const remoteCodex = hubA.rooms.others.agents().find(a => a.agent === 'codex').id;

  const opsA = hostCommands(hubA);
  const { room: roomId } = ok(await hostRun(opsA, {
    op: 'room-open',
    title: 'Config test',
    cwd: '/work',
    text: 'Start',
    members: [
      { agent: 'claude', name: 'Alpha', model: 'claude-opus', effort: 'high', mode: 'acceptEdits', first: true },
      { agent: remoteCodex, name: 'Beta', model: 'gpt-5', effort: 'medium', first: true },
    ],
  }));

  await until(() => fakeA.sessions.length === 1 && fakeB.sessions.length === 1 && fakeA.sessions[0].submitted.length >= 1 && fakeB.sessions[0].submitted.length >= 1);
  const localSess = fakeA.sessions[0];
  const remoteSess = fakeB.sessions[0];

  // 1. In-place local config update: name, model, effort, mode — NO session reset!
  const cfg1 = ok(await hostRun(opsA, {
    op: 'room-seat-config',
    room: roomId,
    seat: 'claude',
    name: 'Lead Reviewer',
    model: 'claude-sonnet',
    effort: 'low',
    mode: 'bypassPermissions',
  }));
  assert.equal(cfg1.reset, false);
  assert.equal(cfg1.seat.name, 'Lead Reviewer');
  assert.equal(cfg1.seat.model, 'claude-sonnet');
  assert.equal(cfg1.seat.effort, 'low');
  assert.equal(cfg1.seat.mode, 'bypassPermissions');
  assert.equal(fakeA.sessions.length, 1, 'no new local session opened');
  assert.equal(localSess.status, 'idle', 'live session was not disposed');
  assert.equal(localSess.currentModel, 'claude-sonnet');
  assert.equal(localSess.currentEffort, 'low');
  assert.equal(localSess.currentMode, 'bypassPermissions');

  // No-op config writes zero new CRDT records.
  const countBeforeNoop = readRoomLog(hubA, roomId).all().length;
  const noopRes = ok(await hostRun(opsA, {
    op: 'room-seat-config', room: roomId, seat: 'claude', model: 'claude-sonnet', effort: 'low',
  }));
  assert.equal(noopRes.reset, false);
  assert.equal(readRoomLog(hubA, roomId).all().length, countBeforeNoop);

  // 2. Clearing overrides via `null` / `""` works in-place and deletes cleared CRDT fields cleanly!
  const cleared = ok(await hostRun(opsA, {
    op: 'room-seat-config',
    room: roomId,
    seat: 'claude',
    name: '',
    model: null,
    effort: null,
    mode: null,
  }));
  assert.equal(cleared.reset, false);
  assert.equal(Object.hasOwn(cleared.seat, 'model'), false);
  assert.equal(Object.hasOwn(cleared.seat, 'effort'), false);
  assert.equal(Object.hasOwn(cleared.seat, 'mode'), false);
  assert.equal(localSess.currentEffort, null);
  assert.equal(localSess.currentMode, 'default');
  assert.equal(fakeA.sessions.length, 1, 'clearing model/effort/mode/name stayed in-place');

  // 3. Cross-host in-place model/effort config via CRDT seatRebind!
  const remoteCfg = ok(await hostRun(opsA, {
    op: 'room-seat-config',
    room: roomId,
    seat: 'codex',
    model: 'o3-pro',
    effort: 'high',
  }));
  assert.equal(remoteCfg.reset, false);
  await until(() => remoteSess.currentModel === 'o3-pro' && remoteSess.currentEffort === 'high');
  assert.equal(fakeB.sessions.length, 1, 'remote session updated in-place without reset');

  // 4. Remote unsupported model logs a graceful warning without crashing or killing the session.
  const badRemote = ok(await hostRun(opsA, {
    op: 'room-seat-config',
    room: roomId,
    seat: 'codex',
    model: 'bad-remote-model',
  }));
  assert.equal(badRemote.reset, false);
  await until(() => warningsB.some(w => /bad-remote-model/.test(w)));
  assert.equal(remoteSess.currentModel, 'o3-pro', 'rejected remote model left live model intact');
  assert.equal(fakeB.sessions.length, 1);

  // 5. Asleep remote seat: close codex on Host B, configure new model/effort while asleep, wake it -> applies on resume!
  await hubB.close(`codex/${remoteSess.ref.sessionId}`);
  ok(await hostRun(opsA, {
    op: 'room-seat-config', room: roomId, seat: 'codex', model: 'o4-mini', effort: 'low',
  }));
  await until(() => readRoomLog(hubB, roomId).seats().get('codex')?.model === 'o4-mini');
  ok(await hostRun(opsA, { op: 'room-say', room: roomId, to: 'codex', text: 'wake with new model' }));
  await until(() => fakeB.sessions.length === 2 && fakeB.sessions[1].submitted.length >= 1);
  assert.equal(fakeB.sessions[1].resumed, true, 'resumed existing handle while applying per-seat overrides');
  assert.equal(fakeB.sessions[1].currentModel, 'o4-mini');
  assert.equal(fakeB.sessions[1].currentEffort, 'low');

  // 6. Changing `cwd` resets session cleanly (`reset: true`, `afresh: true`, opens in new cwd).
  const cwdRes = ok(await hostRun(opsA, {
    op: 'room-seat-config',
    room: roomId,
    seat: 'claude',
    cwd: '/work/new-folder',
    model: 'claude-haiku',
  }));
  assert.equal(cwdRes.reset, true);
  assert.equal(cwdRes.seat.cwd, '/work/new-folder');
  assert.equal(cwdRes.seat.model, 'claude-haiku');
  ok(await hostRun(opsA, { op: 'room-say', room: roomId, to: 'claude', text: 'work in new folder' }));
  await until(() => fakeA.sessions.length === 2 && fakeA.sessions[1].submitted.length >= 1);
  assert.equal(fakeA.sessions[1].resumed, false, 'cwd change opened a fresh session');
  assert.equal(fakeA.sessions[1].cwd, '/work/new-folder');
  assert.equal(fakeA.sessions[1].currentModel, 'claude-haiku');
  assert.match(fakeA.sessions[1].submitted[0], /this one is new/, 'fresh session received afresh room context');
  assert.ok(readRoomLog(hubA, roomId).all().some(r => r.by === 'claude' && r.afresh === true));
});

test('dsh-peer implements open/setModel/setEffort/describe with provider/model, catalog resolution, cold sessions, and hub delegation', async t => {
  const root = mkdtempSync(join(tmpdir(), 'dsh-peer-model-'));
  const chains = new Map(), agents = new Map();
  let createdSeq = 0;
  const selectCalls = [];

  const makeFakeAgent = (id, cwd, initialSelection) => {
    let selected = initialSelection ? { ...initialSelection } : undefined;
    return {
      status: 'idle',
      ctx: { plugin() {} },
      session: { id, header: { cwd, origin: 'user' }, snapshotEvents: () => [] },
      model: {
        current: () => selected,
        select: next => {
          selectCalls.push([id, next]);
          selected = { ...next };
        },
      },
    };
  };

  let createCold = false;
  const ctx = {
    logger: { warn() {} },
    on(name, handler, first) {
      const chain = chains.get(name) ?? chains.set(name, []).get(name);
      chain[first ? 'unshift' : 'push'](handler);
      return () => chain.splice(chain.indexOf(handler), 1);
    },
    emit(name, payload) {
      for (const h of chains.get(name) ?? []) h(payload);
    },
    get(name) {
      if (name === 'agents') return { get: id => agents.get(id), list: () => [...agents.values()] };
      if (name === 'llm') {
        return {
          listProviders: () => [{ id: 'deepseek' }, { id: 'openai' }],
          listModels: async provider => (provider === 'deepseek' ? [{ id: 'deepseek-chat' }, { id: 'deepseek-reasoner' }] : [{ id: 'gpt-5' }]),
        };
      }
      if (name === 'sessionController') {
        return {
          resolveAgent: async id => (agents.has(id) ? { agent: agents.get(id) } : { session: { id } }),
          create: async ({ cwd }) => {
            const id = `d${++createdSeq}`;
            if (!createCold) agents.set(id, makeFakeAgent(id, cwd, { provider: 'deepseek', model: 'deepseek-chat' }));
            return { sessionId: id };
          },
        };
      }
      return undefined;
    },
  };

  const defaults = new PeerDefaults(root);
  await defaults.keep({ dsh: { model: 'deepseek/deepseek-chat', effort: 'medium', mode: 'acceptEdits' } });
  const dsh = mountDshPeer(ctx, { getPeers: () => hub.peers, wanted: () => true, peerDefaults: defaults });
  const fake = makeRichModule();
  const hub = new BridgeHub({ dataRoot: root, load: async () => fake.module, peers: [dsh.driver] });
  dsh.use(hub.peers);
  const ops = bridgeCommands(hub);
  t.after(async () => {
    await hub.dispose().catch(() => {});
    rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
  });

  // 1. Fresh open inherits peerDefaults.dsh.{model, effort, mode}.
  const k1 = await hub.peers.open('dsh', '/work');
  assert.deepEqual(selectCalls.at(-1), ['d1', { provider: 'deepseek', model: 'deepseek-chat', reasoningEffort: 'medium' }]);
  assert.equal(dsh.driver.describe(k1).model, 'deepseek/deepseek-chat');
  assert.equal(dsh.driver.describe(k1).effort, 'medium');
  assert.equal(dsh.driver.describe(k1).mode, 'acceptEdits');

  // 2. Per-seat open overrides peerDefaults with provider/model + effort.
  const k2 = await hub.peers.open('dsh', '/work', undefined, undefined, { model: 'openai/gpt-5', effort: 'high', mode: 'bypassPermissions' });
  assert.deepEqual(selectCalls.at(-1), ['d2', { provider: 'openai', model: 'gpt-5', reasoningEffort: 'high' }]);
  assert.equal(dsh.driver.describe(k2).model, 'openai/gpt-5');
  assert.equal(dsh.driver.describe(k2).effort, 'high');

  // 3. Bare model ID resolves provider from catalog, preserving existing reasoningEffort.
  await dsh.driver.setModel(k2, 'deepseek-reasoner');
  assert.deepEqual(selectCalls.at(-1), ['d2', { provider: 'deepseek', model: 'deepseek-reasoner', reasoningEffort: 'high' }]);
  assert.equal(dsh.driver.describe(k2).model, 'deepseek/deepseek-reasoner');
  assert.equal(dsh.driver.describe(k2).effort, 'high');

  // 4. Bare model ID not in catalog falls back to agent.model.current().provider.
  await dsh.driver.setModel(k2, 'custom-beta-model');
  assert.deepEqual(selectCalls.at(-1), ['d2', { provider: 'deepseek', model: 'custom-beta-model', reasoningEffort: 'high' }]);

  // 5. setEffort(key, null) clears reasoningEffort cleanly while preserving provider/model.
  await dsh.driver.setEffort(k2, null);
  assert.deepEqual(selectCalls.at(-1), ['d2', { provider: 'deepseek', model: 'custom-beta-model' }]);
  assert.equal(dsh.driver.describe(k2).effort, undefined);

  // 6. Standalone AgentHub commands `model` and `effort` delegate `dsh/*` to dsh-peer.
  ok(await bridgeRun(ops, { op: 'model', key: k2, model: 'openai/gpt-5' }));
  assert.equal(dsh.driver.describe(k2).model, 'openai/gpt-5');
  ok(await bridgeRun(ops, { op: 'effort', key: k2, effort: 'low' }));
  assert.equal(dsh.driver.describe(k2).effort, 'low');

  // 7. Resume without overrides keeps existing model/effort; resume WITH override switches it.
  const callsBeforeResume = selectCalls.length;
  await dsh.driver.open('dsh', '/work', 'd2');
  assert.equal(selectCalls.length, callsBeforeResume, 'resume without overrides does not overwrite selection');
  await dsh.driver.open('dsh', '/work', 'd2', { model: 'deepseek/deepseek-reasoner', effort: 'high' });
  assert.equal(dsh.driver.describe(k2).model, 'deepseek/deepseek-reasoner');
  assert.equal(dsh.driver.describe(k2).effort, 'high');

  // 8. Cold/lazy session stores pending model/effort and applies automatically on agent/created!
  createCold = true;
  const k3 = await dsh.driver.open('dsh', '/work', undefined, { model: 'openai/gpt-5', effort: 'high' });
  assert.equal(agents.has('d3'), false, 'cold session not materialized yet');
  const coldAgent = makeFakeAgent('d3', '/work', { provider: 'deepseek', model: 'deepseek-chat' });
  agents.set('d3', coldAgent);
  ctx.emit('agent/created', { agent: coldAgent });
  await until(() => coldAgent.model.current()?.model === 'gpt-5');
  assert.deepEqual(coldAgent.model.current(), { provider: 'openai', model: 'gpt-5', reasoningEffort: 'high' });
  assert.equal(dsh.driver.describe(k3).model, 'openai/gpt-5');
  assert.equal(dsh.driver.describe(k3).effort, 'high');
});

test('regular room member work(invite) supports multi-instance model/effort/cwd/name, records by:caller, and enforces security boundary', async t => {
  // Verify PEER_TOOLS schema parity & security boundary (invite has no `mode`, no kick/rebind/delete tool).
  const hostWork = HOST_PEER_TOOLS.find(tool => tool.name === 'work');
  const bridgeWork = BRIDGE_PEER_TOOLS.find(tool => tool.name === 'work');
  assert.deepEqual(hostWork, bridgeWork);
  assert.ok(hostWork.inputSchema.properties.invite, 'work tool exposes invite');
  const objVariant = hostWork.inputSchema.properties.invite.items.oneOf.find(s => s.type === 'object');
  assert.equal(Object.hasOwn(objVariant.properties, 'mode'), false, 'invite schema must not expose mode');
  assert.deepEqual(Object.keys(objVariant.properties).sort(), ['agent', 'cwd', 'effort', 'model', 'name']);

  const hostA = await stage(t, ['a', 'b'], async ({ agent, key, text, call }) => {
    if (agent === 'a' && /opened a room/.test(text)) {
      // Regular member invites BOTH a 2nd instance of `a` with full config AND string shorthand `b`,
      // and atomically adds a task for the newly invited seat `"Auditor"` in one work() call!
      const view = await call('work', {
        invite: [
          'b',
          { agent: 'a', name: 'Auditor', model: 'claude-opus', effort: 'high', cwd: '/repo/audit' },
        ],
        add: [{ title: 'Audit auth', for: 'Auditor' }],
      });
      assert.match(view, /Invited b-[0-9a-z]{5} ".*", a-[0-9a-z]{5} "Auditor"\./);
      return 'invited team';
    }
    const taskId = offered(text);
    if (taskId && key.startsWith('a/2')) {
      await call('work', { take: taskId });
      await call('work', { done: 'audit clean' });
      return 'PASS';
    }
    return 'PASS';
  }, undefined, 'host-a');

  const id = await hostA.rooms.open({ agents: ['a'], cwd: '/repo', text: 'Need help' });
  await hostA.settle();

  const log = hostA.room(id);
  const seatsList = [...log.seats().values()];
  assert.equal(seatsList.length, 3);
  assert.equal(seatsList[0].id, 'a');
  const invitedB = seatsList[1];
  const auditor = seatsList[2];
  assert.match(invitedB.id, /^b-[0-9a-z]{5}$/);
  assert.match(auditor.id, /^a-[0-9a-z]{5}$/);
  assert.equal(auditor.name, 'Auditor');
  assert.equal(auditor.model, 'claude-opus');
  assert.equal(auditor.effort, 'high');
  assert.equal(auditor.cwd, '/repo/audit');
  assert.equal(auditor.mode, undefined, 'invited seat must never get an elevated mode');

  // Verify CRDT seat records recorded `by: 'a'` (the calling member seat, NOT 'you').
  const invitedRecords = log.all().filter(r => r.seat && (r.seat.id === invitedB.id || r.seat.id === auditor.id));
  assert.equal(invitedRecords.length, 2);
  assert.ok(invitedRecords.every(r => r.by === 'a'), 'seat record carries caller seat id in `by`');
  assert.ok(hostA.tasks(id).includes(`Audit auth done ${auditor.id} audit clean`), 'newly invited Auditor completed its task');

  // SECURITY BOUNDARY: regular member MUST NOT be allowed to set `mode` via work(invite).
  const callerKey = 'a/1';
  const countBefore = hostA.room(id).all().length;
  await assert.rejects(
    hostA.rooms.work(callerKey, { room: id, invite: [{ agent: 'b', mode: 'bypassPermissions' }] }),
    /cannot set permission mode/,
  );
  assert.equal(hostA.room(id).all().length, countBefore, 'rejected invite wrote zero CRDT records');

  // SECURITY BOUNDARY: unreachable agent rejects cleanly.
  await assert.rejects(
    hostA.rooms.work(callerKey, { room: id, invite: ['ghost-agent'] }),
    /there is no ghost-agent/,
  );

  // SECURITY BOUNDARY: non-member and removed member cannot invite into the room.
  const outsiderKey = await hostA.open('b');
  await assert.rejects(
    hostA.rooms.work(outsiderKey, { room: id, invite: ['a'] }),
    /you are not in/,
  );
  await hostA.rooms.removeSeat({ room: id, seat: 'a' });
  await assert.rejects(
    hostA.rooms.work(callerKey, { room: id, invite: ['b'] }),
    /you are not in/,
  );

  // Active seats cap (16) also enforced for work(invite).
  const auditorKey = 'a/2';
  const remaining = 16 - hostA.room(id).seats().size;
  await assert.rejects(
    hostA.rooms.work(auditorKey, { room: id, invite: Array.from({ length: remaining + 1 }, () => 'b') }),
    /at most 16/,
  );
});

test('cross-host seatRebind applies mode, model, effort sequentially so slow model switch cannot clobber effort', async t => {
  const rootA = mkdtempSync(join(tmpdir(), 'room-members-seq-a-'));
  const rootB = mkdtempSync(join(tmpdir(), 'room-members-seq-b-'));
  const fakeA = makeRichModule();
  const fakeB = makeRichModule();
  fakeB.module.claudeBackend.detect = async () => ({ installed: false });

  // Simulate Codex-like backend where setModel is slow and resets effort back to null.
  let releaseModel;
  const modelGate = new Promise(resolve => { releaseModel = resolve; });
  t.after(() => releaseModel?.());
  const origOpenB = fakeB.module.codexBackend.open;
  fakeB.module.codexBackend.open = async target => {
    const sess = await origOpenB(target);
    const origSetModel = sess.capabilities.models.set;
    const origSetEffort = sess.capabilities.effort.set;
    let modelActive = false;
    sess.capabilities.models.set = async args => {
      if (args.model === 'o3-slow') {
        modelActive = true;
        await modelGate;
        // Resets effort when model switches, matching backends that clamp effort on model change.
        await origSetEffort(null);
        modelActive = false;
      }
      return origSetModel(args);
    };
    sess.capabilities.effort.set = async effort => {
      assert.equal(modelActive, false, 'setEffort must not run concurrently while setModel is still in flight');
      return origSetEffort(effort);
    };
    return sess;
  };

  const hubA = new HostHub({ dataRoot: rootA, maxLive: 8, load: async () => fakeA.module, peers: [] });
  const hubB = new HostHub({ dataRoot: rootB, maxLive: 8, load: async () => fakeB.module, peers: [] });
  t.after(async () => {
    await hubA.dispose().catch(() => {});
    await hubB.dispose().catch(() => {});
    rmSync(rootA, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
    rmSync(rootB, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
  });

  await hubA.list();
  await hubB.list();
  const phone = new Node('phone');
  const cutA = linkNodes(phone, hubA.node);
  const cutB = linkNodes(phone, hubB.node);
  t.after(() => { cutA(); cutB(); });
  await until(() => hubA.rooms.others.agents().some(a => a.agent === 'codex'));
  const remoteCodex = hubA.rooms.others.agents().find(a => a.agent === 'codex').id;

  const opsA = hostCommands(hubA);
  const { room: roomId } = ok(await hostRun(opsA, {
    op: 'room-open',
    title: 'Seq config',
    cwd: '/work',
    text: 'Go',
    members: [
      { agent: 'claude', first: true },
      { agent: remoteCodex, first: true },
    ],
  }));
  await until(() => fakeB.sessions.length === 1 && fakeB.sessions[0].submitted.length >= 1);
  const remoteSess = fakeB.sessions[0];

  ok(await hostRun(opsA, {
    op: 'room-seat-config',
    room: roomId,
    seat: 'codex',
    mode: 'bypassPermissions',
    model: 'o3-slow',
    effort: 'high',
  }));
  await sleep(50);
  releaseModel();
  await until(() => remoteSess.currentModel === 'o3-slow' && remoteSess.currentEffort === 'high' && remoteSess.currentMode === 'bypassPermissions');
  const codexOps = fakeB.calls.filter(([k]) => k === `codex/${remoteSess.ref.sessionId}`).map(([, op, val]) => `${op}:${val}`);
  assert.deepEqual(codexOps.slice(-4), ['mode:bypassPermissions', 'effort:null', 'model:o3-slow', 'effort:high']);
});

test('dsh-peer falls back to agentDefaultModel when current() is undefined and preserves concurrent setEffort during parseModel', async t => {
  const root = mkdtempSync(join(tmpdir(), 'dsh-peer-fallback-'));
  t.after(() => rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 }));

  const chains = new Map(), agents = new Map();
  const selectCalls = [];
  let createdSeq = 0;
  let defaultSel = { provider: 'deepseek', model: 'deepseek-chat' };
  let catalogGate;

  const makeAgent = (id, cwd, initialSelection) => {
    let selected = initialSelection ? { ...initialSelection } : undefined;
    return {
      status: 'idle',
      ctx: { plugin() {} },
      session: { id, header: { cwd, origin: 'user' }, snapshotEvents: () => [] },
      model: {
        current: () => selected,
        select: next => {
          selectCalls.push([id, next]);
          selected = { ...next };
        },
      },
    };
  };

  const ctx = {
    logger: { warn() {} },
    on(name, handler, first) {
      const chain = chains.get(name) ?? chains.set(name, []).get(name);
      chain[first ? 'unshift' : 'push'](handler);
      return () => chain.splice(chain.indexOf(handler), 1);
    },
    get(name) {
      if (name === 'agents') return { get: id => agents.get(id), list: () => [...agents.values()] };
      if (name === 'agentDefaultModel') return { currentSelection: () => defaultSel };
      if (name === 'llm') {
        return {
          listProviders: () => [{ id: 'deepseek' }, { id: 'openai' }],
          listModels: async provider => {
            if (catalogGate) await catalogGate;
            return provider === 'deepseek' ? [{ id: 'deepseek-chat' }] : [{ id: 'gpt-5' }];
          },
        };
      }
      if (name === 'sessionController') {
        return {
          create: async ({ cwd }) => {
            const id = `d${++createdSeq}`;
            // Fresh live session starts with agent.model.current() === undefined.
            agents.set(id, makeAgent(id, cwd, undefined));
            return { sessionId: id };
          },
        };
      }
      return undefined;
    },
  };

  const dsh = mountDshPeer(ctx, { getPeers: () => ({ asking() {}, knows: () => false }), wanted: () => false });
  dsh.use({ asking() {}, knows: () => false });

  // 1. Fresh live session with current() === undefined + effort-only open falls back to agentDefaultModel.
  const k1 = await dsh.driver.open('dsh', '/work', undefined, { effort: 'high' });
  assert.deepEqual(selectCalls.at(-1), ['d1', { provider: 'deepseek', model: 'deepseek-chat', reasoningEffort: 'high' }]);
  assert.equal(dsh.driver.describe(k1).model, 'deepseek/deepseek-chat');
  assert.equal(dsh.driver.describe(k1).effort, 'high');

  // 2. Bare model ID not in catalog when current() === undefined resolves provider from agentDefaultModel.
  const k2 = await dsh.driver.open('dsh', '/work', undefined, { model: 'custom-unlisted' });
  assert.deepEqual(selectCalls.at(-1), ['d2', { provider: 'deepseek', model: 'custom-unlisted' }]);
  assert.equal(dsh.driver.describe(k2).model, 'deepseek/custom-unlisted');

  // 3. When BOTH current() and agentDefaultModel are undefined, effort-only setEffort rejects and does NOT falsely advertise effort.
  defaultSel = undefined;
  const k3 = await dsh.driver.open('dsh', '/work');
  await assert.rejects(dsh.driver.setEffort(k3, 'high'), /no model is selected/);
  assert.equal(dsh.driver.describe(k3).effort, undefined);

  // 4. Concurrent setEffort during async parseModel is preserved instead of overwritten by stale pre-await selection.
  defaultSel = { provider: 'deepseek', model: 'deepseek-chat' };
  const k4 = await dsh.driver.open('dsh', '/work', undefined, { model: 'deepseek/deepseek-chat' });
  let releaseCatalog;
  catalogGate = new Promise(resolve => { releaseCatalog = resolve; });
  const switching = dsh.driver.setModel(k4, 'gpt-5');
  await sleep(10);
  await dsh.driver.setEffort(k4, 'high');
  releaseCatalog();
  catalogGate = undefined;
  await switching;
  assert.deepEqual(agents.get('d4').model.current(), { provider: 'openai', model: 'gpt-5', reasoningEffort: 'high' });
  assert.equal(dsh.driver.describe(k4).model, 'openai/gpt-5');
  assert.equal(dsh.driver.describe(k4).effort, 'high');
});

test('configureSeat guards concurrent removal, syncs existing config to live rebound session, rejects duplicate session, and avoids cold afresh', async t => {
  const root = mkdtempSync(join(tmpdir(), 'room-members-edge-'));
  const fake = makeRichModule();
  let modelGate, releaseModel;
  const origOpen = fake.module.claudeBackend.open;
  fake.module.claudeBackend.open = async target => {
    const sess = await origOpen(target);
    const origSetModel = sess.capabilities.models.set;
    sess.capabilities.models.set = async args => {
      if (args.model === 'claude-gated' && modelGate) await modelGate;
      return origSetModel(args);
    };
    return sess;
  };
  const hub = new HostHub({ dataRoot: root, maxLive: 8, load: async () => fake.module, peers: [] });
  t.after(async () => {
    releaseModel?.();
    await hub.dispose().catch(() => {});
    rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
  });
  await hub.list();
  const ops = hostCommands(hub);

  const { room: roomId } = ok(await hostRun(ops, {
    op: 'room-open',
    title: 'Edge cases',
    cwd: '/work',
    text: 'Start only first seat',
    members: [
      { agent: 'claude', name: 'Active', mode: 'acceptEdits', model: 'claude-opus', effort: 'high', first: true },
      { agent: 'claude', name: 'Cold', cwd: '/work/cold', first: false },
    ],
  }));
  await until(() => fake.sessions.length === 1 && fake.sessions[0].submitted.length >= 1);
  const activeKey = `claude/${fake.sessions[0].ref.sessionId}`;

  // 1. Cold unwoken seat: editing `cwd` before first wake does NOT emit spurious `afresh: true`.
  const coldCfg = ok(await hostRun(ops, { op: 'room-seat-config', room: roomId, seat: 'claude-2', cwd: '/work/cold-2' }));
  assert.equal(coldCfg.reset, true);
  assert.equal(coldCfg.seat.cwd, '/work/cold-2');
  ok(await hostRun(ops, { op: 'room-say', room: roomId, to: 'claude-2', text: 'first wake' }));
  await until(() => fake.sessions.length === 2 && fake.sessions[1].submitted.length >= 1);
  assert.equal(fake.sessions[1].cwd, '/work/cold-2');
  assert.equal(readRoomLog(hub, roomId).all().some(r => r.by === 'claude-2' && r.afresh === true), false, 'cold seat first wake must not emit afresh');

  // 2. Duplicate session rejection: cannot rebind claude-2 to claude's active session handle.
  const dup = await hostRun(ops, { op: 'room-seat-config', room: roomId, seat: 'claude-2', session: activeKey });
  assert.equal(dup.ok, false);
  assert.match(dup.error.message, /already bound/);

  // 3. Rebinding `claude` to a separate already-live session WITHOUT repeating mode/model/effort syncs its existing CRDT overrides.
  const spareKey = await hub.start({ backendId: 'claude', target: { kind: 'create', cwd: '/work' } });
  const spareSess = fake.sessions.at(-1);
  assert.equal(spareSess.currentModel, 'claude-default');
  assert.equal(spareSess.currentEffort, null);
  assert.equal(spareSess.currentMode, 'default');
  const rebound = ok(await hostRun(ops, { op: 'room-seat-config', room: roomId, seat: 'claude', session: spareKey }));
  assert.equal(rebound.reset, true);
  assert.equal(spareSess.currentMode, 'acceptEdits', 'existing seat mode synced to newly bound live session');
  assert.equal(spareSess.currentModel, 'claude-opus', 'existing seat model synced to newly bound live session');
  assert.equal(spareSess.currentEffort, 'high', 'existing seat effort synced to newly bound live session');

  // 4. Concurrent seat removal during configureSeat's live setModel does NOT throw TypeError.
  modelGate = new Promise(resolve => { releaseModel = resolve; });
  const pendingCfg = hostRun(ops, { op: 'room-seat-config', room: roomId, seat: 'claude', model: 'claude-gated' });
  await sleep(20);
  ok(await hostRun(ops, { op: 'room-seat-remove', room: roomId, seat: 'claude' }));
  releaseModel();
  const cfgAfterRemove = ok(await pendingCfg);
  assert.equal(cfgAfterRemove.seat.id, 'claude');
  assert.equal(cfgAfterRemove.seat.model, 'claude-gated');
});

test('cross-host concurrent addSeat and work(invite) avoid CRDT seat ID collisions and preserve distinct routing', async t => {
  const mentionsSeen = [];
  const makeHandler = hostTag => async ({ key, text, call }) => {
    const taskId = offered(text);
    if (taskId) {
      await call('work', { take: taskId });
      await call('work', { done: `${hostTag}:${key}` });
      return 'PASS';
    }
    if (/ping /.test(text)) {
      mentionsSeen.push({ hostTag, key, text });
      return `ack:${hostTag}:${key}`;
    }
    return 'PASS';
  };

  // Both hosts expose backend `codex` so concurrent invites on either side target the exact same base ID.
  const hostA = await stage(t, ['codex'], makeHandler('A'), undefined, 'host-a');
  const hostB = await stage(t, ['codex'], makeHandler('B'), undefined, 'host-b');

  const phone = new Node('phone');
  let cutA = linkNodes(phone, hostA.node);
  const cutB = linkNodes(phone, hostB.node);
  t.after(() => { cutA(); cutB(); });
  await until(() => hostA.rooms.others.agents().some(a => a.agent === 'codex'));
  const remoteCodexB = hostA.rooms.others.agents().find(a => a.agent === 'codex').id;

  // Initial room open stays clean sequential (`codex` on A, `codex-2` on B).
  const id = await hostA.rooms.open({
    cwd: '/work',
    text: 'sync room',
    members: [
      { agent: 'codex', name: 'HostA-Root', first: true },
      { agent: remoteCodexB, name: 'HostB-Root', first: true },
    ],
  });
  await until(() => hostA.room(id).seats().size === 2 && hostB.room(id).seats().size === 2);
  assert.deepEqual([...hostA.room(id).seats().keys()], ['codex', 'codex-2']);
  await hostA.settle();
  await hostB.settle();

  // Partition Host A from Host B before concurrent dynamic additions.
  cutA();

  // 1) Concurrent addSeat on both partitioned hosts targeting backend `codex` + dedicated tasks for each.
  const { seats: [addedA] } = await hostA.rooms.addSeat({ room: id, members: [{ agent: 'codex', name: 'East-Add' }] });
  const { seats: [addedB] } = await hostB.rooms.addSeat({ room: id, members: [{ agent: 'codex', name: 'West-Add' }] });
  assert.match(addedA.id, /^codex-[0-9a-z]{5}$/);
  assert.match(addedB.id, /^codex-[0-9a-z]{5}$/);
  assert.notEqual(addedA.id, addedB.id);
  await hostA.rooms.add({ room: id, title: 'task for East-Add', to: addedA.id });
  await hostB.rooms.add({ room: id, title: 'task for West-Add', to: addedB.id });

  // 2) Concurrent work(invite) on both partitioned hosts targeting backend `codex` + dedicated tasks for each.
  const keyA = [...hostA.sessions.keys()][0];
  const keyB = [...hostB.sessions.keys()][0];
  await hostA.rooms.work(keyA, {
    room: id,
    invite: [{ agent: 'codex', name: 'East-Invite' }],
    add: [{ title: 'task for East-Invite', for: 'East-Invite' }],
  });
  await hostB.rooms.work(keyB, {
    room: id,
    invite: [{ agent: 'codex', name: 'West-Invite' }],
    add: [{ title: 'task for West-Invite', for: 'West-Invite' }],
  });
  const invitedA = [...hostA.room(id).seats().values()].find(s => s.name === 'East-Invite');
  const invitedB = [...hostB.room(id).seats().values()].find(s => s.name === 'West-Invite');
  assert.ok(invitedA && invitedB);
  assert.match(invitedA.id, /^codex-[0-9a-z]{5}$/);
  assert.match(invitedB.id, /^codex-[0-9a-z]{5}$/);
  assert.notEqual(invitedA.id, invitedB.id);

  // Reconnect and wait for CRDT logs on both hosts to converge: ALL 6 seats must survive!
  cutA = linkNodes(phone, hostA.node);
  await until(() => hostA.room(id).seats().size === 6 && hostB.room(id).seats().size === 6);

  const idsA = [...hostA.room(id).seats().keys()].sort();
  const idsB = [...hostB.room(id).seats().keys()].sort();
  assert.deepEqual(idsA, idsB);
  for (const seat of [addedA, addedB, invitedA, invitedB]) {
    assert.ok(hostA.room(id).seats().has(seat.id), `Host A retained ${seat.id}`);
    assert.ok(hostB.room(id).seats().has(seat.id), `Host B retained ${seat.id}`);
  }

  // All 4 tasks complete on their respective distinct seats!
  await until(() =>
    hostA.tasks(id).some(line => line.includes(`task for East-Add done ${addedA.id}`))
    && hostA.tasks(id).some(line => line.includes(`task for West-Add done ${addedB.id}`))
    && hostA.tasks(id).some(line => line.includes(`task for East-Invite done ${invitedA.id}`))
    && hostA.tasks(id).some(line => line.includes(`task for West-Invite done ${invitedB.id}`)),
  );

  // Generated IDs also work directly with `@mention` routing across hosts!
  mentionsSeen.length = 0;
  await hostA.rooms.say({ room: id, text: `@${addedA.id} @${addedB.id} ping both` });
  await until(() =>
    mentionsSeen.some(m => m.hostTag === 'A' && /ping both/.test(m.text))
    && mentionsSeen.some(m => m.hostTag === 'B' && /ping both/.test(m.text)),
  );
});

test('Hive Codex and Claude per-seat model/effort/mode do not pollute host shared prefs.json', async t => {
  const root = mkdtempSync(join(tmpdir(), 'room-members-prefs-'));
  const codexDir = join(root, 'backends', 'codex');
  const claudeDir = join(root, 'backends', 'claude');

  // Seed real host shared prefs stores before opening any Hive seats.
  const hostCodexPrefs = fileCodexPrefs(codexDir);
  hostCodexPrefs.write({ model: 'gpt-5.4', effort: 'medium', mode: 'auto' });
  const hostClaudePrefs = fileClaudePrefs(claudeDir);
  hostClaudePrefs.write({ model: 'claude-sonnet-4-6', effort: 'medium', permissionMode: 'default' });

  const sessions = [];
  let seq = 0;
  const makePrefsBackedSession = ({ backendId, sessionId, cwd, prefs, modeField }) => {
    const initial = prefs.read();
    const listeners = new Set();
    let currentModel = initial.model ?? `${backendId}-fallback`;
    let currentEffort = initial.effort ?? null;
    let currentMode = initial[modeField] ?? 'default';
    const emit = batch => { for (const listener of listeners) listener(batch); };
    const session = {
      ref: { backendId, sessionId },
      cwd,
      status: 'idle',
      submitted: [],
      get currentModel() { return currentModel; },
      get currentEffort() { return currentEffort; },
      get currentMode() { return currentMode; },
      capabilities: {
        native: {},
        models: {
          list: async () => [{ id: currentModel }],
          current: () => ({ model: currentModel }),
          set: async ({ model }) => {
            currentModel = model;
            prefs.write({ model });
            emit([{ type: 'model.changed', model }]);
            return { kind: 'switched' };
          },
        },
        effort: {
          levels: () => [{ id: 'low', label: 'Low' }, { id: 'medium', label: 'Medium' }, { id: 'high', label: 'High' }],
          current: () => currentEffort ?? undefined,
          set: async effort => {
            currentEffort = effort ?? null;
            prefs.write({ effort });
            emit([{ type: 'effort.changed', effort: currentEffort }]);
          },
        },
        modes: {
          list: () => [{ id: 'default', label: 'Default' }, { id: 'auto', label: 'Auto' }, { id: 'read-only', label: 'Read Only' }, { id: 'full-access', label: 'Full Access' }, { id: 'bypassPermissions', label: 'Bypass' }],
          current: () => currentMode,
          set: async mode => {
            currentMode = mode;
            prefs.write({ [modeField]: mode, ...(backendId === 'codex' ? { plan: mode === 'plan' } : {}) });
            emit([{ type: 'mode.changed', modeId: mode }]);
          },
        },
      },
      history: async () => [],
      subscribe(listener) { listeners.add(listener); return () => listeners.delete(listener); },
      async submit(input) {
        session.submitted.push(input.text);
        const turn = session.submitted.length;
        session.status = 'running';
        emit([
          { type: 'turn.start', turn },
          { type: 'user.message', turn, id: input.clientMessageId, text: input.text },
          { type: 'assistant.message', turn, anchor: `a-${turn}`, blocks: [{ type: 'text', text: 'ok' }] },
          { type: 'turn.end', turn, reason: { kind: 'completed' } },
        ]);
        session.status = 'idle';
        return { accepted: true };
      },
      async cancel() { return { outcome: 'confirmed' }; },
      async dispose() { session.status = 'disposed'; },
    };
    sessions.push(session);
    return session;
  };

  // Mirrors vendored agent-backends.mjs: codexBackend.open accepts `options.prefs`; claudeBackend.open always uses fileClaudePrefs(host.dataDir).
  const fakeModule = {
    fileCodexPrefs,
    fileClaudePrefs,
    codexBackend: {
      id: 'codex',
      descriptor: { label: 'Codex' },
      detect: async () => ({ installed: true, auth: 'ok', version: '1.0.0' }),
      async open(target, host, options = {}) {
        const prefs = options.prefs ?? fileCodexPrefs(host.dataDir, host.debug);
        const sessionId = target.kind === 'resume' ? target.sessionId : `c${++seq}`;
        return makePrefsBackedSession({ backendId: 'codex', sessionId, cwd: target.cwd ?? host.cwd, prefs, modeField: 'mode' });
      },
    },
    claudeBackend: {
      id: 'claude',
      descriptor: { label: 'Claude Code' },
      detect: async () => ({ installed: true, auth: 'ok', version: '1.0.0' }),
      async open(target, host) {
        const prefs = fileClaudePrefs(host.dataDir, host.debug);
        const sessionId = target.kind === 'resume' ? target.sessionId : `cl${++seq}`;
        return makePrefsBackedSession({ backendId: 'claude', sessionId, cwd: target.cwd ?? host.cwd, prefs, modeField: 'permissionMode' });
      },
    },
    ACP_PRESETS: [],
    createAcpBackend: spec => ({
      id: `acp:${spec.key}`,
      descriptor: { label: spec.label },
      detect: async () => ({ installed: false }),
    }),
    useClaudeSdkModule() {},
    closeAllCodexHubs() {},
  };

  const hub = new HostHub({ dataRoot: root, maxLive: 8, load: async () => fakeModule, peers: [] });
  t.after(async () => {
    await hub.dispose().catch(() => {});
    rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
  });
  await hub.list();
  const ops = hostCommands(hub);

  // 1) Open Codex seat A with non-default model/effort/mode, and leave Codex seat B with default config.
  const { room: roomId } = ok(await hostRun(ops, {
    op: 'room-open',
    title: 'Prefs isolation',
    cwd: '/work',
    text: 'Start seat A',
    members: [
      { agent: 'codex', name: 'OverrideA', model: 'o4-mini', effort: 'low', mode: 'full-access', first: true },
      { agent: 'codex', name: 'DefaultB', first: false },
    ],
  }));
  await until(() => sessions.length === 1 && sessions[0].submitted.length >= 1);
  const seatASess = sessions[0];
  assert.equal(seatASess.currentModel, 'o4-mini');
  assert.equal(seatASess.currentEffort, 'low');
  assert.equal(seatASess.currentMode, 'full-access');
  assert.deepEqual(hostCodexPrefs.read(), { model: 'gpt-5.4', effort: 'medium', mode: 'auto' }, 'opening Codex seat A must not mutate shared prefs.json');

  // 2) Reconfigure Codex seat A in-place via room-seat-config: prefs.json STILL untouched.
  ok(await hostRun(ops, {
    op: 'room-seat-config',
    room: roomId,
    seat: 'codex',
    model: 'o3-pro',
    effort: 'high',
    mode: 'read-only',
  }));
  assert.equal(seatASess.currentModel, 'o3-pro');
  assert.equal(seatASess.currentEffort, 'high');
  assert.equal(seatASess.currentMode, 'read-only');
  assert.deepEqual(hostCodexPrefs.read(), { model: 'gpt-5.4', effort: 'medium', mode: 'auto' }, 'configuring Codex seat A must not mutate shared prefs.json');

  // 3) Wake default Codex seat B: MUST inherit the original host defaults, NOT seat A's override!
  ok(await hostRun(ops, { op: 'room-say', room: roomId, to: 'codex-2', text: 'wake default seat B' }));
  await until(() => sessions.length === 2 && sessions[1].submitted.length >= 1);
  const seatBSess = sessions[1];
  assert.equal(seatBSess.currentModel, 'gpt-5.4', 'default Codex seat B must inherit original host default model');
  assert.equal(seatBSess.currentEffort, 'medium', 'default Codex seat B must inherit original host default effort');
  assert.equal(seatBSess.currentMode, 'auto', 'default Codex seat B must inherit original host default mode');

  // 4) Pre-existing normal chat Codex session bound into a seat: Hive seat config still does not mutate host prefs,
  //    while direct non-Hive chat `hub.setModel` DOES persist as expected.
  const chatKey = await hub.start({ backendId: 'codex', target: { kind: 'create', cwd: '/work' } });
  const chatSess = sessions.at(-1);
  assert.equal(chatSess.currentModel, 'gpt-5.4');
  ok(await hostRun(ops, { op: 'room-seat-config', room: roomId, seat: 'codex-2', session: chatKey, model: 'o4-mini', effort: 'low' }));
  assert.equal(chatSess.currentModel, 'o4-mini');
  assert.deepEqual(hostCodexPrefs.read(), { model: 'gpt-5.4', effort: 'medium', mode: 'auto' }, 'rebound chat session configured by Hive must not mutate shared prefs.json');

  await hub.setModel(chatKey, 'gpt-5.4-pro');
  assert.equal(hostCodexPrefs.read().model, 'gpt-5.4-pro', 'direct non-Hive chat setModel still persists user preference');

  // 5) Claude Hive seats also preserve shared claude prefs.json (even without options.prefs support on claudeBackend.open).
  const { room: claudeRoom } = ok(await hostRun(ops, {
    op: 'room-open',
    title: 'Claude prefs isolation',
    cwd: '/work',
    text: 'Start claude A',
    members: [
      { agent: 'claude', name: 'ClaudeOverride', model: 'claude-opus-4-6', effort: 'high', mode: 'bypassPermissions', first: true },
      { agent: 'claude', name: 'ClaudeDefault', first: false },
    ],
  }));
  await until(() => sessions.filter(s => s.ref.backendId === 'claude').length === 1 && sessions.at(-1).submitted.length >= 1);
  assert.deepEqual(hostClaudePrefs.read(), { model: 'claude-sonnet-4-6', effort: 'medium', permissionMode: 'default' });
  ok(await hostRun(ops, { op: 'room-say', room: claudeRoom, to: 'claude-2', text: 'wake default claude B' }));
  await until(() => sessions.filter(s => s.ref.backendId === 'claude').length === 2 && sessions.at(-1).submitted.length >= 1);
  const claudeDefault = sessions.filter(s => s.ref.backendId === 'claude')[1];
  assert.equal(claudeDefault.currentModel, 'claude-sonnet-4-6');
  assert.equal(claudeDefault.currentEffort, 'medium');
  assert.equal(claudeDefault.currentMode, 'default');
});
