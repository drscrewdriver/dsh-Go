// The host's and the App's reading of a room must agree on any records, also when two
// members changed the same task without having heard of each other. `UPDATE_ROOM_CONFORMANCE=1`
// writes the recordings the Dart side is checked against (packages/dsh_client/test/room_test.dart).
import assert from 'node:assert/strict';
import { readFileSync, writeFileSync } from 'node:fs';
import { test } from 'node:test';
import { RoomLog } from '../agent-host/lib/hive/room.js';
import { RoomLog as BridgeRoomLog } from '../bridge/dsh-go-bridge/lib/hive/room.js';

const FIXTURE = new URL('../../packages/dsh_client/test/fixtures/room_conformance.json', import.meta.url);

/** Two or three members who hear of each other only now and then. */
function record(seed) {
  let x = seed * 48271 % 2147483647; const r = () => (x = (x * 48271) % 2147483647) / 2147483647, int = n => Math.floor(r() * n);
  const logs = Array.from({ length: 2 + int(2) }, (_, i) => new RoomLog('abc'[i])), all = []; let n = 0;
  const put = (log, body) => { const at = [log.clock + 1, log.node], entry = { id: `${at[0]}.${log.node}.${(++n).toString(36)}`, at, time: 1000 * n, ...body }; log.know(entry); all.push(entry); return entry; };
  put(logs[0], { by: 'you', open: { title: `room ${seed}`, cwd: '/work' } });
  for (const log of logs) put(log, { by: 'you', seat: { id: r() < .2 ? 'same' : log.node, agent: `agent-${log.node}`, node: log.node, label: log.node.toUpperCase() } });
  for (let step = 0; step < 30; step++) {
    const log = logs[int(logs.length)], me = log.node, tasks = [...log.board().values()], what = r();
    if (what < .15) for (const entry of all) if (r() < .6) log.know(entry); else;
    else if (what < .35 || tasks.length === 0) put(log, { by: me, add: { id: r() < .1 ? 't0' : `t${n}`, title: `do ${n}`, ...(r() < .5 ? { details: `how ${n}` } : {}), steps: ['x', 'y', 'z'].slice(0, int(4)), needs: tasks.length && r() < .4 ? [tasks[int(tasks.length)].id] : [] } });
    else if (what < .45) put(log, { by: me, say: `words ${n}`, to: r() < .5 ? [] : ['a'], ...(r() < .3 ? { kind: 'ask', ask: `a${n}` } : {}) });
    else if (what < .48) put(log, { by: 'you', paused: r() < .5 });
    else { const task = tasks[int(tasks.length)]; put(log, { by: me, task: task.id, on: task.rev, change: [{ state: 'doing', who: me }, r() < .5 ? { step: 1 + int(3) } : { steps: ['p', 'q'], step: int(3) }, { state: 'done', result: `${me} did it`, step: 3 }, { state: 'open', who: null, why: 'too hard' }, { state: 'need', question: 'which?', options: ['p', 'q'] }, { state: 'doing', answer: 'p' }][int(6)] }); }
  }
  const order = all.map(entry => [r(), entry]).sort((a, b) => a[0] - b[0]).map(([, entry]) => entry), last = new RoomLog('z');
  for (const entry of order) last.know(entry);
  const board = [...last.board().values()].map(({ id, title, details, steps, needs, by, state, who, step, result, question, options, answer, why, since, rev, time, others }) => ({ id, title, details: details ?? null, steps, needs, by, state, who, step, result: result ?? null, question: question ?? null, options: options ?? [], answer: answer ?? null, why: why ?? null, since: since ?? null, rev, time, others }));
  return { records: order, title: last.about.title, paused: last.paused, seats: [...last.seats().values()], order: last.all().map(({ id }) => id), board };
}

test('the recordings the App is checked against are what this side says', () => {
  const recordings = Array.from({ length: 24 }, (_, i) => record(i + 1));
  if (process.env.UPDATE_ROOM_CONFORMANCE) writeFileSync(FIXTURE, `${JSON.stringify(recordings)}\n`);
  assert(recordings.some(({ board }) => board.some(task => task.others.length > 0)), 'some work was done twice');
  assert.deepEqual(JSON.parse(readFileSync(FIXTURE, 'utf8')), recordings);
});

test('seat and seatRebind fold model, effort, cwd, mode, and name deterministically across arrival orders', () => {
  const records = [
    { id: '1.a.1', at: [1, 'a'], time: 1000, by: 'you', open: { title: 'cfg', cwd: '/repo' } },
    {
      id: '2.a.2', at: [2, 'a'], time: 2000, by: 'you',
      seat: { id: 'claude', agent: 'claude', node: 'a', label: 'Claude', name: 'Lead', cwd: '/repo/a', mode: 'acceptEdits', model: 'claude-opus', effort: 'high' },
    },
    {
      id: '3.a.3', at: [3, 'a'], time: 3000, by: 'you',
      seat: { id: 'claude-2', agent: 'claude', node: 'a', label: 'Claude', cwd: '', mode: null, model: '', effort: null },
    },
    // Update model only: effort, cwd, mode, name stay untouched when omitted.
    { id: '4.a.4', at: [4, 'a'], time: 4000, by: 'you', seatRebind: { seat: 'claude', model: 'claude-sonnet' } },
    // Clear effort via null and cwd via empty string; set model+effort on claude-2.
    { id: '5.a.5', at: [5, 'a'], time: 5000, by: 'you', seatRebind: { seat: 'claude', effort: null, cwd: '', mode: '' } },
    { id: '6.a.6', at: [6, 'a'], time: 6000, by: 'you', seatRebind: { seat: 'claude-2', model: 'claude-haiku', effort: 'low', name: 'Fast' } },
    // Clear model via empty string on claude, clear name via empty string on claude-2.
    { id: '7.a.7', at: [7, 'a'], time: 7000, by: 'you', seatRebind: { seat: 'claude', model: '' } },
    { id: '8.a.8', at: [8, 'a'], time: 8000, by: 'you', seatRebind: { seat: 'claude-2', name: '' } },
  ];

  const orders = [records, [...records].reverse(), [records[7], records[3], records[1], records[5], records[0], records[6], records[2], records[4]]];
  for (const LogClass of [RoomLog, BridgeRoomLog]) {
    for (const order of orders) {
      const log = new LogClass('reader');
      for (const rec of order) log.know(rec);
      const seats = log.seats();
      const s1 = seats.get('claude');
      assert.equal(s1.name, 'Lead');
      assert.equal(Object.hasOwn(s1, 'model'), false);
      assert.equal(Object.hasOwn(s1, 'effort'), false);
      assert.equal(Object.hasOwn(s1, 'cwd'), false);
      assert.equal(Object.hasOwn(s1, 'mode'), false);

      const s2 = seats.get('claude-2');
      assert.equal(s2.name, '');
      assert.equal(s2.model, 'claude-haiku');
      assert.equal(s2.effort, 'low');
      assert.equal(Object.hasOwn(s2, 'cwd'), false);
      assert.equal(Object.hasOwn(s2, 'mode'), false);
    }
  }
});
