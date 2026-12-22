// A hive a test can write: rooms made of records, devices with agents, and a Host that
// remembers what it was asked. Her agent, its memory and the owner are real.
import 'dart:io';

import 'package:dsh_app/companion/companion_agent.dart';
import 'package:dsh_app/companion/companion_agent_task_ui.dart';
import 'package:dsh_app/companion/companion_mind.dart';
import 'package:dsh_app/companion/companion_hive.dart';
import 'package:dsh_app/companion/companion_initiative.dart';
import 'package:dsh_app/companion/companion_initiative_owner.dart';
import 'package:dsh_app/companion/companion_local.dart';
import 'package:dsh_app/companion/companion_maps.dart';
import 'package:dsh_app/companion/companion_memory.dart';
import 'package:dsh_app/companion/companion_memory_worker.dart';
import 'package:dsh_app/companion/companion_moves.dart';
import 'package:dsh_app/companion/companion_pack.dart';
import 'package:dsh_app/companion/companion_state.dart';
import 'package:dsh_app/state/companion_agent_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqlite3/sqlite3.dart';

const testPc = HostRef.ssh('pc');

/// Ten in the morning here.
final testMorning = DateTime(2026, 12, 16, 10);

class TestRoom {
  TestRoom(this.id, this.title, List<String> agents, this.now, {bool each = false}) {
    put({
      'by': 'you',
      'open': {'title': title, 'cwd': '/work/app', if (each) 'each': true},
    });
    for (final agent in agents) {
      addSeatRecord(id: agent, agent: agent, node: 'pc', label: agent);
    }
  }

  final String id;
  final String title;
  final DateTime Function() now;
  RoomLog log = RoomLog();
  final _rev = <String, String>{};
  var _clock = 0;

  String put(Map<String, Object?> body) {
    final id = '${++_clock}.pc.$_clock';
    log.know(
      RoomRecord.fromJson({
        'id': id,
        'at': [_clock, 'pc'],
        'time': now().millisecondsSinceEpoch,
        ...body,
      })!,
    );
    return id;
  }

  String addSeatRecord({
    required String id,
    required String agent,
    String node = 'pc',
    String? label,
    String? name,
    String? cwd,
    String? mode,
    String? model,
    String? effort,
  }) => put({
    'by': 'you',
    'seat': {
      'id': id,
      'agent': agent,
      'node': node,
      'label': label ?? agent,
      'name': ?name,
      'cwd': ?cwd,
      'mode': ?mode,
      'model': ?model,
      'effort': ?effort,
    },
  });

  String rebindSeatRecord(String seatId, Map<String, Object?> patch) => put({
    'by': 'you',
    'seatRebind': {'seat': seatId, ...patch},
  });

  String removeSeatRecord(String seatId) => put({'by': 'you', 'seatRemove': seatId});

  String say(String by, String text, {List<String> to = const []}) => put({'by': by, 'say': text, 'to': to});

  void add(
    String id,
    String title, {
    String? details,
    List<String> steps = const [],
    List<String> needs = const [],
    String? forSeat,
  }) => _rev[id] = put({
    'by': 'claude',
    'add': {
      'id': id,
      'title': title,
      'details': ?details,
      if (steps.isNotEmpty) 'steps': steps,
      if (needs.isNotEmpty) 'needs': needs,
      'for': ?forSeat,
    },
  });

  void change(String by, String id, Map<String, Object?> change) =>
      _rev[id] = put({'by': by, 'task': id, 'on': _rev[id], 'change': change});

  void take(String by, String id) => change(by, id, {'state': 'doing', 'who': by});
  void ask(String by, String id, String question, [List<String> options = const []]) =>
      change(by, id, {'state': 'need', 'question': question, 'options': options});
  void finish(String by, String id, String result) => change(by, id, {'state': 'done', 'result': result});
}

class TestWatch implements HiveWatch {
  TestWatch({this.view = HiveHostView.empty});

  @override
  final HiveHostView view;
  final asked = <List<Object?>>[];
  final openCalls = <Map<String, Object?>>[];
  final inviteCalls = <({String room, List<RoomMemberSpec> members})>[];
  final configCalls = <Map<String, Object?>>[];
  Object? failure;

