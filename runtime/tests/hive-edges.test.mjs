// What the recorded runs (hive-conformance) and the random ones (hive-network) let through
// when the kernel was broken on purpose, one line at a time: the order and the measure of
// what goes on a link, who may read through another node, and which record a room takes
// when two say the same thing.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { Feed, sizeOf } from '../agent-host/lib/hive/feed.js';
import { Node } from '../agent-host/lib/hive/node.js';
import { RoomLog } from '../agent-host/lib/hive/room.js';

const copy = value => JSON.parse(JSON.stringify(value));
const tick = () => new Promise(resolve => setImmediate(resolve));
const settle = async () => { for (let i = 0; i < 12; i++) await tick(); };
/** One node and what it puts on its link to B. */
const probe = options => {
  const node = new Node('A', options), frames = [], link = node.link('B', frame => frames.push(copy(frame)));
  return { node, link, data: () => frames.filter(([kind]) => kind === 'data') };
};
const bytes = frames => frames.reduce((sum, frame) => sum + (frame[2] ?? []).reduce((each, entry) => each + sizeOf(entry), 0), 0);
function wire(x, y) {
  const w = { up: true };
  w.x = x.link(y.id, frame => w.up && queueMicrotask(() => w.up && w.y.receive(copy(frame))));
  w.y = y.link(x.id, frame => w.up && queueMicrotask(() => w.up && w.x.receive(copy(frame))));
  w.cut = () => { w.up = false; w.x.down(); w.y.down(); };
  return w;
}

test('a position is what was first stored there; a measure of bytes stops at the entry that fills it', () => {
  const feed = new Feed();
  feed.accept([[1, 'a'], [2, 'b']]); feed.accept([[2, 'another']]);
  assert.equal(feed.entries.get(2)[1], 'b');
  const first = [1, 'x'.repeat(20)], other = new Feed();
  other.accept([first, [2, 'y'], [3, 'z']]);
  assert.deepEqual(other.after(0, sizeOf(first)).map(([pos]) => pos), [1]);
});

test('what is for somebody goes first, then what is live, then files', async () => {
  const { node, link, data } = probe();
  node.feed('s').append(1); node.feed('b/f').append(1); node.send('B', 'm');
  link.receive(['open', 1, 'A/b/f', {}]); link.receive(['open', 2, 'A/s', {}]); link.receive(['open', 3, 'A/to/B', {}]);
  await tick();
  assert.deepEqual(data().map(([, channel]) => channel), [3, 2, 1]);
});

test('who may not read a feed does not get it through another node either', async () => {
  const a = new Node('A'), b = new Node('B', { may: peer => peer !== 'C' }), c = new Node('C');
  a.feed('s').append('not for C');
  wire(a, b); wire(b, c); await settle();
  const got = []; let gone = false;
  c.subscribe('A/s', {}, entries => got.push(...entries), { onGone: () => { gone = true; } });
  await settle();
  assert.deepEqual(got, []);
  assert(gone, 'to C there is no such feed');
});

test('a link carries a measure at a time: no more under way, freed when it lands, less when it is slow', async () => {
  const big = 'x'.repeat(1000);
  const files = probe();
  for (let i = 0; i < 200; i++) files.node.feed('b/f').append(big);
  files.link.receive(['open', 1, 'A/b/f', {}]); await tick();
  assert(bytes(files.data()) < 40_000);

  const messages = probe();
  for (let i = 0; i < 300; i++) messages.node.send('B', big);
  messages.link.receive(['open', 1, 'A/to/B', {}]); await tick();
  assert(bytes(messages.data()) < 70_000);

  const landing = probe(), live = landing.node.feed('s');
  landing.link.receive(['open', 1, 'A/s', {}]); await tick();
  for (let i = 0; i < 40; i++) {
    const sent = landing.data().length;
    live.append('y'.repeat(1000)); await tick();
    assert.equal(landing.data().length, sent + 1);
    landing.link.receive(['ack', 1, live.epoch, live.head]);
  }
  assert.equal(landing.link.flight, 0);

  let clock = 0;
  const slow = probe({ now: () => clock }), feed = slow.node.feed('s');
  slow.link.receive(['open', 1, 'A/s', {}]); await tick();
  for (let i = 0; i < 14; i++) {
    feed.append('z'.repeat(1000)); await tick();
    if (i) clock += 1000;
    slow.link.receive(['ack', 1, feed.epoch, feed.head]);
  }
  const before = bytes(slow.data());
  for (let i = 0; i < 20; i++) feed.append('z'.repeat(1000));
  await tick();
  assert(bytes(slow.data()) - before < 5_000);
});

