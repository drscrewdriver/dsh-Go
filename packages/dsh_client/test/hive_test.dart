import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/src/hive/feed.dart';
import 'package:dsh_client/src/hive/node.dart';
import 'package:test/test.dart';

/// A node fed the recorded steps; what it answers is collected in [out].
class _Replayed {
  _Replayed(this.id) {
    start([]);
  }

  final String id;
  late HiveNode node;
  var out = <Object?>[];
  var _clock = 0, _minted = 0;
  num at = 0;

  void start(List<List<Map<String, Object?>>> journal) => node = HiveNode(
    id,
    journal: journal,
    now: () => at,
    clock: () => ++_clock,
    mint: () => '$id${++_minted}',
    onMessage: (from, body) {
      out.add(['message', from, body]);
      return body;
    },
  );

  void run(List<Object?> what) {
    switch (what) {
      case ['link', final String peer]:
        node.link(peer, (frame) => out.add(['frame', peer, frame]));
      case ['down', final String peer]:
        node.links[peer]?.down();
      case ['receive', final String from, final List<Object?> frame]:
        node.links[from]?.receive(frame);
      case ['put', final String feed, final body, final notes]:
        node.feed(feed, maxEntries: 6).append(body, notes as Map<String, Object?>?);
      case ['send', final String to, final body]:
        node.send(to, body);
      case ['listen', final String from]:
        node.listen(from);
      case ['read', final String feed]:
        node.subscribe(
          feed,
          (entries, change) => out.add(['entries', feed, entries, change.reset, change.head]),
          onGone: () => out.add(['gone', feed]),
        );
      case ['restart', final List<Object?> journal]:
        start(_journal(journal));
      default:
        throw StateError('unknown step $what');
    }
  }
}

List<List<Map<String, Object?>>> _journal(Object? json) => [
  for (final rows in json! as List<Object?>)
    [for (final row in rows! as List<Object?>) (row! as Map<String, Object?>).cast<String, Object?>()],
];

