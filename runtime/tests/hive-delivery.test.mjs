// Exercise the asynchronous host boundary, beyond synchronous feed acknowledgements.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setTimeout as sleep } from 'node:timers/promises';
import { sizeOf } from '../agent-host/lib/hive/feed.js';
import { Node } from '../agent-host/lib/hive/node.js';
import { stage, tick } from './fixtures/room-stage.mjs';

async function until(check) {
  const end = Date.now() + 5000;
  while (!check()) {
    assert(Date.now() < end, `timed out waiting for ${check}`);
    await sleep(5);
  }
}

function connect(a, b, inspect = () => {}) {
  let up = true;
  const out = (from, other) => frame => {
    const payload = JSON.stringify(frame);
    inspect(from.id, frame);
    setImmediate(() => up && other().receive(JSON.parse(payload)));
  };
  const left = a.link(b.id, out(a, () => right)), right = b.link(a.id, out(b, () => left));
  return () => { up = false; left.down(); right.down(); };
}

async function pair(t, answer = () => 'reply') {
  const a = await stage(t, ['claude'], () => 'PASS', undefined, 'A');
  const b = await stage(t, ['codex'], answer, undefined, 'B');
  const phone = new Node('phone');
  const cutA = connect(a.node, phone), cutB = connect(b.node, phone);
  await until(() => a.rooms.others.agents().length && b.rooms.others.agents().length);
  const key = await a.open('claude'), to = b.rooms.self;
  const send = args => a.peers.call(key, 'send', { to: `codex@${to}`, ...args });
  return { a, b, phone, cutA, cutB, key, send };
}

test('a withdrawal while opening prevents delivery, even after both frames have been acknowledged', async t => {
  const { a, b, send } = await pair(t);
  const gate = Promise.withResolvers();
  let started = false;
  b.peers.folder = () => { started = true; return gate.promise; };
  await send({ message: 'cancel me' });
  await until(() => started);
  assert.equal(await send({ cancel: 'a1' }), 'a1 is withdrawn.');
  await until(() => a.node.feed('to/B').floor >= 2);
  gate.resolve('/work');
  await b.settle();
  assert.equal([...b.sessions.values()].reduce((n, s) => n + s.turns, 0), 0);
});

test('a delayed open from a retired node cannot answer a reused local ask number', async t => {
  const { a, b, phone, cutA, send } = await pair(t, ({ text }) => text.includes('old-job') ? 'OLD-RESULT' : 'NEW-RESULT');
  const old = Promise.withResolvers(), fresh = Promise.withResolvers();
  let calls = 0;
  b.peers.folder = () => ++calls === 1 ? old.promise : fresh.promise;
  await send({ message: 'old-job' });
  await until(() => calls === 1);
  cutA();
  await a.rooms.dispose();
  const next = await stage(t, ['claude'], () => 'PASS', a.dataRoot, 'A-new');
  connect(next.node, phone);
  await until(() => b.rooms.others.nodeOf(a.rooms.self) === 'A-new' && next.rooms.others.agents().length);
  const key = await next.open('claude');
  assert.match(await next.peers.call(key, 'send', { to: `codex@${b.rooms.self}`, message: 'new-job' }), /^a1 /);
  await until(() => calls === 2);
  old.resolve('/work');
  await b.settle();
  fresh.resolve('/work');
  await b.settle();
  assert.match(await next.peers.call(key, 'wait'), /NEW-RESULT/);
  assert.equal([...b.sessions.values()].flatMap(s => s.heard).some(text => text.includes('old-job')), false);
});

test('a note cannot be overtaken by a later ask to that session, another session stays free', async t => {
  const { a, b, send } = await pair(t);
  const target = await b.open('codex'), other = await b.open('codex');
  const to = target + '@' + b.rooms.self;
  const gate = Promise.withResolvers();
  b.peers.folder = folder => folder === 'slow' ? gate.promise : '/work';
  await send({ to, folder: 'slow', message: 'context-first', expect_reply: false });
  await send({ to, message: 'question-second' });
  await send({ to: other + '@' + b.rooms.self, message: 'independent' });
  await until(() => b.sessions.get(other).turns === 1);
  gate.resolve('/work');
  await b.settle();
  assert.match(b.sessions.get(target).heard[0], /context-first[^]*question-second/);
  assert.equal(a.node.feed('to/B').entries.size, 0);
});