test('a room is what it was first opened as, a seat whose it first was, in whatever order they arrive', () => {
  const record = (at, id, more) => ({ id, at, time: 0, by: 'x', ...more }), log = new RoomLog('a');
  log.know(record([2, 'b'], '2.b', { open: { title: 'second' } }));
  log.know(record([1, 'a'], '1.a', { open: { title: 'first' } }));
  log.know(record([4, 'b'], '4.b', { seat: { id: 's', agent: 'two' } }));
  log.know(record([3, 'a'], '3.a', { seat: { id: 's', agent: 'one' } }));
  assert.equal(log.about.title, 'first');
  assert.equal(log.seats().get('s').agent, 'one');
});

test('a writer back from an older copy of its disk starts its feed anew', async () => {
  const journal = [], a = new Node('A', { journal }), b = new Node('B', { onMessage: () => {} });
  a.send('B', 'one');
  const old = structuredClone(journal);
  a.send('B', 'two');
  const epoch = a.feed('to/B').epoch, w = wire(a, b);
  b.listen('A'); await settle(); w.cut();

  const back = new Node('A', { journal: old });
  back.send('B', 'three');
  assert.equal(back.feed('to/B').epoch, epoch);
  wire(back, b); await settle();
  assert.notEqual(back.feed('to/B').epoch, epoch);
});

test('clock rollback and same-seq boot tie lift a node card seq above the stale card seen on the network', async () => {
  // Case 1: clock rolled back strictly below the seq B already remembers.
  let aClock = 5000, bClock = 5000;
  const a = new Node('A', { clock: () => ++aClock });
  const b = new Node('B', { clock: () => ++bClock });
  const w1 = wire(a, b);
  await settle();
  const initialSeq = b.cards.get('A').seq;
  assert(initialSeq >= 5000 && initialSeq < 6000, `expected deterministic clock seq, got ${initialSeq}`);
  w1.cut();

  let rolledClock = 1000;
  const aBack = new Node('A', { clock: () => ++rolledClock });
  const w2 = wire(aBack, b);
  await settle();
  assert(b.cards.get('A').seq > initialSeq, `expected card seq > ${initialSeq}, got ${b.cards.get('A').seq}`);
  assert.equal(b.cards.get('A').boot, aBack.boot);
  assert.equal(b.reaches('A'), true);
  w2.cut();

  // Case 2: same-tick tie (seq === selfSeq, different boot) also lifts seq above the stale card.
  const tiedSeq = b.cards.get('A').seq;
  const aTie = new Node('A', { clock: () => tiedSeq });
  wire(aTie, b);
  await settle();
  assert(b.cards.get('A').seq > tiedSeq, `expected tied-seq restart to lift seq > ${tiedSeq}, got ${b.cards.get('A').seq}`);
  assert.equal(b.cards.get('A').boot, aTie.boot);
  assert.equal(b.reaches('A'), true);
});

test('unknown frame types on an active channel do not trim the to/ feed', async () => {
  const { node, link } = probe();
  node.send('B', 'first');
  node.send('B', 'second');
  const feed = node.feed('to/B');
  link.receive(['open', 1, 'A/to/B', {}]);
  await tick();
  assert.equal(feed.entries.size, 2);

  // Inject an unknown frame carrying the active channel/epoch/head: must be ignored, never treated as ack.
  link.receive(['future-frame', 1, feed.epoch, feed.head]);
  await tick();
  assert.equal(feed.entries.size, 2, 'unknown frame must not trim unacked entries');

  // Genuine ack still trims normally.
  link.receive(['ack', 1, feed.epoch, feed.head]);
  await tick();
  assert.equal(feed.entries.size, 0);
});