  Future<void> _take(List<Object?> call) async {
    if (failure case final error?) throw error;
    asked.add(call);
  }

  @override
  Future<String> openRoom({
    required String text,
    List<String> agents = const [],
    List<RoomMemberSpec>? members,
    String? title,
    String? cwd,
    Map<String, String> folders = const {},
    Map<String, String> modes = const {},
    bool each = false,
    List<String> first = const [],
  }) async {
    await _take(['open', text, members != null ? [for (final m in members) m.agent] : agents, title, cwd]);
    openCalls.add({
      'text': text,
      'agents': agents,
      'members': members,
      'title': title,
      'cwd': cwd,
      'folders': folders,
      'modes': modes,
      'each': each,
      'first': first,
    });
    return 'r9';
  }

  @override
  Future<List<RoomSeat>> addSeat(String room, List<RoomMemberSpec> members) async {
    await _take(['addSeat', room, members]);
    inviteCalls.add((room: room, members: members));
    return [
      for (var i = 0; i < members.length; i++)
        (
          id: '${members[i].agent.split('@').first}-${i + 2}',
          agent: members[i].agent.split('@').first,
          node: members[i].agent.contains('@') ? members[i].agent.split('@').last : 'pc',
          label: members[i].agent.split('@').first,
          name: members[i].name ?? '',
          cwd: members[i].cwd,
          mode: members[i].mode,
          model: members[i].model,
          effort: members[i].effort,
        ),
    ];
  }

  @override
  Future<void> removeSeat(String room, String seat) => _take(['removeSeat', room, seat]);

  @override
  Future<HiveSeatConfigResult> configureSeat(
    String room,
    String seat, {
    String? name,
    bool clearName = false,
    String? model,
    bool clearModel = false,
    String? effort,
    bool clearEffort = false,
    String? cwd,
    bool clearCwd = false,
    String? mode,
    bool clearMode = false,
    String? agent,
    String? session,
    bool? reset,
  }) async {
    final call = <String, Object?>{
      'room': room,
      'seat': seat,
      'name': name,
      'clearName': clearName,
      'model': model,
      'clearModel': clearModel,
      'effort': effort,
      'clearEffort': clearEffort,
      'cwd': cwd,
      'clearCwd': clearCwd,
      'mode': mode,
      'clearMode': clearMode,
      'agent': agent,
      'session': session,
      'reset': reset,
    };
    await _take(['configureSeat', room, seat, call]);
    configCalls.add(call);
    return (
      seat: (
        id: seat,
        agent: agent ?? seat.split('-').first,
        node: 'pc',
        label: agent ?? seat.split('-').first,
        name: clearName ? '' : (name ?? ''),
        cwd: clearCwd ? null : cwd,
        mode: clearMode ? null : mode,
        model: clearModel ? null : model,
        effort: clearEffort ? null : effort,
      ),
      reset: reset == true || clearCwd || cwd != null,
    );
  }

  @override
  Future<void> addTask(String room, String title, {String? to}) => _take(['addTask', room, title, to]);

  @override
  Future<void> assign(String room, String task, String to) => _take(['assign', room, task, to]);

  @override
  Future<void> deleteRoom(String room) => _take(['deleteRoom', room]);