test('a refused follow-up retains the answer until the asker is ready again', async t => {
  const { a, b, key, send } = await pair(t, () => 'important reply');
  const session = a.sessions.get(key);
  session.refuses = 'temporarily unavailable';
  await send({ message: 'please reply' });
  a.peers.ended(key);
  await until(() => b.node.feed('to/A').floor >= 2);
  await a.settle();
  assert(a.peers.expects(key));
  session.refuses = false;
  a.peers.rested(key);
  await a.settle();
  assert.equal(session.turns, 1);
  assert.match(session.heard[0], /important reply/);
  assert(!a.peers.expects(key));
});

test('work(with) binds exactly the selected remote conversation', async t => {
  const { a, b, key, send } = await pair(t);
  const target = await b.open('codex'), address = target + '@' + b.rooms.self;
  b.rooms.look();
  await until(() => a.rooms.others.sessions().some(s => s.key === address));
  const view = await a.peers.call(key, 'work', { title: 'reuse', with: [address] });
  const room = /^room\/\w+/.exec(view)[0];
  await send({ to: room + '/codex', message: 'continue here' });
  await until(() => [...b.sessions.values()].some(s => s.turns));
  assert.equal(b.sessions.size, 1);
  assert.match(b.sessions.get(target).heard[0], /continue here/);
  await b.settle();
});

test('large requests leave the mailbox clear and an answer is pulled once on demand', async t => {
  const question = '中'.repeat(15000), result = 'x'.repeat(3999) + '🌷' + '结果'.repeat(23000);
  const { a, b, send, key } = await pair(t, ({ text }) => text.includes(question) ? result : 'wrong request');
  const requests = [], replies = [];
  for (const [host, seen] of [[a, requests], [b, replies]]) {
    const send = host.node.send.bind(host.node);
    host.node.send = (target, body) => { seen.push(body); return send(target, body); };
  }
  await send({ message: question });
  const preview = await a.peers.call(key, 'wait');
  assert.match(preview, /read\(from: "a1"\)/);
  assert(!preview.includes('结果'));
  assert(requests[0].content);
  assert(!requests[0].text);
  assert(replies.some(row => row.accepted === requests[0].ask));
  assert.equal(replies.find(row => row.answer).text.length, 3999);
  assert.equal([...a.node.feeds.keys()].some(k => k.includes('/body/')), false);
  assert.equal(await a.peers.call(key, 'read', { from: 'a1' }), result);
  await tick();
  assert(![...a.node.subscriptions].some(s => s.feed.includes('/body/')));
  assert.equal(await a.peers.call(key, 'read', { from: 'a1' }), result);
});

test('legacy neighbour echoes an opaque id but receives no content references', async t => {
  const { a, b, key, send } = await pair(t);
  const text = '问'.repeat(20000);
  const here = [...b.node.feed('hive').entries.values()].find(([, row]) => row.here)[1].here;
  b.node.feed('hive').append({ here: { ...here, features: undefined } });
  await until(() => !a.rooms.others.supports(b.rooms.self, 'bodies'));
  let received;
  b.node.onMessage = (from, request) => {
    received = request;
    b.node.send(from, { answer: 'retired.a1', state: 'answered', text: 'stale' });
    b.node.send(from, { answer: request.ask, state: 'answered', text: 'compatible' });
  };
  await send({ message: text });
  assert.match(await a.peers.call(key, 'wait'), /compatible/);
  assert.equal(received.text, text);
  assert.equal(received.content, undefined);
  assert.equal(received.root, received.ask);
});

test('unread remote answer stays bound to its producing node and expires explicitly', async t => {
  const { a, b, key, send } = await pair(t, () => 'x'.repeat(5000));
  await send({ message: 'long answer' });
  assert.match(await a.peers.call(key, 'wait'), /cut/);
  b.rooms.others.bodies.dispose();
  await assert.rejects(a.peers.call(key, 'read', { from: 'a1' }), /no longer has/);
  assert(![...a.node.subscriptions].some(s => s.feed.includes('/body/')));
});