test('RoomLog handles corrupt on-cycles without overflowing and ignores unknown change.state', () => {
  const log = new RoomLog('a');
  log.know({ id: '1.a', at: [1, 'a'], time: 1, by: 'you', open: { title: 'edges' } });
  log.know({ id: '2.a', at: [2, 'a'], time: 2, by: 'you', add: { id: 't1', title: 'task 1', steps: ['s1', 's2'], needs: [] } });
  // Mutually cyclic `on` links must not stack-overflow follow().
  log.know({ id: '3.a', at: [3, 'a'], time: 3, by: 'c', task: 't1', on: '4.a', change: { step: 1 } });
  log.know({ id: '4.a', at: [4, 'a'], time: 4, by: 'c', task: 't1', on: '3.a', change: { step: 2 } });
  const cyclic = log.board().get('t1');
  assert.equal(cyclic.state, 'open');

  // Unknown future state is ignored while valid fields in the same change still apply.
  const log2 = new RoomLog('a');
  log2.know({ id: '1.a', at: [1, 'a'], time: 1, by: 'you', add: { id: 't2', title: 'task 2', steps: ['s1', 's2'], needs: [] } });
  log2.know({ id: '2.a', at: [2, 'a'], time: 2, by: 'c', task: 't2', on: '1.a', change: { state: 'doing', who: 'c' } });
  log2.know({ id: '3.a', at: [3, 'a'], time: 3, by: 'c', task: 't2', on: '2.a', change: { state: 'reviewing', step: 2 } });
  const task = log2.board().get('t2');
  assert.equal(task.state, 'doing', 'unknown state preserves previous valid state');
  assert.equal(task.step, 2, 'valid fields in the same change still apply');
});

test('rewinding a relay copy resets sub.done so >16 KB rank-1 replay does not deadlock the upstream link', async () => {
  // 4-node chain L <-> P <-> C <-> D: build a >16 KB rank-1 feed one entry at a time
  // so L -> P link.budget stays at the 16 KB default.
  const l = new Node('L'), p = new Node('P'), c = new Node('C'), d = new Node('D');
  wire(l, p);
  let pc = wire(p, c);
  wire(c, d);
  await settle();

  const feed = l.feed('t/room');
  const cGot = [], dGot = [];
  const cSub = c.subscribe('L/t/room', {}, entries => cGot.push(...entries));
  const dSub = d.subscribe('L/t/room', {}, entries => dGot.push(...entries));
  await settle();

  const count = 61;
  const pad = 'x'.repeat(350);
  for (let i = 1; i <= count; i++) {
    feed.append({ i, pad });
    await tick();
  }
  await settle();
  const totalBytes = [...feed.entries.values()].reduce((sum, entry) => sum + sizeOf(entry), 0);
  assert(totalBytes > 16 * 1024, `expected feed > 16 KB, got ${totalBytes}`);
  assert.equal(l.links.get('P').budget, 16 * 1024, 'single-entry streaming keeps budget at 16 KB');
  assert.equal(cGot.length, count);
  assert.equal(dGot.length, count);

  // Disconnect P <-> C and close D while C keeps its subscription at after = head.
  pc.cut();
  dSub.close();
  await settle();
  assert.equal(p.copies.has('L/t/room'), false, 'P drops copy after losing its only downstream reader');
  assert.equal(cSub.after, count);

  // Reconnect P <-> C: C re-opens at head, leaving P's copy with floor = head and sub.done = head.
  pc = wire(p, c);
  await settle();
  assert.equal(p.copies.get('L/t/room').feed.floor, count);
  assert.equal(p.copies.get('L/t/room').sub.done, count);

  // Fresh D opens from {} (after = 0), forcing P.#copy to rewind past feed.floor.
  const dReplay = [];
  d.subscribe('L/t/room', {}, entries => dReplay.push(...entries));
  await settle();
  assert.equal(dReplay.length, count, 'D receives full >16 KB replay without L -> P deadlocking');
  assert.equal(l.links.get('P').flight, 0, 'L -> P link.flight returns to 0 after replay ACKs');

  // New entries after reconnect reach P, C, and D, and sibling rank-1 feeds stay unblocked.
  const hive = l.feed('hive'), pHive = [];
  p.subscribe('L/hive', {}, entries => pHive.push(...entries));
  feed.append({ i: count + 1, pad: 'after-reconnect' });
  hive.append({ room: 't/room' });
  await settle();

  assert.equal(p.copies.get('L/t/room').feed.head, count + 1);
  assert.equal(cGot.length, count + 1);
  assert.equal(cGot.at(-1)[0], count + 1);
  assert.equal(dReplay.length, count + 1);
  assert.equal(dReplay.at(-1)[0], count + 1);
  assert.equal(pHive.length, 1);
  assert.equal(l.links.get('P').flight, 0);
  assert.equal(p.links.get('C').flight, 0);
  assert.equal(c.links.get('D').flight, 0);
});