  @override
  Future<void> say(String room, String text, {String? to, List<HiveAttachment> attachments = const []}) =>
      _take(['say', room, text, to]);
  @override
  Future<void> answer(String room, String task, String text) => _take(['answer', room, task, text]);
  @override
  Future<void> stopRoom(String room) => _take(['stop', room]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

HiveSession testSession(
  String key, {
  String? room,
  String? seat,
  String cwd = '/work/app',
  bool busy = false,
  bool waiting = false,
  HiveDoing? doing,
  List<HiveAsk> asks = const [],
  String? mode,
  String? model,
  String? effort,
  bool syntheticBypass = false,
}) => (
  key: key,
  agent: key.split('/').first,
  label: key,
  title: null,
  cwd: cwd,
  busy: busy,
  waiting: waiting,
  room: room,
  seat: seat ?? (room == null ? null : key.split('/').first),
  doing: doing,
  still: null,
  asks: asks,
  mode: mode,
  model: model,
  effort: effort,
  syntheticBypass: syntheticBypass,
);

HiveSource testDevice(
  HostRef host,
  String name,
  List<String> agents, {
  HiveWatch? watch,
  bool direct = true,
  String? viewId,
  List<TestRoom> rooms = const [],
  List<HiveSession> sessions = const [],
}) => HiveSource(
  host: host,
  name: name,
  phone: host.isLocal,
  direct: direct,
  watch: watch,
  view: HiveHostView(
    id: viewId ?? host.id,
    name: name,
    agents: [for (final id in agents) (id: id, label: id)],
    sessions: sessions,
    rooms: {for (final room in rooms) room.id: room.log},
    talk: const [],
  ),
);

class _Sources extends Notifier<List<HiveSource>> {
  @override
  List<HiveSource> build() => const [];
  void set(List<HiveSource> sources) => state = sources;
}

final _sources = NotifierProvider<_Sources, List<HiveSource>>(_Sources.new);

class _Host extends ActiveHostController {
  @override
  HostRef build() => testPc;
}

class TestWords implements CompanionMemoryTransport {
  String? reply;
  Future<void> Function()? beforeReply;
  final systems = <String>[];
  final inputs = <String>[];

  @override
  String get provider => 'test';
  @override
  String get model => 'test';
  @override
  bool get configured => reply != null;

  @override
  Future<CompanionAuxiliaryReply> call({
    required String requestId,
    String? reservedModel,
    required String category,
    required String system,
    required String input,
    required int maxTokens,
    required Future<void> cancelled,
    required void Function() onDispatchUncertain,
    required void Function() onSent,
    required void Function(Map<String, Object?>) onUsage,
  }) async {
    systems.add(system);
    inputs.add(input);
    if (beforeReply case final hook?) await hook();
    return CompanionAuxiliaryReply(text: reply!, terminal: 'complete', complete: true);
  }
}

class TestRoomUi implements CompanionAgentRoomUi, CompanionInitiativeRoom, CompanionTellingUi {
  final told = <CompanionTelling>[];
  Future<void> Function()? beforeTell;
  bool free = true;

  @override
  bool get canTell => free;
  @override
  Future<bool> tell(CompanionTelling telling) async {
    if (beforeTell case final hook?) await hook();
    told.add(telling);
    return true;
  }

  @override
  bool mounted = true;
  @override
  bool get stageReady => false;
  @override
  String get forgottenNotice => '';
  @override
  CompanionInitiativeRoom get initiativeRoom => this;
  @override
  CompanionInitiativeView get initiativeView => const CompanionInitiativeView(
    visible: true,
    resumed: true,
    blocked: false,
    enabled: true,
    accessible: false,
    contextKey: 'test',
  );
  @override
  bool get hasInvitation => false;
  @override
  String? get lastShownFollowupId => null;
  @override
  CompanionAgentTaskUi tasks({required bool Function() isCurrent}) => _NoTasks(isCurrent);
  @override
  Future<void> greet(DateTime? lastVisit, bool Function() isCurrent) async {}
  @override
  bool presentFollowup(CompanionInitiativeDisplay display, String line) => false;
  @override
  bool canPresent(CompanionInitiativeTicket ticket) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _NoTasks implements CompanionAgentTaskUi {
  _NoTasks(this._current);
  final bool Function() _current;
  @override
  bool get isCurrent => _current();
  @override
  bool get mapIsCurrent => _current();
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Her, with a room of hers open and a hive behind her. [replies] are her light model's.
class TestCompanion {
  TestCompanion._(this.container, this.ui, this.residentUi, this.words, this.requests, this._close);

  final ProviderContainer container;
  final TestRoomUi ui;
  final TestRoomUi? residentUi;
  final TestWords words;
  final List<String> requests;
  final Future<void> Function() _close;
  static DateTime now = testMorning;

  CompanionAgentAttachment? _attachment;
  CompanionAgentAttachment get attachment => _attachment!;
  CompanionAgentResident? resident;
  CompanionHive get hive => container.read(companionHiveProvider.notifier);
  CompanionHiveState get state => container.read(companionHiveProvider);
  void devices(List<HiveSource> sources) => container.read(_sources.notifier).set(sources);
  Future<void> close() => _close();

  /// Two looks a moment apart: the first only reads what is there.
  Future<void> look() async {
    await hive.check();
    now = now.add(const Duration(seconds: 2));
    await hive.check();
    await Future<void>.delayed(const Duration(milliseconds: 60));
  }

  static Future<TestCompanion> open({
    List<http.Response> replies = const [],
    bool attachWindow = true,
    bool retainResident = false,
  }) async {
    final root = await Directory.systemTemp.createTemp('companion-hive-');
    final memory = CompanionMemoryOwner(
      CompanionMemoryStore(sqlite3.openInMemory(), nowMilliseconds: () => DateTime.now().millisecondsSinceEpoch),
      CompanionLocal.at(root),
      nowMilliseconds: () => DateTime.now().millisecondsSinceEpoch,
    );
    final ui = TestRoomUi(), residentUi = retainResident ? TestRoomUi() : null, words = TestWords(), requests = <String>[];
    final container = ProviderContainer(
      overrides: [
        _overridden,
        activeHostProvider.overrideWith(_Host.new),
        companionMemoryOwnerProvider(root.absolute.path).overrideWith((ref) => memory),
        companionHiveNowProvider.overrideWithValue(() => now),
        companionSocialRouteProvider.overrideWithValue(() async => words),
        activeConnectionProvider.overrideWithValue(
          AsyncData(HostConnection(client: DshClient(DshConnection(Uri.parse('http://127.0.0.1:9'))), isLocal: false)),
        ),
        companionAgentProvider.overrideWith((ref) {
          final agent = CompanionAgent(
            ref: ref,
            memoryTransport: () => CompanionLightMemoryTransport(mind: const CompanionMind.deepseek()),
            host: () => null,
            mind: () => const CompanionMind.deepseek(apiKey: 'test-key'),
            client: () => MockClient((request) async {
              requests.add(request.body);
              return requests.length > replies.length ? http.Response('', 503) : replies[requests.length - 1];
            }),
          );
          ref.onDispose(agent.dispose);
          return agent;
        }),
      ],
    );
    final keep = container.listen(companionAgentProvider, (_, _) {});
    var closed = false;
    late final TestCompanion her;
    Future<void> close() async {
      if (closed) return;
      closed = true;
      her._attachment?.detach();
      her.resident?.close();
      keep.close();
      container.dispose();
      memory.dispose();
      await root.delete(recursive: true);
    }

    her = TestCompanion._(container, ui, residentUi, words, requests, close);
    addTearDown(close);
    await container.read(companionModeProvider.notifier).choose(CompanionMode.light);
    container.read(companionInitiativeEnabledProvider);
    final agent = container.read(companionAgentProvider);
    if (retainResident) {
      her.resident = agent.retainAlwaysOn(
        root: Future.value(root),
        character: const CompanionCharacter(name: '小鲸'),
        moves: const CompanionMoves(),
        sourceKey: null,
        ui: residentUi!,
        mapHandoff: CompanionMapHandoff(container.read(companionMapsProvider)),
      );
    }
    if (attachWindow) {
      her._attachment = agent.attach(
        root: Future.value(root),
        character: const CompanionCharacter(name: '小鲸'),
        moves: const CompanionMoves(),
        ui: ui,
        mapHandoff: CompanionMapHandoff(container.read(companionMapsProvider)),
      );
      await her._attachment!.openMemory();
    }
    return her;
  }

  static final _overridden = hiveSourcesProvider.overrideWith((ref) => ref.watch(_sources));
}

/// Waits for what happens by itself (a check comes a moment after each change).
Future<void> until(bool Function() done) async {
  for (var i = 0; i < 600 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}