test('live chat fans out once per link, replicas fill missing history after its original writer leaves', async t => {
  const phone = new Node('phone'), hosts = [];
  let copies = 0;
  const watch = (_, [type, , entries]) => {
    if (type === 'data') copies += entries?.filter(([, row]) => row.say === 'one-write').length ?? 0;
  };
  for (const agent of ['a', 'b', 'c', 'd']) {
    const host = await stage(t, [agent], () => 'PASS', undefined, agent);
    host.cut = connect(host.node, phone, watch);
    hosts.push(host);
  }
  const [a, b, c] = hosts;
  await until(() => hosts.every(h => h.rooms.others.agents().length === 3));
  const key = await a.open('a');
  const view = await a.peers.call(key, 'work', { title: 'live', with: a.rooms.others.agents().map(agent => agent.id) });
  const id = /^room\/(\w+)/.exec(view)[1], to = `room/${id}`;
  await until(() => hosts.every(h => [...h.node.subscriptions].filter(s => s.feed.endsWith(`/t/${id}/live`)).length === 3));
  await a.peers.call(key, 'send', { to, message: 'one-write' });
  await until(() => hosts.every(h => h.said(id).length === 1));
  await b.settle();
  assert.equal(copies, 4);
  c.cut();
  await until(() => !b.node.reaches('c'));
  await a.peers.call(key, 'send', { to, message: 'missed' });
  await until(() => b.said(id).length === 2);
  a.cut();
  await until(() => !b.node.reaches('a'));
  connect(c.node, phone);
  await until(() => c.said(id).length === 2);
  assert.deepEqual(c.said(id), b.said(id));
});

test('host catch-up includes chat older than the app feed window', async t => {
  const { a, b, phone, key, cutB, send } = await pair(t);
  const view = await a.peers.call(key, 'work', { title: 'history', with: [`codex@${b.rooms.self}`] });
  const id = /^room\/(\w+)/.exec(view)[1], to = `room/${id}`;
  await until(() => b.room(id).seats().size === 2);
  const member = await b.rooms.reach(to + '/codex', 'claude/1@' + a.rooms.self);
  cutB();
  await until(() => !a.node.reaches('B'));
  for (let i = 0; i <= 500; i++) await send({ to, message: 'msg-' + i });
  assert.equal(a.said(id).length, 500);
  const before = a.room(id).all().find(r => r.say === 'msg-1').id;
  connect(b.node, phone);
  await until(() => b.said(id).at(-1)?.endsWith('msg-500'));
  assert.match(b.rooms.read(member, to, { before }), /msg-0/);
});

test('incremental work shows newly free dependencies, supports full refresh and keeps claims separate from files', async t => {
  const a = await stage(t, ['claude'], () => 'PASS');
  const key = await a.open('claude');
  const work = args => a.peers.call(key, 'work', args);
  const view = await work({ title: 'release', add: [
    { title: 'develop', steps: ['code', 'test'] }, { title: 'release', needs: ['develop'] }, { title: 'other' },
  ] });
  const id = /- (t\w+) "develop"/.exec(view)[1];
  await work({ take: id });
  const step = await work({ step: 1 });
  assert.match(step, /1 of 2/);
  assert.doesNotMatch(step, /"other"/);
  assert.match(await work({ full: true, step: 2 }), /"other"/);
  await assert.rejects(work({ done: 'bad', report: { checks: [{ name: 'test', state: 'maybe' }] } }), /invalid report/);
  const report = { summary: 'implemented', changed: ['src/a'], checks: [{ name: 'test', state: 'passed' }], remaining: ['deploy'] };
  const done = await work({ done: 'details', report });
  assert.match(done, /"release": free/);
  assert.match(done, /implemented/);
  assert.doesNotMatch(done, /"other"/);
  assert.match(await work({}), /"other"/);
  const room = /room\/(\w+)/.exec(view)[1], task = a.room(room).board().get(id);
  assert.deepEqual(task.report, report);
  assert.equal(task.made, undefined);
  assert.match(a.rooms.read(key, `room/${room}/${id}`), /Reported by claude.*deploy/);
});

test('the flow budget includes the UTF-8 bytes of a serialized entry', () => {
  const entry = [1, '你好🌷'];
  assert.equal(sizeOf(entry), Buffer.byteLength(JSON.stringify(entry)));
});

test('an older sender gets its original ask id and the whole answer inline', async t => {
  const result = '答'.repeat(9000);
  const { a, b } = await pair(t, () => result);
  const here = [...a.node.feed('hive').entries.values()].find(([, row]) => row.here)[1].here;
  a.node.feed('hive').append({ here: { ...here, features: undefined } });
  await until(() => !b.rooms.others.supports(a.rooms.self, 'bodies'));
  const received = [];
  a.node.onMessage = (_, body) => received.push(body);
  a.node.send('B', { ask: 'a5', from: 'claude/1@' + a.rooms.self, label: 'CLAUDE', to: 'codex', text: 'legacy request', limit: 8 });
  await until(() => received.some(row => row.answer));
  const answer = received.find(row => row.answer);
  assert.equal(answer.answer, 'a5');
  assert.equal(answer.text, result);
  assert.equal(answer.content, undefined);
  assert(!received.some(row => row.accepted));
});