test('rewinding a relay copy to a non-zero position 0 < need < floor streams >16 KB without reset or deadlock', async () => {
  const l = new Node('L'), p = new Node('P'), c = new Node('C'), d = new Node('D');
  wire(l, p);
  let pc = wire(p, c);
  let pd = wire(p, d);
  await settle();

  const count = 61, cutAt = 10;
  const pad = 'm'.repeat(380);
  l.feed('t/mid');
  const cGot = [], dGot = [];
  let dResets = 0;
  c.subscribe('L/t/mid', {}, entries => cGot.push(...entries));
  const dSub = d.subscribe('L/t/mid', {}, (entries, { reset }) => {
    if (reset) dResets++;
    dGot.push(...entries);
  });
  await settle();

  for (let i = 1; i <= cutAt; i++) {
    l.append('t/mid', { i, pad });
    await tick();
  }
  await settle();
  assert.equal(dSub.after, cutAt);
  assert.equal(dResets, 1);

  // D goes offline at pos = 10 while C advances to pos = 61.
  pd.cut();
  await settle();
  for (let i = cutAt + 1; i <= count; i++) {
    l.append('t/mid', { i, pad });
    await tick();
  }
  await settle();
  assert.equal(l.links.get('P').budget, 16 * 1024);

  // Reconnect C through a fresh copy on P so P holds floor = 61, floorMark = L.boot, sub.done = 61.
  pc.cut();
  await settle();
  pc = wire(p, c);
  await settle();
  assert.equal(p.copies.get('L/t/mid').feed.floor, count);
  assert.equal(p.copies.get('L/t/mid').sub.done, count);

  // D reconnects at after = 10 (0 < 10 < 61), requiring >16 KB replay without an upstream reset.
  pd = wire(p, d);
  await settle();
  assert.equal(dResets, 1, 'D continues from pos = 10 without spurious reset');
  assert.deepEqual(dGot.map(([pos]) => pos), Array.from({ length: count }, (_, i) => i + 1));
  assert.equal(l.links.get('P').flight, 0);

  l.append('t/mid', { i: count + 1, pad: 'live' });
  await settle();
  assert.equal(cGot.at(-1)[0], count + 1);
  assert.equal(dGot.at(-1)[0], count + 1);
  assert.equal(l.links.get('P').flight, 0);
});

