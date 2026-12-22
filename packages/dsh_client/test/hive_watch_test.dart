// Following a Host's agents and rooms, against a Host made of the same node.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_client/src/hive/node.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

class _Socket extends StreamView<dynamic> implements WebSocket {
  _Socket(_Host host) : this._(host, StreamController<dynamic>());
  _Socket._sync(_Host host, bool sync) : this._(host, StreamController<dynamic>(sync: sync));
  _Socket._(this.host, this.incoming) : super(incoming.stream);

  final _Host host;
  final StreamController<dynamic> incoming;
  HiveLink? link;

  void send(Object? message) {
    if (!incoming.isClosed) incoming.add(jsonEncode(message));
  }

  @override
  void add(dynamic data) {
    final message = jsonDecode(data as String);
    if (message is List<Object?>) return link!.receive(message);
    final request = message as Map<String, Object?>;
    void answer(Object? result) => send({'id': request['id'], 'ok': true, 'result': result});
    if (request['op'] == 'link') {
      answer({'v': 1, 'node': host.node.id});
      link = host.node.link(request['node']! as String, send);
    } else {
      host.asked.add(request);
      answer(host.replies[request['op']] ?? {'room': 'r2'});
    }
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    link?.down();
    unawaited(incoming.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Host {
  var node = HiveNode('host-1');
  final asked = <Map<String, Object?>>[];
  final replies = <Object?, Object?>{};
  _Socket? socket;

  void here(
    bool busy, {
    List<Map<String, Object?>>? asks,
    Map<String, Object?>? files,
    String? mode,
    String? model,
    String? effort,
    bool syntheticBypass = false,
  }) => node.append(
    'hive',
    {
      'here': {
        'id': 'pc',
        'name': 'study',
        'files': ?files,
        'agents': [
          {'id': 'codex', 'label': 'Codex'},
        ],
        'sessions': [
          {
            'key': 'codex/1',
            'agent': 'codex',
            'label': 'Codex',
            'cwd': '/w',
            'busy': busy,
            'room': 'r1',
            'seat': 'codex',
            'mode': ?mode,
            'model': ?model,
            'effort': ?effort,
            if (syntheticBypass) 'syntheticBypass': true,
            if (asks != null) ...{'waiting': true, 'asks': asks},
          },
        ],
      },
    },
    {'k': 'here', 'x': 'here'},
  );

  void room(String id) {
    node.append('hive', {'room': id, 'title': 'fix it'}, {'k': 'r/$id', 'x': 'r/$id'});
    record(id, 1, {
      'by': 'you',
      'open': {'title': 'fix it', 'cwd': '/w'},
    });
  }

  void record(String room, int n, Map<String, Object?> body) => node.append('t/$room', {
    'id': '$n.pc.$n',
    'at': [n, 'pc'],
    'time': n,
    ...body,
  });
}

void main() {
  late _Host host;
  late HiveWatch watch;
  setUp(() {
    host = _Host();
    watch = HiveWatch(AgentChannel(() async => host.socket = _Socket(host)));
  });
  tearDown(() => watch.dispose());

  Future<HiveHostView> until(bool Function(HiveHostView) test) async =>
      test(watch.view) ? watch.view : await watch.changes.firstWhere(test).timeout(const Duration(seconds: 5));

  test('who is here, what they say and their rooms, as it happens and after a restart', () async {
    host
      ..here(false)
      ..room('r1');
    host.node.append('talk', {'time': 5, 'from': 'dsh/1', 'to': 'codex/1', 'kind': 'ask', 'ask': 'a1', 'text': 'hi'});
    expect(await watch.start(), isTrue);
    var view = await until((view) => view.rooms['r1']?.all.length == 1 && view.talk.length == 1);
    expect((view.id, view.name, view.agents.single.label), ('pc', 'study', 'Codex'));
    expect((view.sessions.single.busy, view.sessions.single.seat), (false, 'codex'));
    expect((view.talk.single.kind, view.talk.single.text), (PeerMessageKind.ask, 'hi'));

    host
      ..here(true)
      ..record('r1', 2, {'by': 'codex', 'say': 'on it', 'to': <String>[]});
    view = await until((view) => view.sessions.single.busy && view.rooms['r1']!.all.length == 2);
    expect(view.rooms['r1']!.view().title, 'fix it');

    // The Host starts again: another node, with what it kept.
    final old = host.socket!;
    host.node = HiveNode('host-2');
    host
      ..here(false)
      ..room('r1')
      ..record('r1', 2, {'by': 'codex', 'say': 'on it', 'to': <String>[]})
      ..record('r1', 3, {'by': 'you', 'say': 'thanks', 'to': <String>[]});
    await old.close();
    view = await until((view) => view.rooms['r1']!.all.length == 3);
    expect([for (final record in view.rooms['r1']!.all) ?record.say], ['on it', 'thanks']);
    expect(view.talk, isEmpty);
  });

  test('live talk keeps the latest 500 across batches', () async {
    host.here(false);
    void say(int i) => host.node.append('talk', {'time': i, 'from': 'a', 'to': 'b'});
    say(0);
    await watch.start();
    await until((view) => view.talk.isNotEmpty);
    for (var i = 1; i <= 505; i++) {
      say(i);
    }
    final view = await until((view) => view.talk.lastOrNull?.time == 505);
    expect(view.talk, hasLength(500));
    expect(view.talk.first.time, 6);
  });

  test('speaks in rooms', () async {
    host.here(false);
    await watch.start();
    expect(await watch.openRoom(text: 'go', agents: ['codex'], cwd: '/w'), 'r2');
    await watch.say('r2', 'more', to: 'codex');
    expect(
      [for (final each in host.asked) (each['op'], each['to'] ?? each['cwd'])],
      [('room-open', '/w'), ('room-say', 'codex')],
    );
  });

  test(
    'pictures and files said along: sent as base64, kept in the record, fetched back from the Host that has them',
    () async {
      host.here(false, files: {'maxFiles': 6, 'maxFileBytes': 2097152, 'maxMessageBytes': 2621440});
      host.room('r1');
      host.record('r1', 2, {
        'by': 'you',
        'say': 'look',
        'to': <String>[],
        'files': [
          {'id': 'f1', 'name': 'pic.png', 'mediaType': 'image/png', 'size': 70, 'width': 2, 'height': 3, 'host': 'pc'},
          {'id': 'f2', 'name': 'a.txt', 'mediaType': 'text/plain', 'size': 3, 'host': 'laptop'},
          {'name': 'has no id'},
        ],
      });
      host.record('r1', 3, {'by': 'codex', 'say': 'no files', 'to': <String>[]});
      await watch.start();
      final view = await until((view) => view.rooms['r1']?.all.length == 3 && view.attachments != null);
      expect(view.attachments, (maxFiles: 6, maxFileBytes: 2097152, maxMessageBytes: 2621440));
      final [pic, text] = view.rooms['r1']!.all[1].files;
      expect(
        (pic.name, pic.mediaType, pic.size, pic.width, pic.height, pic.here),
        ('pic.png', 'image/png', 70, 2, 3, true),
      );
      expect(
        (text.name, text.width, text.here),
        ('a.txt', null, false),
        reason: 'known, but its bytes are on another device',
      );
      expect(view.rooms['r1']!.all.last.files, isEmpty);

      await watch.say(
        'r1',
        'see',
        to: 'codex',
        attachments: [
          (name: 'pic.png', mediaType: 'image/png', bytes: Uint8List.fromList([1, 2, 3])),
        ],
      );
      await watch.say('r1', 'plain');
      final [withFiles, plain] = host.asked.where((each) => each['op'] == 'room-say').toList();
      expect(withFiles['files'], [
        {'name': 'pic.png', 'mediaType': 'image/png', 'data': 'AQID'},
      ]);
      expect(plain.containsKey('files'), isFalse, reason: 'an older Host sees what it always saw');

      host.replies['room-file'] = {'name': 'pic.png', 'mediaType': 'image/png', 'size': 3, 'data': 'AQID'};
      expect(await watch.roomFile('r1', 'f1'), [1, 2, 3]);
      expect(host.asked.last, containsPair('file', 'f1'));
    },
  );

  test(
    'the files a finished task made: listed in its record, `here` by the Host, the bytes fetched with room-made',
    () async {
      host.here(false);
      host.room('r1');
      host.record('r1', 2, {
        'by': 'codex',
        'add': {'id': 't1', 'title': 'write it'},
      });
      host.record('r1', 3, {
        'by': 'codex',
        'task': 't1',
        'on': '2.pc.2',
        'change': {
          'state': 'done',
          'who': 'codex',
          'result': 'ok',
          'made': [
            {'path': 'out/a.md', 'size': 6, 'host': 'pc'},
            {'path': '/x/b.txt', 'size': 2, 'host': 'laptop'},
            {'size': 1},
          ],
        },
      });
      host.record('r1', 4, {
        'by': 'codex',
        'add': {'id': 't2', 'title': 'plain'},
      });
      await watch.start();
      final view = await until((view) => view.rooms['r1']?.all.length == 4);
      final tasks = view.rooms['r1']!.view().tasks;
      expect(tasks['t1']!.made, [(path: 'out/a.md', size: 6, here: true), (path: '/x/b.txt', size: 2, here: false)]);
      expect(tasks['t2']!.made, isEmpty);

      host.replies['room-made'] = {'name': 'a.md', 'mediaType': 'text/markdown', 'size': 3, 'data': 'AQID'};
      expect(await watch.roomMade('r1', 't1', 'out/a.md'), [1, 2, 3]);
      expect(
        host.asked.last,
        allOf(containsPair('op', 'room-made'), containsPair('task', 't1'), containsPair('path', 'out/a.md')),
      );
    },
  );

  test('an older Host takes no attachments: nothing in its entry says it does', () async {
    host
      ..here(false)
      ..room('r1');
    await watch.start();
    final view = await until((view) => view.rooms['r1'] != null);
    expect(view.attachments, isNull);
  });

  test('what a session waits for, as it is asked and answered; an older Host says nothing of it', () async {
    host.here(false);
    await watch.start();
    var view = await until((view) => view.sessions.isNotEmpty);
    expect(view.sessions.single.waiting, isFalse);
    expect(view.sessions.single.asks, isEmpty);

    host.here(
      true,
      asks: [
        {
          'id': 'p1',
          'kind': 'permission',
          'title': 'Run a command',
          'text': 'npm test',
          'free': false,
          'options': [
            {'id': 'allow-once', 'label': 'Allow', 'kind': 'allow-once'},
            {'id': 'reject', 'label': 'Reject', 'kind': 'reject'},
          ],
        },
        {
          'id': 'q1#0',
          'kind': 'question',
          'title': 'Branch',
          'free': true,
          'options': [
            {'id': '0', 'label': 'main', 'kind': 'choice'},
            {'label': 'has no id'},
          ],
        },
        {'title': 'has no id either'},
      ],
    );
    view = await until((view) => view.sessions.single.asks.isNotEmpty);
    final [permission, question] = view.sessions.single.asks;
    expect(view.sessions.single.waiting, isTrue);
    expect(
      (permission.id, permission.kind, permission.title, permission.text, permission.free),
      ('p1', 'permission', 'Run a command', 'npm test', false),
    );
    expect(
      [for (final option in permission.options) (option.id, option.label, option.kind)],
      [('allow-once', 'Allow', 'allow-once'), ('reject', 'Reject', 'reject')],
    );
    expect((question.id, question.text, question.free, question.options.single.kind), ('q1#0', null, true, 'choice'));

    await watch.answerAsk('codex/1', 'p1', option: 'allow-once');
    await watch.answerAsk('codex/1', 'q1#0', text: 'my own words');
    expect(
      [
        for (final each in host.asked.skip(host.asked.length - 2))
          (each['op'], each['ask'], each['option'], each['text']),
      ],
      [('ask-answer', 'p1', 'allow-once', null), ('ask-answer', 'q1#0', null, 'my own words')],
    );
  });

  test('a Host without rooms is told apart', () async {
    expect(await watch.start(), isFalse);
  });

  test('room-open carries per-agent modes, setSeatMode sends room-seat-mode, and HiveSession reads mode/syntheticBypass', () async {
    host.here(false, mode: 'bypassPermissions', syntheticBypass: true);
    await watch.start();
    final view = await until((view) => view.sessions.isNotEmpty);
    expect((view.sessions.single.mode, view.sessions.single.syntheticBypass), ('bypassPermissions', true));

    await watch.openRoom(
      text: 'ship',
      agents: ['claude', 'codex'],
      cwd: '/w',
      modes: {'claude': 'bypassPermissions', 'codex': 'full-access'},
    );
    await watch.openRoom(text: 'plain', agents: ['codex'], cwd: '/w');
    await watch.setSeatMode('r2', 'claude', 'acceptEdits');
    await watch.answerAsk('codex/1', 'p1', option: 'reject', text: 'do not delete');

    final [withModes, withoutModes, seatMode, rejectAsk] = host.asked.skip(host.asked.length - 4).toList();
    expect(withModes['op'], 'room-open');
    expect(withModes['modes'], {'claude': 'bypassPermissions', 'codex': 'full-access'});
    expect(withoutModes.containsKey('modes'), isFalse, reason: 'older Hosts see no extra key when modes is empty');
    expect((seatMode['op'], seatMode['room'], seatMode['seat'], seatMode['mode']), (
      'room-seat-mode',
      'r2',
      'claude',
      'acceptEdits',
    ));
    expect((rejectAsk['op'], rejectAsk['option'], rejectAsk['text']), ('ask-answer', 'reject', 'do not delete'));
  });

  test(
    'discovers reachable mesh neighbours behind the linked Host, follows live updates, and cleans up on disconnect',
    () async {
      void Function() linkNodes(HiveNode a, HiveNode b) {
        var up = true;
        late HiveLink linkA;
        late HiveLink linkB;
        void forward(HiveLink Function() target, List<Object?> frame) {
          final wire = jsonDecode(jsonEncode(frame)) as List<Object?>;
          scheduleMicrotask(() {
            if (up) target().receive(wire);
          });
        }

        linkA = a.link(b.id, (frame) => forward(() => linkB, frame));
        linkB = b.link(a.id, (frame) => forward(() => linkA, frame));
        return () {
          up = false;
          linkA.down();
          linkB.down();
        };
      }

      void publishPhone(HiveNode node, {required bool busy}) {
        node.append(
          'hive',
          {
            'here': {
              'id': 'phone-1',
              'name': 'Pixel',
              'phone': true,
              'agents': [
                {'id': 'dsh', 'label': 'DSH'},
              ],
              'sessions': [
                {
                  'key': 'dsh/1',
                  'agent': 'dsh',
                  'label': 'DSH',
                  'cwd': '/phone',
                  'busy': busy,
                  'room': 'r-cross',
                  'seat': 'dsh',
                },
              ],
            },
          },
          {'k': 'here', 'x': 'here'},
        );
      }

      host.here(false);
      final phoneBridge = HiveNode('phone-bridge-1');
      publishPhone(phoneBridge, busy: false);
      phoneBridge.append('hive', {'room': 'r-cross', 'title': 'cross'}, {'k': 'r/r-cross', 'x': 'r/r-cross'});
      phoneBridge.append('t/r-cross', {
        'id': '1.phone-1.1',
        'at': [1, 'phone-1'],
        'time': 10,
        'by': 'you',
        'open': {'title': 'cross', 'cwd': '/phone'},
      });
      phoneBridge.append('talk', {
        'time': 12,
        'from': 'dsh/1',
        'to': 'codex/1@pc',
        'kind': 'ask',
        'ask': 'a1@phone-1',
        'text': 'from phone',
      });
      phoneBridge.append('s/dsh/1', {'type': 'user.message', 'text': 'private'});

      final relayAllowed = RegExp(r'^[^/]+/(hive$|talk$|t/|to/)');
      final phoneRelay = HiveNode('phone-relay-1', may: (_, feed) => relayAllowed.hasMatch(feed));
      final cutBridge = linkNodes(phoneBridge, phoneRelay);
      final cutDesktop = linkNodes(phoneRelay, host.node);

      expect(await watch.start(), isTrue);
      var view = await until(
        (v) =>
            v.neighbours.length == 1 &&
            v.neighbours.single.rooms['r-cross']?.all.length == 1 &&
            v.neighbours.single.talk.length == 1,
      );
      final phone = view.neighbours.single;
      expect((phone.id, phone.name, phone.isPhone), ('phone-1', 'Pixel', true));
      expect(phone.agents.single, (id: 'dsh', label: 'DSH'));
      expect((phone.sessions.single.busy, phone.sessions.single.room), (false, 'r-cross'));
      expect(phone.talk.single.text, 'from phone');

      for (var i = 1; i <= 502; i++) {
        phoneBridge.append('talk', {'time': i, 'from': 'dsh/1', 'to': 'codex/1'});
      }
      view = await until((v) => v.neighbours.single.talk.lastOrNull?.time == 502);
      expect(view.neighbours.single.talk, hasLength(500));
      expect(view.neighbours.single.talk.first.time, 3);

      // Live updates from the neighbour propagate automatically.
      publishPhone(phoneBridge, busy: true);
      view = await until((v) => v.neighbours.length == 1 && v.neighbours.single.sessions.single.busy);
      expect(view.neighbours.single.sessions.single.busy, isTrue);

      // Disconnecting the phone removes it cleanly from neighbours.
      cutDesktop();
      cutBridge();
      view = await until((v) => v.neighbours.isEmpty);
      expect(view.neighbours, isEmpty);

      // Reconnecting after a phone restart (brand new node id, same host id) shows it once without duplicates.
      final phoneBridge2 = HiveNode('phone-bridge-2');
      publishPhone(phoneBridge2, busy: false);
      final phoneRelay2 = HiveNode('phone-relay-2', may: (_, feed) => relayAllowed.hasMatch(feed));
      final cut2a = linkNodes(phoneBridge2, phoneRelay2);
      final cut2b = linkNodes(phoneRelay2, host.node);
      addTearDown(() {
        cut2b();
        cut2a();
      });
      view = await until((v) => v.neighbours.length == 1 && v.neighbours.single.id == 'phone-1');
      expect(view.neighbours.single.sessions.single.busy, isFalse);
    },
  );

  test('shared HiveNode only surfaces neighbours routed behind each watch\'s own Host', () async {
    void linkNodes(HiveNode a, HiveNode b) {
      late HiveLink linkA;
      late HiveLink linkB;
      void forward(HiveLink Function() target, List<Object?> frame) {
        final wire = jsonDecode(jsonEncode(frame)) as List<Object?>;
        scheduleMicrotask(() => target().receive(wire));
      }

      linkA = a.link(b.id, (frame) => forward(() => linkB, frame));
      linkB = b.link(a.id, (frame) => forward(() => linkA, frame));
    }

    final shared = HiveNode('app-shared', may: (_, feed) => RegExp(r'^[^/]+/(hive$|talk$|t/|to/)').hasMatch(feed));
    final hostA = _Host()..node = HiveNode('node-a');
    hostA.node.append('hive', {
      'here': {'id': 'host-a', 'name': 'A', 'agents': <Object?>[], 'sessions': <Object?>[]},
    }, {'k': 'here', 'x': 'here'});
    final hostB = _Host()..node = HiveNode('node-b');
    hostB.node.append('hive', {
      'here': {'id': 'host-b', 'name': 'B', 'agents': <Object?>[], 'sessions': <Object?>[]},
    }, {'k': 'here', 'x': 'here'});
    final hostC = HiveNode('node-c');
    hostC.append('hive', {
      'here': {'id': 'host-c', 'name': 'C', 'agents': <Object?>[], 'sessions': <Object?>[]},
    }, {'k': 'here', 'x': 'here'});
    linkNodes(hostB.node, hostC);

    final watchA = HiveWatch(AgentChannel(() async => hostA.socket = _Socket(hostA), node: shared));
    final watchB = HiveWatch(AgentChannel(() async => hostB.socket = _Socket(hostB), node: shared));
    addTearDown(() async {
      await watchA.dispose();
      await watchB.dispose();
    });

    await watchA.start();
    await watchB.start();
    final viewB = await (watchB.view.neighbours.isNotEmpty
        ? Future.value(watchB.view)
        : watchB.changes.firstWhere((v) => v.neighbours.length == 1).timeout(const Duration(seconds: 5)));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(viewB.neighbours.map((n) => n.id), ['host-c']);
    expect(watchA.view.neighbours, isEmpty);
  });

  test('removeSeat, rebindSeat, and deleteRoom send expected ops and hide deleted rooms from feeds', () async {
    host
      ..here(false)
      ..room('r1')
      ..room('r2');
    expect(await watch.start(), isTrue);
    await until((v) => v.rooms.containsKey('r1') && v.rooms.containsKey('r2'));

    await watch.removeSeat('r1', 'codex');
    await watch.renameSeat('r1', 'codex', 'Reviewer');
    await watch.renameSeat('r1', 'codex', '');
    await watch.rebindSeat('r1', 'codex', agent: 'dsh', session: 'dsh/9', cwd: '/alt', mode: 'bypass');
    await watch.deleteRoom('r2');

    expect(
      host.asked.map((req) => (req['op'], req['room'], req['seat'], req['name'], req['agent'], req['session'], req['cwd'], req['mode'])),
      [
        ('room-seat-remove', 'r1', 'codex', null, null, null, null, null),
        ('room-seat-rename', 'r1', 'codex', 'Reviewer', null, null, null, null),
        ('room-seat-rename', 'r1', 'codex', '', null, null, null, null),
        ('room-seat-rebind', 'r1', 'codex', null, 'dsh', 'dsh/9', '/alt', 'bypass'),
        ('room-delete', 'r2', null, null, null, null, null, null),
      ],
    );

    // Tombstone on hive index drops r2 and records it in deletedRooms.
    host.node.append('hive', {'room': 'r2', 'deleted': true}, {'k': 'r/r2', 'x': 'r/r2'});
    var view = await until((v) => !v.rooms.containsKey('r2') && v.deletedRooms.contains('r2'));
    expect(view.rooms.keys, ['r1']);

    // Tombstone record on t/r1 drops r1 as well.
    host.record('r1', 2, {'by': 'you', 'deleted': true});
    view = await until((v) => !v.rooms.containsKey('r1') && v.deletedRooms.contains('r1'));
    expect(view.rooms, isEmpty);
    expect(view.deletedRooms, containsAll(['r1', 'r2']));
  });

  group('link error classification and HiveWatch startup retry recovery', () {
    for (final code in [
      'RPC_TIMEOUT',
      'RATE_LIMITED',
      'internal',
      'agent-backends/link-lost',
      'agent-backends/disposed',
    ]) {
      test('transient Remote $code during _link does not poison _linked and recovers on retry', () {
        fakeAsync((async) {
          final remoteHost = _RemoteHiveHost()..here(false)..room('r1');
          remoteHost.nextWatchActions.add(_RemoteWatchAction.error(code, 'transient $code'));
          final client = DshClient.withCarrier(
            remoteHost.carrier,
            muxOptions: const MuxOptions(retryCaps: [Duration(milliseconds: 10)]),
          );
          final remoteWatch = HiveWatch(client.openAgentChannel());

          Object? caught;
          unawaited(remoteWatch.start().then((_) {}, onError: (Object e) => caught = e));
          async.flushMicrotasks();

          expect(caught, isA<DshRemoteException>().having((e) => e.code, 'code', code));
          expect(remoteHost.linkOpens, 1);

          // Automatic _retry() fires at 2s and establishes the link without poisoning _linked.
          async.elapse(const Duration(seconds: 2));
          async.elapse(const Duration(milliseconds: 50));

          expect(remoteHost.linkOpens, 2);
          expect(remoteWatch.view.id, 'pc');
          expect(remoteWatch.view.rooms['r1']?.all.length, 1);

          unawaited(remoteWatch.dispose());
          unawaited(client.close());
          async.flushMicrotasks();
          expect(async.pendingTimers, isEmpty);
        });
      });

  test('HiveSession reads model and effort from here.sessions and normalizes empty strings', () async {
    host.here(false, model: 'gpt-5', effort: 'high');
    expect(await watch.start(), isTrue);
    var view = await until((v) => v.sessions.isNotEmpty);
    expect((view.sessions.single.model, view.sessions.single.effort), ('gpt-5', 'high'));

    host.here(true, model: '', effort: '');
    view = await until((v) => v.sessions.single.busy);
    expect((view.sessions.single.model, view.sessions.single.effort), (null, null));

    // Older Host omitting model/effort produces nulls.
    host.here(false);
    view = await until((v) => !v.sessions.single.busy);
    expect((view.sessions.single.model, view.sessions.single.effort), (null, null));
  });

  test(
    'RoomMemberSpec serializes cleanly and openRoom supports multi-instance members while keeping legacy agents compat',
    () async {
      const minimal = RoomMemberSpec(agent: 'claude');
      expect(minimal.toJson(), {'agent': 'claude'});
      expect(minimal, const RoomMemberSpec(agent: 'claude'));
      expect(minimal.hashCode, const RoomMemberSpec(agent: 'claude').hashCode);

      const emptyOptionals = RoomMemberSpec(
        agent: 'claude',
        name: '',
        cwd: '',
        mode: '',
        model: '',
        effort: '',
        session: '',
      );
      expect(emptyOptionals.toJson(), {'agent': 'claude'});

      const full = RoomMemberSpec(
        agent: 'claude@pc',
        name: 'Architect',
        cwd: '/repo/a',
        mode: 'plan',
        model: 'claude-opus-4-6',
        effort: 'high',
        first: true,
        session: 'claude/s1',
      );
      expect(full.toJson(), {
        'agent': 'claude@pc',
        'name': 'Architect',
        'cwd': '/repo/a',
        'mode': 'plan',
        'model': 'claude-opus-4-6',
        'effort': 'high',
        'first': true,
        'session': 'claude/s1',
      });

      host.here(false);
      await watch.start();

      host.replies['room-open'] = {'room': 'r-multi'};
      final multiId = await watch.openRoom(
        text: 'audit both',
        title: 'Dual Claude',
        cwd: '/repo',
        members: const [
          RoomMemberSpec(
            agent: 'claude',
            name: 'Alpha',
            cwd: '/repo/a',
            mode: 'plan',
            model: 'claude-opus-4-6',
            effort: 'high',
            first: true,
          ),
          RoomMemberSpec(agent: 'claude', name: 'Beta', cwd: '/repo/b', model: 'claude-sonnet-4-6', effort: 'low'),
        ],
      );
      expect(multiId, 'r-multi');
      final multiReq = host.asked.last;
      expect(multiReq['op'], 'room-open');
      expect(multiReq.containsKey('agents'), isFalse);
      expect(multiReq['members'], [
        {
          'agent': 'claude',
          'name': 'Alpha',
          'cwd': '/repo/a',
          'mode': 'plan',
          'model': 'claude-opus-4-6',
          'effort': 'high',
          'first': true,
        },
        {'agent': 'claude', 'name': 'Beta', 'cwd': '/repo/b', 'model': 'claude-sonnet-4-6', 'effort': 'low'},
      ]);

      host.replies['room-open'] = {'room': 'r-legacy'};
      expect(await watch.openRoom(text: 'plain', agents: ['codex'], cwd: '/w'), 'r-legacy');
      final legacyReq = host.asked.last;
      expect(legacyReq['agents'], ['codex']);
      expect(legacyReq.containsKey('members'), isFalse);
    },
  );

  test(
    'openRoom downgrades lossless members to legacy wire fields for older Hosts and preserves members when non-lossless',
    () async {
      host.here(false);
      await watch.start();

      // 1) Plain 1-member room via `members` (e.g. from NewRoomSheet) -> legacy wire format, NO `members`.
      await watch.openRoom(
        text: 'hello',
        cwd: '/w',
        members: const [RoomMemberSpec(agent: 'codex', mode: 'auto', first: true)],
      );
      final plainReq = host.asked.last;
      expect(plainReq['op'], 'room-open');
      expect(plainReq.containsKey('members'), isFalse);
      expect(plainReq['agents'], ['codex']);
      expect(plainReq['cwd'], '/w');
      expect(plainReq['modes'], {'codex': 'auto'});
      expect(plainReq['first'], ['codex']);
      expect(plainReq.containsKey('folders'), isFalse);

      // 2) Cross-host unique members agreeing on per-host cwd -> legacy wire format with merged folders/modes/first.
      await watch.openRoom(
        text: 'cross',
        cwd: '/repo',
        folders: const {'pc2': '/pc2/repo'},
        members: const [
          RoomMemberSpec(agent: 'claude', cwd: '/repo', mode: 'acceptEdits', first: true),
          RoomMemberSpec(agent: 'claude@pc2', cwd: '/pc2/repo', mode: 'plan'),
          RoomMemberSpec(agent: 'codex@pc2', mode: 'auto'),
        ],
      );
      final crossReq = host.asked.last;
      expect(crossReq.containsKey('members'), isFalse);
      expect(crossReq['agents'], ['claude', 'claude@pc2', 'codex@pc2']);
      expect(crossReq['cwd'], '/repo');
      expect(crossReq['folders'], {'pc2': '/pc2/repo'});
      expect(crossReq['modes'], {'claude': 'acceptEdits', 'claude@pc2': 'plan', 'codex@pc2': 'auto'});
      expect(crossReq['first'], ['claude']);

      // 3) Single local member with cwd when room cwd is omitted -> lossless downgrade promotes cwd.
      await watch.openRoom(
        text: 'solo cwd',
        members: const [RoomMemberSpec(agent: 'claude', cwd: '/solo')],
      );
      final soloReq = host.asked.last;
      expect(soloReq.containsKey('members'), isFalse);
      expect(soloReq['agents'], ['claude']);
      expect(soloReq['cwd'], '/solo');

      // 4) `each: true` omits `first` and downgrades cleanly when lossless.
      await watch.openRoom(
        text: 'each',
        cwd: '/w',
        each: true,
        members: const [RoomMemberSpec(agent: 'claude', mode: 'plan', first: true)],
      );
      final eachReq = host.asked.last;
      expect(eachReq.containsKey('members'), isFalse);
      expect(eachReq['agents'], ['claude']);
      expect(eachReq['modes'], {'claude': 'plan'});
      expect(eachReq['each'], isTrue);
      expect(eachReq.containsKey('first'), isFalse);

      // 5) Non-lossless cases MUST emit `members` and MUST NOT emit legacy `agents` (so old Hosts reject cleanly instead of dropping config).
      final nonLosslessCases = <String, Future<String> Function()>{
        'duplicate agent': () => watch.openRoom(
          text: 'dup',
          cwd: '/w',
          members: const [RoomMemberSpec(agent: 'claude'), RoomMemberSpec(agent: 'claude')],
        ),
        'custom name': () => watch.openRoom(
          text: 'name',
          cwd: '/w',
          members: const [RoomMemberSpec(agent: 'claude', name: 'Lead')],
        ),
        'custom model': () => watch.openRoom(
          text: 'model',
          cwd: '/w',
          members: const [RoomMemberSpec(agent: 'claude', model: 'claude-opus-4-6')],
        ),
        'custom effort': () => watch.openRoom(
          text: 'effort',
          cwd: '/w',
          members: const [RoomMemberSpec(agent: 'claude', effort: 'high')],
        ),
        'bound session': () => watch.openRoom(
          text: 'session',
          cwd: '/w',
          members: const [RoomMemberSpec(agent: 'claude', session: 'claude/s1')],
        ),
        'local cwd differs from room cwd': () => watch.openRoom(
          text: 'local-override',
          cwd: '/repo',
          members: const [RoomMemberSpec(agent: 'claude', cwd: '/repo/sub')],
        ),
        'two local members with different cwds': () => watch.openRoom(
          text: 'local-diff',
          members: const [
            RoomMemberSpec(agent: 'claude', cwd: '/repo/a'),
            RoomMemberSpec(agent: 'codex', cwd: '/repo/b'),
          ],
        ),
        'local member explicit cwd alongside omitted cwd when room cwd is null': () => watch.openRoom(
          text: 'local-mixed',
          members: const [
            RoomMemberSpec(agent: 'claude', cwd: '/repo/a'),
            RoomMemberSpec(agent: 'codex'),
          ],
        ),
        'two remote members on same host with different cwds': () => watch.openRoom(
          text: 'remote-diff',
          cwd: '/repo',
          members: const [
            RoomMemberSpec(agent: 'claude@pc2', cwd: '/pc2/a'),
            RoomMemberSpec(agent: 'codex@pc2', cwd: '/pc2/b'),
          ],
        ),
        'remote member explicit cwd alongside omitted cwd on same host without folder': () => watch.openRoom(
          text: 'remote-mixed',
          cwd: '/repo',
          members: const [
            RoomMemberSpec(agent: 'claude@pc2', cwd: '/pc2/a'),
            RoomMemberSpec(agent: 'codex@pc2'),
          ],
        ),
      };

      for (final MapEntry(key: label, value: invoke) in nonLosslessCases.entries) {
        await invoke();
        final req = host.asked.last;
        expect(req.containsKey('members'), isTrue, reason: '$label must send members');
        expect(req.containsKey('agents'), isFalse, reason: '$label must not send legacy agents fallback');
      }
    },
  );

  test('addSeat sends room-seat-add and parses created RoomSeat list', () async {
    host.here(false);
    await watch.start();

    host.replies['room-seat-add'] = {
      'seats': [
        {
          'id': 'claude-2',
          'agent': 'claude',
          'node': 'pc',
          'label': 'Claude',
          'name': 'Reviewer',
          'cwd': '/repo/sub',
          'mode': 'plan',
          'model': 'claude-opus-4-6',
          'effort': 'high',
        },
        {'id': 'codex', 'agent': 'codex', 'node': 'srv', 'label': 'Codex'},
      ],
    };

    final added = await watch.addSeat('r1', const [
      RoomMemberSpec(
        agent: 'claude',
        name: 'Reviewer',
        cwd: '/repo/sub',
        mode: 'plan',
        model: 'claude-opus-4-6',
        effort: 'high',
      ),
      RoomMemberSpec(agent: 'codex@srv', session: 'codex/9'),
    ]);

    expect(added, [
      (
        id: 'claude-2',
        agent: 'claude',
        node: 'pc',
        label: 'Claude',
        name: 'Reviewer',
        cwd: '/repo/sub',
        mode: 'plan',
        model: 'claude-opus-4-6',
        effort: 'high',
      ),
      (
        id: 'codex',
        agent: 'codex',
        node: 'srv',
        label: 'Codex',
        name: '',
        cwd: null,
        mode: null,
        model: null,
        effort: null,
      ),
    ]);

    final req = host.asked.last;
    expect(req['op'], 'room-seat-add');
    expect(req['room'], 'r1');
    expect(req['members'], [
      {
        'agent': 'claude',
        'name': 'Reviewer',
        'cwd': '/repo/sub',
        'mode': 'plan',
        'model': 'claude-opus-4-6',
        'effort': 'high',
      },
      {'agent': 'codex@srv', 'session': 'codex/9'},
    ]);
  });

  test('configureSeat and extended rebindSeat distinguish omitted vs set vs explicit clear', () async {
    host.here(false);
    await watch.start();

    // 1. In-place partial update: only model & effort sent.
    host.replies['room-seat-config'] = {
      'seat': {
        'id': 'claude',
        'agent': 'claude',
        'node': 'pc',
        'label': 'Claude',
        'name': 'Clover',
        'cwd': '/w',
        'mode': 'acceptEdits',
        'model': 'claude-opus-4-6',
        'effort': 'high',
      },
      'reset': false,
    };
    final inPlace = await watch.configureSeat('r1', 'claude', model: 'claude-opus-4-6', effort: 'high');
    expect(inPlace.reset, isFalse);
    expect(inPlace.seat, (
      id: 'claude',
      agent: 'claude',
      node: 'pc',
      label: 'Claude',
      name: 'Clover',
      cwd: '/w',
      mode: 'acceptEdits',
      model: 'claude-opus-4-6',
      effort: 'high',
    ));
    final partialReq = host.asked.last;
    expect(partialReq['op'], 'room-seat-config');
    expect(partialReq['model'], 'claude-opus-4-6');
    expect(partialReq['effort'], 'high');
    for (final omitted in ['name', 'cwd', 'mode', 'agent', 'session', 'reset']) {
      expect(partialReq.containsKey(omitted), isFalse, reason: '$omitted should stay omitted when unchanged');
    }

    // 2. Explicit clears via clear* flags serialize null for model/effort/cwd/mode and '' for name.
    host.replies['room-seat-config'] = {
      'seat': {'id': 'claude', 'agent': 'claude', 'node': 'pc', 'label': 'Claude', 'name': ''},
      'reset': true,
    };
    final cleared = await watch.configureSeat(
      'r1',
      'claude',
      clearName: true,
      clearModel: true,
      clearEffort: true,
      clearCwd: true,
      clearMode: true,
    );
    expect(cleared.reset, isTrue);
    expect(cleared.seat?.name, '');
    expect(
      (cleared.seat?.model, cleared.seat?.effort, cleared.seat?.cwd, cleared.seat?.mode),
      (null, null, null, null),
    );
    final clearReq = host.asked.last;
    expect(clearReq['name'], '');
    for (final key in ['model', 'effort', 'cwd', 'mode']) {
      expect(clearReq.containsKey(key), isTrue, reason: '$key must be explicitly present on wire to clear');
      expect(clearReq[key], isNull);
    }

    // 3. Empty string values also normalize to explicit null for model/effort/cwd/mode and '' for name.
    await watch.configureSeat('r1', 'claude', name: '', model: '', effort: '', cwd: '', mode: '');
    final emptyClearReq = host.asked.last;
    expect(emptyClearReq['name'], '');
    for (final key in ['model', 'effort', 'cwd', 'mode']) {
      expect(emptyClearReq.containsKey(key), isTrue);
      expect(emptyClearReq[key], isNull);
    }

    // 4. Full reset config with agent/session/cwd/reset.
    await watch.configureSeat(
      'r1',
      'claude',
      name: 'New',
      agent: 'codex',
      session: 'codex/7',
      cwd: '/alt',
      mode: 'full-access',
      model: 'gpt-5',
      effort: 'max',
      reset: true,
    );
    final resetReq = host.asked.last;
    expect(
      resetReq,
      allOf([
        containsPair('op', 'room-seat-config'),
        containsPair('room', 'r1'),
        containsPair('seat', 'claude'),
        containsPair('name', 'New'),
        containsPair('agent', 'codex'),
        containsPair('session', 'codex/7'),
        containsPair('cwd', '/alt'),
        containsPair('mode', 'full-access'),
        containsPair('model', 'gpt-5'),
        containsPair('effort', 'max'),
        containsPair('reset', true),
      ]),
    );

    // 5. Backward-compatible rebindSeat: bare call omits optional keys; extended call passes model/effort/clear/reset.
    await watch.rebindSeat('r1', 'codex');
    final bareRebind = host.asked.last;
    expect(bareRebind['op'], 'room-seat-rebind');
    for (final omitted in ['agent', 'session', 'name', 'cwd', 'mode', 'model', 'effort', 'reset']) {
      expect(bareRebind.containsKey(omitted), isFalse);
    }

    await watch.rebindSeat(
      'r1',
      'codex',
      name: 'Helper',
      model: 'gpt-5',
      clearEffort: true,
      mode: 'plan',
      reset: false,
    );
    final extRebind = host.asked.last;
    expect(extRebind['op'], 'room-seat-rebind');
    expect(
      (extRebind['name'], extRebind['model'], extRebind['mode'], extRebind['reset']),
      ('Helper', 'gpt-5', 'plan', false),
    );
    expect(extRebind.containsKey('effort') && extRebind['effort'] == null, isTrue);
  });
    }

    for (final code in [
      'METHOD_NOT_ALLOWED',
      'gateway/invocation-unavailable',
      'agent-backends/unsupported',
      'agent-backends/unknown-op',
      'BAD_REQUEST',
      'bad-request',
    ]) {
      test('genuine unsupported Remote $code returns false, locks _linked, and schedules no retry', () {
        fakeAsync((async) {
          final remoteHost = _RemoteHiveHost()..here(false)..room('r1');
          remoteHost.nextWatchActions.add(_RemoteWatchAction.error(code, 'unsupported $code'));
          final client = DshClient.withCarrier(
            remoteHost.carrier,
            muxOptions: const MuxOptions(retryCaps: [Duration(milliseconds: 10)]),
          );
          final remoteWatch = HiveWatch(client.openAgentChannel());

          bool? first;
          unawaited(remoteWatch.start().then((v) => first = v));
          async.flushMicrotasks();
          expect(first, isFalse);
          expect(remoteHost.linkOpens, 1);

          // No retry timer should fire even after advancing past the retry interval.
          async.elapse(const Duration(seconds: 5));
          expect(remoteHost.linkOpens, 1);

          // Subsequent start() reuses cached _linkedValue = false without re-probing.
          bool? second;
          unawaited(remoteWatch.start().then((v) => second = v));
          async.flushMicrotasks();
          expect(second, isFalse);
          expect(remoteHost.linkOpens, 1);

          unawaited(remoteWatch.dispose());
          unawaited(client.close());
          async.flushMicrotasks();
          expect(async.pendingTimers, isEmpty);
        });
      });
    }

    test('WS transient agent-backends/disposed does not poison _linked while unknown-op locks false', () {
      fakeAsync((async) {
        final wsHost = _Host()..here(false)..room('r1');
        var linkRequests = 0;
        final transientWatch = HiveWatch(
          AgentChannel(
            () async => _ScriptedSocket(
              wsHost,
              linkError: () => ++linkRequests == 1 ? 'disposed' : null,
            ),
          ),
        );

        Object? caught;
        unawaited(transientWatch.start().then((_) {}, onError: (Object e) => caught = e));
        async.flushMicrotasks();
        expect(caught, isA<DshRemoteException>().having((e) => e.code, 'code', 'agent-backends/disposed'));
        expect(linkRequests, 1);

        async.elapse(const Duration(seconds: 2));
        async.elapse(const Duration(milliseconds: 50));
        expect(linkRequests, 2);
        expect(transientWatch.view.id, 'pc');
        unawaited(transientWatch.dispose());
        async.flushMicrotasks();

        var oldRequests = 0;
        final oldWatch = HiveWatch(
          AgentChannel(
            () async => _ScriptedSocket(
              wsHost,
              linkError: () {
                oldRequests++;
                return 'unknown-op';
              },
            ),
          ),
        );
        bool? supported;
        unawaited(oldWatch.start().then((v) => supported = v));
        async.flushMicrotasks();
        expect(supported, isFalse);
        async.elapse(const Duration(seconds: 5));
        expect(oldRequests, 1);
        unawaited(oldWatch.dispose());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('HiveWatch.start() schedules retry when Remote tunnel drops mid-open and recovers across multiple failures', () {
      fakeAsync((async) {
        final remoteHost = _RemoteHiveHost()..here(false)..room('r1');
        remoteHost.nextWatchActions.addAll([
          // Attempt 1: Remote link drops before {node} arrives (emits no AgentChannelDown).
          _RemoteWatchAction.dropLink(),
          // Attempt 2: Transient Remote RPC_TIMEOUT on retry.
          _RemoteWatchAction.error('RPC_TIMEOUT', 'stream open timed out'),
          // Attempt 3: succeeds!
        ]);
        final client = DshClient.withCarrier(
          remoteHost.carrier,
          muxOptions: const MuxOptions(retryCaps: [Duration(milliseconds: 10)]),
        );
        final remoteWatch = HiveWatch(client.openAgentChannel());

        // Caller awaiting start() still receives the initial error.
        Object? startError;
        unawaited(remoteWatch.start().then((_) {}, onError: (Object e) => startError = e));
        async.flushMicrotasks();
        expect(startError, isA<DshCarrierLostException>());
        expect(remoteHost.linkOpens, 1);

        // First retry at 2s hits RPC_TIMEOUT -> schedules another retry.
        async.elapse(const Duration(seconds: 2));
        expect(remoteHost.linkOpens, 2);
        expect(remoteWatch.view.id, isEmpty);

        // Second retry at 4s succeeds and populates view.
        async.elapse(const Duration(seconds: 2));
        async.elapse(const Duration(milliseconds: 50));
        expect(remoteHost.linkOpens, 3);
        expect(remoteWatch.view.id, 'pc');
        expect(remoteWatch.view.rooms['r1']?.all.length, 1);

        unawaited(remoteWatch.dispose());
        unawaited(client.close());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('Remote stream ending before {node} surfaces DshTransportException and recovers via retry', () {
      fakeAsync((async) {
        final remoteHost = _RemoteHiveHost()..here(false)..room('r1');
        remoteHost.nextWatchActions.add(_RemoteWatchAction.endImmediately());
        final client = DshClient.withCarrier(
          remoteHost.carrier,
          muxOptions: const MuxOptions(retryCaps: [Duration(milliseconds: 10)]),
        );
        final remoteWatch = HiveWatch(client.openAgentChannel());

        Object? startError;
        unawaited(remoteWatch.start().then((_) {}, onError: (Object e) => startError = e));
        async.flushMicrotasks();
        expect(startError, isA<DshTransportException>());
        expect(remoteHost.linkOpens, 1);

        async.elapse(const Duration(seconds: 2));
        async.elapse(const Duration(milliseconds: 50));
        expect(remoteHost.linkOpens, 2);
        expect(remoteWatch.view.id, 'pc');

        unawaited(remoteWatch.dispose());
        unawaited(client.close());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('Remote stream closing immediately after {node} does not poison _linkedValue and recovers cleanly', () {
      fakeAsync((async) {
        final remoteHost = _RemoteHiveHost()..here(false)..room('r1');
        remoteHost.node.feed('s/codex/1').append({'type': 'notice', 'text': 'alive'});
        remoteHost.replies['attach'] = {
          'key': 'codex/1',
          'sessionId': '1',
          'backendId': 'codex',
          'feed': '${remoteHost.node.id}/s/codex/1',
        };
        remoteHost.nextWatchActions.add(_RemoteWatchAction.helloThenEnd());
        final client = DshClient.withCarrier(
          remoteHost.carrier,
          muxOptions: const MuxOptions(retryCaps: [Duration(milliseconds: 10)]),
        );
        final channel = client.openAgentChannel();
        final remoteWatch = HiveWatch(channel);

        bool? startResult;
        Object? startError;
        unawaited(remoteWatch.start().then((v) => startResult = v, onError: (Object e) => startError = e));
        async.flushMicrotasks();
        expect(startError, isNull);
        expect(remoteHost.linkOpens, 1);

        // If _linkedValue had been poisoned to true, attach() would skip _link() and hang 90s on dead _feeds.
        AgentAttachment? attached;
        unawaited(channel.attach('codex/1').then((v) => attached = v));
        async.flushMicrotasks();
        expect(remoteHost.linkOpens, 2);
        expect(attached?.events.single['text'], 'alive');

        async.elapse(const Duration(seconds: 2));
        async.elapse(const Duration(milliseconds: 50));
        expect(startResult, isTrue);
        expect(remoteWatch.view.id, 'pc');

        unawaited(remoteWatch.dispose());
        unawaited(client.close());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('link teardown during feeds.linked throws DshTransportException instead of poisoning _linkedValue', () {
      fakeAsync((async) {
        final wsHost = _Host()..here(false)..room('r1');
        var connects = 0;
        final channel = AgentChannel(
          () async => _ScriptedSocket(wsHost, closeOnFirstHiveFrame: ++connects == 1),
        );
        final wsWatch = HiveWatch(channel);

        Object? startError;
        unawaited(wsWatch.start().then((_) {}, onError: (Object e) => startError = e));
        async.flushMicrotasks();
        expect(startError, isA<DshTransportException>());
        expect(connects, 1);

        // Retry at 2s re-links cleanly because _linkedValue was NOT poisoned to true.
        async.elapse(const Duration(seconds: 2));
        async.elapse(const Duration(milliseconds: 50));
        expect(connects, 2);
        expect(wsWatch.view.id, 'pc');

        unawaited(wsWatch.dispose());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('Remote stream with missing node followed by end returns false without emitting AgentChannelDown', () {
      fakeAsync((async) {
        final remoteHost = _RemoteHiveHost()..here(false)..room('r1');
        remoteHost.nextWatchActions.add(_RemoteWatchAction.emptyThenEnd());
        final client = DshClient.withCarrier(
          remoteHost.carrier,
          muxOptions: const MuxOptions(retryCaps: [Duration(milliseconds: 10)]),
        );
        final channel = client.openAgentChannel();
        final downs = <AgentChannelDown>[];
        final sub = channel.pushes.listen((p) {
          if (p is AgentChannelDown) downs.add(p);
        });
        final remoteWatch = HiveWatch(channel);

        bool? supported;
        unawaited(remoteWatch.start().then((v) => supported = v));
        async.flushMicrotasks();
        expect(supported, isFalse);
        expect(downs, isEmpty);
        expect(async.pendingTimers, isEmpty);

        unawaited(sub.cancel());
        unawaited(remoteWatch.dispose());
        unawaited(client.close());
        async.flushMicrotasks();
      });
    });

    test('dispose() cancels pending retry and 20s startup timeout timers without leaking', () {
      fakeAsync((async) {
        var attempts = 0;
        final failingWatch = HiveWatch(
          AgentChannel(() async {
            attempts++;
            throw const DshTransportException('offline');
          }),
        );

        Object? err;
        unawaited(failingWatch.start().then((_) {}, onError: (Object e) => err = e));
        async.flushMicrotasks();
        expect(err, isA<DshTransportException>());
        expect(attempts, 1);

        // Disposing before the 2s retry fires cancels the timer cleanly.
        unawaited(failingWatch.dispose());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
        async.elapse(const Duration(seconds: 10));
        expect(attempts, 1);

        // Disposing while waiting for the first `hive` frame cancels the 20s timeout cleanly.
        final silentHost = _Host(); // has no `hive` feed and never replies to `open`
        final hangingWatch = HiveWatch(AgentChannel(() async => _SilentHiveSocket(silentHost)));
        bool? hangingResult;
        unawaited(hangingWatch.start().then((v) => hangingResult = v));
        async.flushMicrotasks();
        unawaited(hangingWatch.dispose());
        async.flushMicrotasks();
        expect(hangingResult, isFalse);
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('non-retryable failures (DshCarrierRefusedException / HTTP 401) do not schedule retries', () {
      fakeAsync((async) {
        for (final error in <DshException>[
          const DshCarrierRefusedException('ACCOUNT_AUTH_REQUIRED', 'sign in again'),
          const DshHttpException(401, 'unauthorized'),
        ]) {
          var attempts = 0;
          final watch = HiveWatch(
            AgentChannel(() async {
              attempts++;
              throw error;
            }),
          );
          Object? caught;
          unawaited(watch.start().then((_) {}, onError: (Object e) => caught = e));
          async.flushMicrotasks();
          expect(caught, same(error));
          expect(async.pendingTimers, isEmpty);
          async.elapse(const Duration(seconds: 5));
          expect(attempts, 1);
          unawaited(watch.dispose());
          async.flushMicrotasks();
        }
      });
    });
  });
}

class _ScriptedSocket extends _Socket {
  _ScriptedSocket(_Host host, {this.linkError, this.closeOnFirstHiveFrame = false})
    : super._sync(host, closeOnFirstHiveFrame);

  final String? Function()? linkError;
  final bool closeOnFirstHiveFrame;
  var _dropped = false;

  @override
  void add(dynamic data) {
    final message = jsonDecode(data as String);
    if (message is List<Object?> && closeOnFirstHiveFrame && !_dropped) {
      _dropped = true;
      unawaited(close());
      return;
    }
    if (message is Map<String, Object?> && message['op'] == 'link') {
      final code = linkError?.call();
      if (code != null) {
        send({
          'id': message['id'],
          'ok': false,
          'error': {'code': code, 'message': 'link error $code'},
        });
        return;
      }
      if (closeOnFirstHiveFrame) {
        scheduleMicrotask(() => super.add(data));
        return;
      }
    }
    super.add(data);
  }
}

class _SilentHiveSocket extends _Socket {
  _SilentHiveSocket(super.host);

  @override
  void add(dynamic data) {
    final message = jsonDecode(data as String);
    if (message is List<Object?>) return; // swallow `open` so `hive` never replies
    super.add(data);
  }
}

sealed class _RemoteWatchAction {
  const _RemoteWatchAction();
  const factory _RemoteWatchAction.error(String code, String message) = _RemoteWatchError;
  const factory _RemoteWatchAction.dropLink() = _RemoteWatchDropLink;
  const factory _RemoteWatchAction.endImmediately() = _RemoteWatchEndImmediately;
  const factory _RemoteWatchAction.helloThenEnd() = _RemoteWatchHelloThenEnd;
  const factory _RemoteWatchAction.emptyThenEnd() = _RemoteWatchEmptyThenEnd;
}

final class _RemoteWatchError extends _RemoteWatchAction {
  const _RemoteWatchError(this.code, this.message);
  final String code;
  final String message;
}

final class _RemoteWatchDropLink extends _RemoteWatchAction {
  const _RemoteWatchDropLink();
}

final class _RemoteWatchEndImmediately extends _RemoteWatchAction {
  const _RemoteWatchEndImmediately();
}

final class _RemoteWatchHelloThenEnd extends _RemoteWatchAction {
  const _RemoteWatchHelloThenEnd();
}

final class _RemoteWatchEmptyThenEnd extends _RemoteWatchAction {
  const _RemoteWatchEmptyThenEnd();
}

class _RemoteHiveHost extends _Host {
  final nextWatchActions = <_RemoteWatchAction>[];
  var linkOpens = 0;
  late final carrier = _FakeRemoteCarrier(this);
}

class _FakeRemoteCarrier extends DshCarrier {
  _FakeRemoteCarrier(this.host);
  final _RemoteHiveHost host;

  @override
  String get kind => 'remote-test';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    expect(endpoint, agentBackendsCallEndpoint);
    final req = (args['request']! as Map).cast<String, Object?>();
    if (req['op'] == 'frames') {
      final peer = req['node']! as String;
      final link = host.node.links[peer];
      if (link == null) {
        return const RpcOk({
          'ok': false,
          'error': {'code': 'link-lost', 'message': 'not linked'},
        });
      }
      for (final frame in req['frames']! as List<Object?>) {
        if (frame is List<Object?>) link.receive(frame);
      }
      return const RpcOk({'ok': true, 'result': <String, Object?>{}});
    }
    return RpcOk({'ok': true, 'result': host.replies[req['op']] ?? <String, Object?>{}});
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async => _FakeRemoteMuxLink(host);

  @override
  Future<void> close() async {}
}

class _FakeRemoteMuxLink implements DshMuxLink {
  _FakeRemoteMuxLink(this.host);
  final _RemoteHiveHost host;
  final _links = <String, HiveLink>{};
  DshMuxFrameHandler? _onFrame;
  DshMuxLossHandler? _onLost;
  var _closed = false;

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    _onFrame = onFrame;
    _onLost = onLost;
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    if (_closed) return;
    if (endpoint == hostEventsEndpoint) {
      scheduleMicrotask(() {
        if (!_closed) {
          _onFrame?.call({
            'type': 'item',
            'streamId': streamId,
            'value': {'type': 'ready', 'clientId': 'c1', 'host': {'home': '/h'}},
          });
        }
      });
      return;
    }
    expect(endpoint, agentBackendsWatchEndpoint);
    host.linkOpens++;
    final action = host.nextWatchActions.isNotEmpty ? host.nextWatchActions.removeAt(0) : null;
    scheduleMicrotask(() {
      if (_closed) return;
      switch (action) {
        case _RemoteWatchError(:final code, :final message):
          _onFrame?.call({
            'type': 'error',
            'streamId': streamId,
            'error': {'code': code, 'message': message, 'details': const <String, Object?>{}},
          });
        case _RemoteWatchDropLink():
          _closed = true;
          _onLost?.call(const DshCarrierLostException('remote tunnel dropped mid-open'), null);
        case _RemoteWatchEndImmediately():
          _onFrame?.call({'type': 'end', 'streamId': streamId});
        case _RemoteWatchHelloThenEnd():
          _onFrame?.call({
            'type': 'item',
            'streamId': streamId,
            'value': {'v': 1, 'node': host.node.id},
          });
          _onFrame?.call({'type': 'end', 'streamId': streamId});
        case _RemoteWatchEmptyThenEnd():
          _onFrame?.call({
            'type': 'item',
            'streamId': streamId,
            'value': const <String, Object?>{'v': 1},
          });
          _onFrame?.call({'type': 'end', 'streamId': streamId});
        case null:
          final req = ((payload['args']! as Map)['request']! as Map).cast<String, Object?>();
          final peer = req['node']! as String;
          _onFrame?.call({
            'type': 'item',
            'streamId': streamId,
            'value': {'v': 1, 'node': host.node.id},
          });
          _links[streamId] = host.node.link(peer, (frame) {
            final wire = jsonDecode(jsonEncode(frame)) as List<Object?>;
            scheduleMicrotask(() {
              if (!_closed && _links.containsKey(streamId)) {
                _onFrame?.call({
                  'type': 'item',
                  'streamId': streamId,
                  'value': {'frames': [wire]},
                });
              }
            });
          });
      }
    });
  }

  @override
  void cancel(String streamId) {
    _links.remove(streamId)?.down();
  }

  @override
  void sendItem(String streamId, Object? value) => throw UnsupportedError('no uplink');

  @override
  void endUplink(String streamId) => throw UnsupportedError('no uplink');

  @override
  Future<void> close(int code, String reason) async {
    _closed = true;
    for (final link in _links.values) {
      link.down();
    }
    _links.clear();
  }
}