void main() {
  final traces = jsonDecode(File('test/fixtures/hive_conformance.json').readAsStringSync()) as List<Object?>;

  for (final (index, trace) in traces.cast<Map<String, Object?>>().indexed) {
    test('does what the Host does, recording $index', () async {
      final replayed = _Replayed(trace['node']! as String);
      for (final (n, step) in (trace['steps']! as List<Object?>).cast<Map<String, Object?>>().indexed) {
        replayed
          ..at = step['at']! as num
          ..out = []
          ..run(step['do']! as List<Object?>);
        await Future<void>.delayed(Duration.zero);
        expect(jsonDecode(jsonEncode(replayed.out)), step['out'], reason: 'step $n: ${step['do']}');
      }
      expect(jsonDecode(jsonEncode(replayed.node.journal)), trace['journal']);
    });
  }

  test('the budget counts UTF-8 and a body feed can be read twice', () async {
    final entry = <Object?>[1, '你好🌷'];
    expect(feedEntrySize(entry), utf8.encode(jsonEncode(entry)).length);
    final node = HiveNode('A'), frames = <List<Object?>>[];
    final link = node.link('B', frames.add);
    final feed = node.feed('to/B/body/ref')..append('正文');
    link.receive(['open', 1, 'A/to/B/body/ref', {}]);
    await Future<void>.delayed(Duration.zero);
    link.receive(['ack', 1, feed.epoch, 1]);
    link.receive(['close', 1]);
    link.receive(['open', 2, 'A/to/B/body/ref', {}]);
    await Future<void>.delayed(Duration.zero);
    expect(frames.last[2], [
      [1, '正文'],
    ]);
    link.receive(['open', 3, 'A/to/B/body/missing', {}]);
    expect(frames.last, ['data', 3, null]);
  });

  test('a compacted feed still leads a late reader to the current state', () {
    final feed = Feed(epoch: 'e')
      ..append('a', {'k': 'draft'})
      ..append('b', {'k': 'draft'})
      ..append('ab', {'x': 'draft'})
      ..append('next');
    expect([for (final entry in feed.after(1)) entry.body], ['ab', 'next']);
    expect([for (final entry in feed.after(0)) entry.pos], [3, 4]);
  });

  test('who may not read a feed does not get it through this node either', () async {
    final a = HiveNode('A'), c = HiveNode('C');
    final b = HiveNode('B', may: (peer, feed) => peer != 'C' || !feed.endsWith('/s'));
    a.feed('s').append('not for C');
    a.feed('hive').append('for all');
    _wire(a, b);
    _wire(b, c);
    await _settle();
    final got = <Object?>[];
    var gone = false;
    c
      ..subscribe(
        'A/s',
        (entries, _) => got.addAll([for (final entry in entries) entry.body]),
        onGone: () => gone = true,
      )
      ..subscribe('A/hive', (entries, _) => got.addAll([for (final entry in entries) entry.body]));
    await _settle();
    expect(got, ['for all']);
    expect(gone, isTrue, reason: 'to C there is no such feed');
  });

  test('clock rollback on restart raises self-card seq above earlier life and ignores duplicate stale card', () async {
    final b = HiveNode('B'), c = HiveNode('C');
    // Both B and C hold an earlier life of A with seq far ahead of A's rolled-back clock.
    final seedB = b.link('seed', (_) {});
    seedB.receive([
      'node',
      'A',
      1000,
      ['B'],
      'old-boot',
    ]);
    seedB.down();
    final seedC = c.link('seed', (_) {});
    seedC.receive([
      'node',
      'A',
      1000,
      ['B'],
      'old-boot',
    ]);
    seedC.down();

    var rivalFired = false;
    final a = HiveNode('A', clock: () => 500, mint: () => 'new-boot', onRival: () => rivalFired = true);
    a.feed('hive').append('alive');

    _wire(a, b);
    await _settle();

    expect(a.retired, isFalse);
    expect(rivalFired, isFalse);
    expect(a.cards['A']!.seq, greaterThan(1000));
    expect(b.cards['A']!.seq, a.cards['A']!.seq);
    expect(b.cards['A']!.boot, 'new-boot');

    final received = <Object?>[];
    b.subscribe('A/hive', (entries, _) => received.addAll([for (final e in entries) e.body]));
    await _settle();
    expect(received, ['alive']);

    // A duplicate delivery of the same dead earlier-life card from another peer must not retire A.
    _wire(a, c);
    await _settle();
    expect(a.retired, isFalse);
    expect(rivalFired, isFalse);
    expect(c.cards['A']!.boot, 'new-boot');
    expect(c.cards['A']!.seq, greaterThan(1000));

    // A genuinely live rival answering back with a higher seq still retires A.
    a.links['B']!.receive([
      'node',
      'A',
      a.cards['A']!.seq + 1,
      ['B'],
      'old-boot',
    ]);
    expect(a.retired, isTrue);
    expect(rivalFired, isTrue);
  });

  test('same-seq earlier-life card with a different boot still triggers seq bump', () async {
    final b = HiveNode('B');
    // Seed B with an earlier life of A whose seq exactly equals A's post-link self seq (501).
    final seed = b.link('seed', (_) {});
    seed.receive([
      'node',
      'A',
      501,
      ['B'],
      'old-boot',
    ]);
    seed.down();

    final a = HiveNode('A', clock: () => 500, mint: () => 'new-boot');
    a.feed('hive').append('same-ms-alive');

    _wire(a, b);
    await _settle();

    expect(a.retired, isFalse);
    expect(a.cards['A']!.seq, greaterThan(501));
    expect(b.cards['A']!.seq, a.cards['A']!.seq);
    expect(b.cards['A']!.boot, 'new-boot');

    final received = <Object?>[];
    b.subscribe('A/hive', (entries, _) => received.addAll([for (final e in entries) e.body]));
    await _settle();
    expect(received, ['same-ms-alive']);
  });

  test('closing a full subscription releases the link for a waiting one', () async {
    final a = HiveNode('A'), out = <List<Object?>>[];
    a.feed('big').append('x' * 20000);
    a.feed('small').append('next');
    final link = a.link('B', out.add);
    link.receive(['open', 1, 'A/big']);
    link.receive(['open', 2, 'A/small']);
    await _settle();
    bool delivered() => out.any((f) => f[0] == 'data' && f[1] == 2 && (f[2]! as List).isNotEmpty);
    expect(delivered(), isFalse);
    link.receive(['close', 1]);
    await _settle();
    expect(delivered(), isTrue);
  });

  test('a relay only acknowledges upstream and trims addressed entries after the slowest reader finishes', () async {
    final a = HiveNode('A'), relay = HiveNode('R');
    a.send('B', 'first');
    a.send('B', 'second');
    _wire(a, relay);
    final link = relay.link('B', (_) {});
    await _settle();
    link.receive(['open', 1, 'A/to/B']);
    link.receive(['open', 2, 'A/to/B']);
    await _settle();
    final epoch = a.feed('to/B').epoch;

    // Fast reader finishes both entries; slow reader has not acknowledged anything yet.
    link.receive(['ack', 1, epoch, 2]);
    await _settle();
    expect(a.feed('to/B').floor, 0);

    // Slow reader advances to 1: upstream and relay may forget 1, but must retain 2.
    link.receive(['ack', 2, epoch, 1]);
    await _settle();
    expect(a.feed('to/B').floor, 1);

    // Slow reader leaves: remaining reader already finished 2, so upstream and relay trim to 2.
    link.receive(['close', 2]);
    await _settle();
    expect(a.feed('to/B').floor, 2);

    final late = <List<Object?>>[];
    final other = relay.link('C', late.add);
    other.receive(['open', 3, 'A/to/B']);
    await _settle();
    expect(late.where((f) => f.first == 'data').first[2], isEmpty);
  });

  test('stale acks and closes during an epoch reset cannot trim or acknowledge new entries', () async {
    final relay = HiveNode('R');
    final toA = <List<Object?>>[];
    final toB = <List<Object?>>[];
    final upstream = relay.link('A', toA.add);
    final down = relay.link('B', toB.add);
    down.receive(['open', 1, 'A/to/B']);
    final openFrame = toA.firstWhere((f) => f[0] == 'open' && f[2] == 'A/to/B');
    final subCh = openFrame[1]! as int;

    upstream.receive([
      'data',
      subCh,
      [
        [1, 'old-1'],
        [2, 'old-2'],
        [3, 'old-3'],
      ],
      {'head': 3, 'epoch': 'e1', 'floor': 0},
    ]);
    await _settle();
    down.receive(['ack', 1, 'e1', 3]);
    expect(toA.where((f) => f[0] == 'ack').last, ['ack', subCh, 'e1', 3]);

    // A second reader joins at the old watermark; then upstream resets to a new epoch.
    down.receive([
      'open',
      2,
      'A/to/B',
      {'epoch': 'e1', 'after': 3, 'done': 3},
    ]);
    upstream.receive([
      'data',
      subCh,
      [
        [1, 'new-1'],
      ],
      {'head': 1, 'epoch': 'e2', 'floor': 0},
    ]);

    // Before the pump runs, both a stale ack from the old epoch and closing reader 2 must be harmless.
    down.receive(['ack', 1, 'e1', 3]);
    down.receive(['close', 2]);
    await _settle();
    expect(toA.where((f) => f[0] == 'ack' && f[2] == 'e2'), isEmpty);

    // The new entry is still held for reader 1 (and a fresh reader).
    final check = <List<Object?>>[];
    final observer = relay.link('C', check.add);
    observer.receive(['open', 9, 'A/to/B']);
    await _settle();
    expect(check.where((f) => f[0] == 'data').first[2], [
      [1, 'new-1'],
    ]);
    observer.receive(['close', 9]);

    // Only an ack for the new epoch advances upstream.
    down.receive(['ack', 1, 'e1', 1]);
    expect(toA.where((f) => f[0] == 'ack' && f[2] == 'e2'), isEmpty);
    down.receive(['ack', 1, 'e2', 1]);
    expect(toA.where((f) => f[0] == 'ack' && f[2] == 'e2').single, ['ack', subCh, 'e2', 1]);
  });

  test('epoch reset with non-zero floor aligns reader done to floor and still waits for slowest reader', () async {
    final relay = HiveNode('R');
    final toA = <List<Object?>>[];
    final upstream = relay.link('A', toA.add);
    final down1 = relay.link('B1', (_) {});
    final down2 = relay.link('B2', (_) {});
    down1.receive(['open', 1, 'A/to/B']);
    down2.receive(['open', 1, 'A/to/B']);
    final subCh = toA.firstWhere((f) => f[0] == 'open' && f[2] == 'A/to/B')[1]! as int;

    upstream.receive([
      'data',
      subCh,
      [
        [6, 'sixth'],
      ],
      {'head': 6, 'epoch': 'e2', 'floor': 5},
    ]);
    await _settle();

    // Fast reader acks 6; slow reader has only been reset to floor 5, so 6 must NOT be acked upstream yet.
    down1.receive(['ack', 1, 'e2', 6]);
    expect(toA.where((f) => f[0] == 'ack' && f[2] == 'e2' && (f[3]! as int) >= 6), isEmpty);

    // Slow reader acks 6: upstream now receives ack 6.
    down2.receive(['ack', 1, 'e2', 6]);
    expect(toA.where((f) => f[0] == 'ack' && f[2] == 'e2').last, ['ack', subCh, 'e2', 6]);
  });

  test('unknown frame on an active channel does not trim an addressed feed', () async {
    final a = HiveNode('A');
    a.send('B', 'keep-me');
    final link = a.link('B', (_) {});
    link.receive(['open', 1, 'A/to/B', <String, Object?>{}]);
    await _settle();

    final epoch = a.feed('to/B').epoch;
    link.receive(['future-frame', 1, epoch, 1]);
    await _settle();
    expect(a.feed('to/B').floor, 0);

    link.receive(['ack', 1, epoch, 1]);
    await _settle();
    expect(a.feed('to/B').floor, 1);
  });

  test('4-node >16 KB reconnect rewind does not deadlock rank-1 feeds on upstream link', () async {
    final l = HiveNode('L'), p = HiveNode('P'), c = HiveNode('C'), d = HiveNode('D');
    final pToLFrames = <List<Object?>>[];
    _wire(l, p, onBToA: pToLFrames.add);
    var cutPC = _wire(p, c);
    _wire(c, d);
    await _settle();

    final cRoom = <int>[], dRoom = <int>[], dHive = <Object?>[], pHive = <Object?>[];
    l.feed('t/r1');
    l.append('hive', 'before');
    final cSub = c.subscribe('L/t/r1', (entries, _) => cRoom.addAll([for (final e in entries) e.pos]));
    var dSub = d.subscribe('L/t/r1', (entries, _) => dRoom.addAll([for (final e in entries) e.pos]));
    p.subscribe('L/hive', (entries, _) => pHive.addAll([for (final e in entries) e.body]));
    d.subscribe('L/hive', (entries, _) => dHive.addAll([for (final e in entries) e.body]));
    await _settle();

    // Build >16 KB one entry at a time so L->P stays at its initial 16 KB flight budget.
    final payload = 'x' * 360;
    const initialCount = 65;
    for (var i = 1; i <= initialCount; i++) {
      l.append('t/r1', {'n': i, 'pad': payload});
      await _settle();
    }
    expect(cRoom.length, initialCount);
    expect(dRoom.length, initialCount);
    expect(cSub.position.after, initialCount);

    // P<->C drops and D drops its subscription while C retains its position at head.
    cutPC();
    dSub.close();
    dRoom.clear();
    await _settle();

    // P<->C reconnects: C re-opens L/t/r1 at head (65), creating a held copy on P with floor=65.
    cutPC = _wire(p, c);
    await _settle();

    // D now opens L/t/r1 from scratch ({}), forcing P._copy to rewind from 65 -> 0.
    pToLFrames.clear();
    dSub = d.subscribe('L/t/r1', (entries, _) => dRoom.addAll([for (final e in entries) e.pos]));
    await _settle(rounds: 40);

    expect(dRoom, [for (var i = 1; i <= initialCount; i++) i]);
    expect(
      pToLFrames.where((f) => f[0] == 'ack' && (f[3]! as int) >= initialCount),
      isNotEmpty,
      reason: 'P must ACK re-streamed entries after rewinding its held copy',
    );

    // New entries on both L/t/r1 and another rank-1 feed (L/hive) must still flow through L->P.
    l.append('t/r1', {'n': initialCount + 1, 'pad': 'after-rewind'});
    l.append('hive', 'after');
    await _settle();

    expect(cRoom.last, initialCount + 1);
    expect(dRoom.last, initialCount + 1);
    expect(pHive, ['before', 'after']);
    expect(dHive, ['before', 'after']);
  });

  test('rewinding a held copy to non-zero need > 0 streams >16 KB and stays live', () async {
    final l = HiveNode('L'), p = HiveNode('P'), c1 = HiveNode('C1'), c2 = HiveNode('C2');
    _wire(l, p);
    _wire(p, c1);
    _wire(p, c2);
    await _settle();

    final payload = 'y' * 360;
    const count = 60;
    for (var i = 1; i <= count; i++) {
      l.append('t/r2', {'n': i, 'pad': payload});
    }
    final epoch = l.feed('t/r2').epoch;
    final mark = l.feed('t/r2').markAt(count);
    final markAt5 = l.feed('t/r2').markAt(5);

    final got1 = <int>[], got2 = <int>[];
    c1.subscribe(
      'L/t/r2',
      (entries, _) => got1.addAll([for (final e in entries) e.pos]),
      from: FeedPosition(epoch: epoch, after: count, mark: mark),
    );
    await _settle();

    // Second reader asks for 0 < need < feed.floor (5 < 60) with matching epoch+mark.
    c2.subscribe(
      'L/t/r2',
      (entries, _) => got2.addAll([for (final e in entries) e.pos]),
      from: FeedPosition(epoch: epoch, after: 5, mark: markAt5),
    );
    await _settle(rounds: 40);

    expect(got2, [for (var i = 6; i <= count; i++) i]);

    l.append('t/r2', {'n': count + 1, 'pad': 'live'});
    await _settle();
    expect(got1, [count + 1]);
    expect(got2.last, count + 1);
  });

  test('rewinding a relay to/ copy neither prematurely trims upstream nor drops ACKs', () async {
    final l = HiveNode('L'), r = HiveNode('R');
    for (var i = 1; i <= 5; i++) {
      l.send('D', 'm$i');
    }
    final epoch = l.feed('to/D').epoch;
    final mark = l.feed('to/D').markAt(5)!;

    _wire(l, r);
    await _settle();

    // Downstream peer 1 opens at after=5, done=2 -> L trims to 2, R holds floor=5, sub._done=2.
    final p1Frames = <List<Object?>>[];
    final p1 = r.link('P1', p1Frames.add);
    p1.receive([
      'open',
      1,
      'L/to/D',
      {'epoch': epoch, 'after': 5, 'mark': mark, 'done': 2},
    ]);
    await _settle();
    expect(l.feed('to/D').floor, 2);

    // Downstream peer 2 opens at after=4, done=1 -> R rewinds copy to need=4; done must NOT jump to 4.
    final p2Frames = <List<Object?>>[];
    final p2 = r.link('P2', p2Frames.add);
    p2.receive([
      'open',
      1,
      'L/to/D',
      {'epoch': epoch, 'after': 4, 'mark': mark, 'done': 1},
    ]);
    await _settle();
    expect(l.feed('to/D').floor, 2, reason: 'rewinding a relay to/ copy must not trim unacknowledged entries');
    expect(
      p2Frames.where((f) => f[0] == 'data').expand((f) => f[2]! as List<Object?>).map((e) => (e! as List)[0]),
      [5],
    );

    // Peer 2 ACKing 5 waits for peer 1 (still at done=2); once both ACK 5, upstream trims to 5.
    p2.receive(['ack', 1, epoch, 5]);
    await _settle();
    expect(l.feed('to/D').floor, 2);

    p1.receive(['ack', 1, epoch, 5]);
    await _settle();
    expect(l.feed('to/D').floor, 5);

    // Also verify rewinding a relay to/ copy below old sub._done (before upstream had trimmed) allows ACKs to flow.
    final r2 = HiveNode('R2');
    final upFrames = <List<Object?>>[];
    final up = r2.link('L', upFrames.add);
    up.receive(['node', 'L', 10, ['R2'], 'boot-L']);
    final d1 = r2.link('D1', (_) {});
    final d2 = r2.link('D2', (_) {});
    d1.receive([
      'open',
      1,
      'L/to/D',
      {'epoch': epoch, 'after': 5, 'mark': mark, 'done': 5},
    ]);
    await _settle();
    upFrames.clear();
    d2.receive(['open', 1, 'L/to/D', <String, Object?>{}]);
    await _settle();
    final reopen = upFrames.lastWhere((f) => f[0] == 'open');
    final reopenCh = reopen[1]! as int;
    expect((reopen[3]! as Map)['done'], 0);
    // Upstream streams entries 1..3 without epoch reset (agrees == true) -> R2 delivers them to D2.
    up.receive([
      'data',
      reopenCh,
      [
        [1, 'm1', {'b': mark}],
        [2, 'm2', {'b': mark}],
        [3, 'm3', {'b': mark}],
      ],
      {'head': 5},
    ]);
    await _settle();
    // Downstream ACKs 3 -> must NOT be dropped against stale done=5.
    upFrames.clear();
    d2.receive(['ack', 1, epoch, 3]);
    await _settle();
    expect(upFrames.where((f) => f[0] == 'ack' && f[3] == 3), isNotEmpty);
  });

  test('closing a full-flight rank-1 reader pumps a throttled sibling rank-1 reader', () async {
    final a = HiveNode('A');
    final pad = 'z' * 1000;
    for (var i = 1; i <= 25; i++) {
      a.feed('s/1').append({'i': i, 'pad': pad});
    }
    a.feed('s/2').append('waiting-behind-s1');

    final frames = <List<Object?>>[];
    final link = a.link('B', frames.add);
    link.receive(['open', 1, 'A/s/1', <String, Object?>{}]);
    link.receive(['open', 2, 'A/s/2', <String, Object?>{}]);
    await _settle();

    // s/1 filled the 16 KB flight budget, so s/2 only got an empty first frame.
    final s2Before = frames
        .where((f) => f[0] == 'data' && f[1] == 2)
        .expand((f) => f[2]! as List<Object?>)
        .toList();
    expect(s2Before, isEmpty);

    // Closing ch 1 without ACKing frees link._flight and must pump ch 2.
    frames.clear();
    link.receive(['close', 1]);
    await _settle();

    final s2After = frames
        .where((f) => f[0] == 'data' && f[1] == 2)
        .expand((f) => f[2]! as List<Object?>)
        .map((e) => (e! as List)[1])
        .toList();
    expect(s2After, ['waiting-behind-s1']);
  });
}

void Function() _wire(
  HiveNode x,
  HiveNode y, {
  void Function(List<Object?> frame)? onAToB,
  void Function(List<Object?> frame)? onBToA,
}) {
  var up = true;
  late final HiveLink toX;
  final toY = x.link(y.id, (frame) {
    final wire = jsonDecode(jsonEncode(frame)) as List<Object?>;
    onAToB?.call(wire);
    scheduleMicrotask(() {
      if (up) toX.receive(wire);
    });
  });
  toX = y.link(x.id, (frame) {
    final wire = jsonDecode(jsonEncode(frame)) as List<Object?>;
    onBToA?.call(wire);
    scheduleMicrotask(() {
      if (up) toY.receive(wire);
    });
  });
  return () {
    up = false;
    toY.down();
    toX.down();
  };
}

Future<void> _settle({int rounds = 12}) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