test('rewinding a relayed to/ feed preserves trim safety and does not stall ACKs', async () => {
  // Part 1: non-zero rewind must not raise sub.done to `need` or bypass slower routes under #ackCopy.
  const a = new Node('A'), p = new Node('P');
  wire(a, p);
  await settle();
  for (let i = 1; i <= 10; i++) a.send('D', `m${i}`);
  const epoch = a.feed('to/D').epoch, mark = a.boot;

  const c2Frames = [];
  const c1 = p.link('C1', () => {});
  const c2 = p.link('C2', frame => c2Frames.push(copy(frame)));
  await settle();

  c1.receive(['open', 1, 'A/to/D', { epoch, after: 10, mark, done: 3 }]);
  await settle();
  assert.equal(a.feed('to/D').floor, 3);
  assert.equal(p.copies.get('A/to/D').feed.floor, 10);
  assert.equal(p.copies.get('A/to/D').sub.done, 3);

  // C2 asks for after = 6 (< floor = 10) with done = 5 (< after = 6):
  // upstream stays at 3 while C1 is still at done = 3, and never trims to 6.
  c2.receive(['open', 1, 'A/to/D', { epoch, after: 6, mark, done: 5 }]);
  await settle();
  assert.equal(p.copies.get('A/to/D').sub.done, 3);
  assert.equal(a.feed('to/D').floor, 3, 'upstream must not trim past slower route C1 (done = 3)');
  const c2Positions = c2Frames.filter(([kind]) => kind === 'data').flatMap(([, , entries]) => entries.map(([pos]) => pos));
  assert.deepEqual(c2Positions, [7, 8, 9, 10]);

  c1.receive(['ack', 1, epoch, 5]);
  await settle();
  assert.equal(p.copies.get('A/to/D').sub.done, 5);
  assert.equal(a.feed('to/D').floor, 5, 'entries 6..10 must remain untrimmed until acknowledged');

  c2.receive(['ack', 1, epoch, 10]);
  await settle();
  assert.equal(a.feed('to/D').floor, 5, 'upstream stays at 5 until C1 also acknowledges 10');

  c1.receive(['ack', 1, epoch, 10]);
  await settle();
  assert.equal(a.feed('to/D').floor, 10);
  assert.equal(a.feed('to/D').entries.size, 0);

  // Part 2: rewinding a relayed to/ copy from done = 80 to after = 0 before connecting upstream
  // must reset sub.done to 0 so >64 KB delivery neither trims early nor drops ACKs.
  const a2 = new Node('A'), p2 = new Node('P');
  const count = 80, payload = 'q'.repeat(1000);
  for (let i = 1; i <= count; i++) a2.send('D', `${i}:${payload}`);
  const epoch2 = a2.feed('to/D').epoch, mark2 = a2.boot;

  const stalePeer = p2.link('S', () => {});
  stalePeer.receive(['open', 1, 'A/to/D', { epoch: epoch2, after: count, mark: mark2, done: count }]);
  assert.equal(p2.copies.get('A/to/D').sub.done, count);

  // Downstream addressee D opens from {} (after = 0), rewinding P's copy before A <-> P connects.
  const dGot = [];
  let dEpoch = epoch2;
  const dLink = p2.link('D', frame => {
    if (frame[0] !== 'data' || !frame[2]) return;
    if (frame[3]?.epoch) dEpoch = frame[3].epoch;
    if (!frame[2].length) return;
    dGot.push(...frame[2]);
    queueMicrotask(() => dLink.receive(['ack', frame[1], dEpoch, frame[2].at(-1)[0]]));
  });
  dLink.receive(['open', 1, 'A/to/D', {}]);
  assert.equal(p2.copies.get('A/to/D').sub.done, 0);

  wire(a2, p2);
  for (let i = 0; i < 40; i++) await tick();
  assert.equal(dGot.length, count, 'D receives all >64 KB messages after relayed to/ rewind');
  assert.equal(a2.feed('to/D').entries.size, 0, 'all messages are trimmed once D stores and ACKs them');
  for (const reader of a2.links.get('P').serving.values()) assert.equal(reader.flight, 0);
});

test('closing a full-flight rank-1 reader immediately pumps waiting sibling feeds on the same link', async () => {
  const { node, link, data } = probe();
  const big = node.feed('s/1'), sibling = node.feed('s/2');
  for (let i = 0; i < 30; i++) big.append('x'.repeat(1000));
  sibling.append('unblocked');

  link.receive(['open', 1, 'A/s/1', {}]);
  link.receive(['open', 2, 'A/s/2', {}]);
  await tick();
  assert(link.flight >= link.budget, 'ch 1 fills link.flight past budget');
  assert.deepEqual(data().filter(([, ch]) => ch === 2).flatMap(([, , entries]) => entries), []);

  // Closing ch 1 frees link.flight and must pump ch 2 without waiting for another event.
  link.receive(['close', 1]);
  await tick();
  const delivered = data().filter(([, ch]) => ch === 2).flatMap(([, , entries]) => entries);
  assert.deepEqual(delivered, [[1, 'unblocked']]);
  link.receive(['ack', 2, sibling.epoch, 1]);
  await tick();
  assert.equal(link.flight, 0);
});