test('wait can collect a declined answer without a new automatic delivery', async t => {
  const { a, b, key, send } = await pair(t, () => 'collect this');
  a.sessions.get(key).refuses = true;
  await send({ message: 'please reply' });
  a.peers.ended(key);
  await until(() => b.node.feed('to/A').floor >= 3);
  await a.settle();
  assert.match(await a.peers.call(key, 'wait'), /collect this/);
  assert(!a.peers.expects(key));
  assert.equal(a.sessions.get(key).turns, 0);
});

test('an invited sleeping conversation resumes by handle without allocating a new session', async t => {
  const { a, b, key, send } = await pair(t);
  const target = await b.open('codex'), address = target + '@' + b.rooms.self;
  await b.peers.call(target, 'work', { title: 'original' });
  b.peers.ended(target);
  b.sessions.delete(target);
  b.peers.gone(target);
  b.rooms.look();
  await until(() => a.rooms.others.sessions().some(s => s.key === address && s.room));
  const view = await a.peers.call(key, 'work', { title: 'continue', with: [address] });
  const room = /room\/\w+/.exec(view)[0];
  await send({ to: room + '/codex', message: 'continue here' });
  assert.match(await a.peers.call(key, 'wait'), /reply/);
  assert.equal(b.sessions.size, 1);
  assert.equal(b.sessions.get(target).resumed, true);
});

test('a counter-ask received inside wait is accepted without stopping the unrelated turn on withdrawal', async t => {
  const { a, b, send } = await pair(t);
  const target = await b.open('codex');
  b.peers.started(target);
  const received = [];
  const hear = a.node.onMessage;
  a.node.onMessage = (from, body) => { received.push(body); hear(from, body); };
  await send({ to: target + '@' + b.rooms.self, message: 'counter' });
  await until(() => received.some(row => row.opened));
  assert(!received.some(row => row.accepted));
  assert.match(await b.peers.call(target, 'wait'), /counter/);
  await until(() => received.some(row => row.accepted));
  assert.match(await send({ cancel: 'a1' }), /turn continues/);
  assert(!b.sessions.get(target).stop);
  b.peers.ended(target);
});

test('withdrawing an accepted request tells the caller that stopping is still in progress', async t => {
  const gate = Promise.withResolvers();
  const { b, send } = await pair(t, () => gate.promise);
  await send({ message: 'start' });
  await until(() => b.running());
  assert.match(await send({ cancel: 'a1' }), /stop was requested/);
  gate.resolve('late');
  await b.settle();
});

test('forgetting an invited session survives log compaction and does not restore the invitation', async t => {
  const { a, b, key, send, cutB } = await pair(t);
  const target = await b.open('codex'), address = target + '@' + b.rooms.self;
  b.rooms.look();
  await until(() => a.rooms.others.sessions().some(s => s.key === address));
  const view = await a.peers.call(key, 'work', { title: 'invited', with: [address] });
  const seat = /room\/\w+/.exec(view)[0] + '/codex';
  await send({ to: seat, message: 'first' });
  await a.peers.call(key, 'wait');
  await b.settle();
  assert.equal(await b.rooms.forgetSession(target), 1);
  cutB();
  await b.rooms.dispose();
  const next = await stage(t, ['codex'], () => 'PASS', b.dataRoot, 'B2');
  // A key with the old value exists again. Only a fresh seat binding is valid.
  assert.equal(await next.open('codex'), target);
  assert.notEqual(await next.rooms.reach(seat, 'claude/1@' + a.rooms.self), target);
});

test('a nested remote question carries its root and parent across hosts', async t => {
  const { a, b, key, send } = await pair(t, async ({ call }) => {
    await call('send', { to: 'claude@' + a.rooms.self, message: 'nested' });
    return call('wait');
  });
  const asked = [];
  for (const host of [a, b]) {
    const send = host.node.send.bind(host.node);
    host.node.send = (node, body) => { if (body.ask) asked.push(body); return send(node, body); };
  }
  await send({ message: 'parent' });
  assert.match(await a.peers.call(key, 'wait'), /PASS/);
  const talks = [a, b].flatMap(host => [...host.node.feed('talk').entries.values()].map(([, row]) => row));
  assert.equal(asked.length, 2);
  for (const request of asked) {
    const records = talks.filter(row => row.ask?.startsWith(request.ask + '@'));
    assert.deepEqual(records.map(row => row.kind).sort(), ['answer', 'ask']);
  }
  assert.equal(asked[1].root, asked[0].ask);
  assert.equal(asked[1].parent, asked[0].ask);
  assert.notEqual(asked[1].ask, asked[0].ask);
});
