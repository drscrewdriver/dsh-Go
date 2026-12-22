// Unit & integration tests for Companion process visibility state:
// - Persisted companionShowProcessProvider (default false, SharedPreferences reload, toggle, early-write race guard)
// - CompanionLiveThinking & CompanionLightThinking immutable value semantics
// - Light Mode streaming thinking_delta & OpenAI reasoning_content capture, multi-step tool handoff,
//   error & stop() finalization, zero leakage into spoken reply/SQLite, and Attachment lifecycle clearing
// - Full Mode liveThinking from streaming AssistantChatItem.reasoning with stable startedAt per item ID
//   and clean clearing on stream end, turn completion, and stop().
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/companion/companion_agent.dart';
import 'package:dsh_app/companion/companion_light.dart';
import 'package:dsh_app/companion/companion_local.dart';
import 'package:dsh_app/companion/companion_maps.dart';
import 'package:dsh_app/companion/companion_memory.dart';
import 'package:dsh_app/companion/companion_memory_worker.dart' show CompanionLightMemoryTransport;
import 'package:dsh_app/companion/companion_moves.dart';
import 'package:dsh_app/companion/companion_pack.dart';
import 'package:dsh_app/companion/companion_state.dart';
import 'package:dsh_app/state/companion_agent_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import '../support/companion_session_peer.dart';
import 'companion_hive_support.dart';

List<int> _sseEvent(Map<String, Object?> event) =>
    utf8.encode('event: ${event['type']}\ndata: ${jsonEncode(event)}\n\n');

List<int> _openAiChunk(Map<String, Object?> delta, {String? finishReason}) => utf8.encode(
  'data: ${jsonEncode({
    'id': 'chatcmpl-1',
    'object': 'chat.completion.chunk',
    'choices': [
      {'index': 0, 'delta': delta, 'finish_reason': finishReason},
    ],
  })}\n\n',
);

CompanionMemoryOwner _memory() => CompanionMemoryOwner(
  CompanionMemoryStore(sqlite3.openInMemory(), nowMilliseconds: () => 1795309200000),
  CompanionLocal.at(Directory('/unused-companion-process-state-test')),
  nowMilliseconds: () => 1795309200000,
);

MemoryRow _source(CompanionMemoryOwner memory, String id, String text) => memory.store.submitMessage(
  id: id,
  sessionId: memory.store.lightSessionId,
  text: text,
  saidAtUtc: 1795309200000,
  offsetMinutes: 480,
);

class _LocalHost extends ActiveHostController {
  @override
  HostRef build() => HostRef.local;
}

class _FixedCompanionSessions extends CompanionSessions {
  final CompanionBinding _binding = const CompanionBinding('full-thinking-session');

  @override
  Map<String, CompanionBinding> build() => const {};

  @override
  CompanionBinding? ofCharacter(HostRef host, String? sourceKey) => _binding;

  @override
  Future<CompanionBinding> ensureForCharacter(
    String? sourceKey, {
    String? memoryArchiveId,
    int? memoryControlRevision,
    int? memoryHistoryAfterSeq,
    String? replaceSessionId,
    String? requireSessionId,
  }) async => _binding;
}

class _NoopFullConnection extends DshConnection {
  _NoopFullConnection() : super(Uri.parse('http://127.0.0.1:9'));

  @override
  Future<DshHttpResponse> get(
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration? timeout,
    bool followRedirects = true,
    int? maxResponseBytes,
  }) async => DshHttpResponse(404, 'application/json', Uint8List.fromList(utf8.encode('{}')));

  @override
  Future<DshHttpResponse> postJson(String path, Object? body, {Duration? timeout}) async =>
      DshHttpResponse(404, 'application/json', Uint8List.fromList(utf8.encode('{}')));

  @override
  Future<DshHttpStreamResponse> postJsonStream(
    String path,
    Object? body, {
    required DshHttpAbort abort,
    Duration? headerTimeout,
    Duration? idleTimeout = const Duration(seconds: 20),
  }) async => DshHttpStreamResponse(
    404,
    'application/json',
    Stream<Uint8List>.value(Uint8List.fromList(utf8.encode('{}'))),
    () async {},
  );
}

class _FullReasoningPeer extends CompanionSessionPeer {
  _FullReasoningPeer(super.connection, {required this.onPrompt});

  final Future<void> Function(_FullReasoningPeer peer, String sessionId, String text, String requestId, int turn)
  onPrompt;
  final _controllers = <String, List<StreamController<DshEvent>>>{};
  int _revision = 0;

  @override
  Stream<DshEvent> watch(String sessionId, {WatchOptions options = const WatchOptions()}) {
    final controller = StreamController<DshEvent>();
    _controllers.putIfAbsent(sessionId, () => []).add(controller);
    controller.onListen = () {
      controller.add(
        parseFollowFrame(sessionId, {
          'type': 'snapshot',
          'cursor': (records[sessionId]?.length ?? 0) - 1,
          'records': [for (final event in records[sessionId] ?? const []) {'event': event}],
          'hasMore': false,
          'assistantStream': {'revision': 0},
        }),
      );
    };
    return controller.stream;
  }

  @override
  void journal(String sessionId, String type, Map<String, Object?> data) {
    final log = records.putIfAbsent(sessionId, () => []);
    final entry = <String, Object?>{
      'type': type,
      'seq': log.length,
      'time': 1795260000123 + log.length,
      'data': data,
    };
    log.add(entry);
    for (final watch in _controllers[sessionId] ?? const <StreamController<DshEvent>>[]) {
      watch.add(parseFollowFrame(sessionId, {'type': 'event', 'event': entry}));
    }
  }

  void emitStreamFrame(String sessionId, String attemptId, Map<String, Object?> frame) {
    final data = {
      'type': 'assistant-stream',
      'frame': {'attemptId': attemptId, 'revision': ++_revision, ...frame},
    };
    for (final watch in _controllers[sessionId] ?? const <StreamController<DshEvent>>[]) {
      watch.add(parseFollowFrame(sessionId, data));
    }
  }

  @override
  Future<String> prompt(
    String sessionId,
    String text, {
    List<PromptImage> images = const [],
    List<String> fileReceiptIds = const [],
    String? requestId,
    PromptMode mode = PromptMode.queue,
    String? timeZone,
  }) async {
    final id = requestId!;
    final turn = ++serial;
    prompts.add((session: sessionId, text: text, requestId: id));
    if (!firstPrompt.isCompleted) firstPrompt.complete();
    unawaited(onPrompt(this, sessionId, text, id, turn));
    return id;
  }

  @override
  Future<void> closeAll() async {
    for (final list in _controllers.values) {
      for (final watch in list) {
        await watch.close();
      }
    }
    await super.closeAll();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('companionShowProcessProvider and thinking data models', () {
    test('defaults to false, persists under companion.show_process across reload, and toggles cleanly', () async {
      final container1 = ProviderContainer();
      addTearDown(container1.dispose);
      final notifier1 = container1.read(companionShowProcessProvider.notifier);
      await notifier1.ready;
      expect(container1.read(companionShowProcessProvider), isFalse);

      await notifier1.set(true);
      expect(container1.read(companionShowProcessProvider), isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('companion.show_process'), isTrue);

      final container2 = ProviderContainer();
      addTearDown(container2.dispose);
      final notifier2 = container2.read(companionShowProcessProvider.notifier);
      await notifier2.ready;
      expect(container2.read(companionShowProcessProvider), isTrue);

      await notifier2.toggle();
      expect(container2.read(companionShowProcessProvider), isFalse);
      expect(prefs.getBool('companion.show_process'), isFalse);

      final container3 = ProviderContainer();
      addTearDown(container3.dispose);
      await container3.read(companionShowProcessProvider.notifier).ready;
      expect(container3.read(companionShowProcessProvider), isFalse);
    });

    test('explicit set() before ready completes is not clobbered by initial SharedPreferences load', () async {
      SharedPreferences.setMockInitialValues({'companion.show_process': false});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(companionShowProcessProvider.notifier);
      await notifier.set(true);
      await notifier.ready;
      expect(container.read(companionShowProcessProvider), isTrue);
    });

    test('CompanionLiveThinking and CompanionLightThinking value equality, hashCode, copyWith, and duration', () {
      final t0 = DateTime.utc(2026, 12, 21, 10, 0, 0);
      final t1 = t0.add(const Duration(milliseconds: 1450));

      final liveA = CompanionLiveThinking(text: '先查一下', startedAt: t0);
      final liveB = CompanionLiveThinking(text: '先查一下', startedAt: t0);
      final liveC = CompanionLiveThinking(text: '先查一下再确认', startedAt: t0);
      expect(liveA, equals(liveB));
      expect(liveA.hashCode, equals(liveB.hashCode));
      expect(liveA, isNot(equals(liveC)));

      final active = CompanionLightThinking(id: 't-1', text: '思考中', streaming: true, startedAt: t0);
      expect(active.duration, isNull);
      final finished = active.copyWith(text: '思考完成', streaming: false, finishedAt: t1);
      final finishedCopy = CompanionLightThinking(
        id: 't-1',
        text: '思考完成',
        streaming: false,
        startedAt: t0,
        finishedAt: t1,
      );
      expect(finished, equals(finishedCopy));
      expect(finished.hashCode, equals(finishedCopy.hashCode));
      expect(finished, isNot(equals(active)));
      expect(finished.duration, const Duration(milliseconds: 1450));
    });
  });

  group('Light Mode thinking capture', () {
    test('streams thinking_delta into liveThinking and lightThinkingsBySource without leaking into spoken text', () async {
      final memory = _memory();
      addTearDown(memory.dispose);
      final stream = StreamController<List<int>>();
      final requestStarted = Completer<void>();
      final agent = CompanionAgent(
        mind: () => const CompanionMind.deepseek(apiKey: 'synthetic'),
        client: () => MockClient.streaming((request, body) async {
          await body.drain<void>();
          if (!requestStarted.isCompleted) requestStarted.complete();
          return http.StreamedResponse(stream.stream, 200);
        }),
      );
      addTearDown(agent.dispose);

      final source = _source(memory, 'light-u1', '明天有什么安排？');
      final turn = agent.say(
        memory: memory,
        source: source,
        system: 'test',
        tools: const [],
        isCurrent: () => true,
      );
      await requestStarted.future.timeout(const Duration(seconds: 5));

      stream.add(
        _sseEvent({
          'type': 'content_block_start',
          'index': 0,
          'content_block': {'type': 'thinking', 'thinking': ''},
        }),
      );
      stream.add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'thinking_delta', 'thinking': '先翻一下日程，'},
        }),
      );
      await until(() => agent.liveThinking?.text == '先翻一下日程，');

      final firstStartedAt = agent.liveThinking!.startedAt;
      expect(agent.text, isEmpty);
      expect(agent.lightThinkings, hasLength(1));
      expect(agent.lightThinkings.single.streaming, isTrue);
      expect(agent.lightThinkings.single.finishedAt, isNull);
      expect(agent.lightThinkingsBySource['light-u1'], equals(agent.lightThinkings));

      await Future<void>.delayed(const Duration(milliseconds: 15));
      stream.add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'thinking_delta', 'thinking': '确认下午三点有会。'},
        }),
      );
      await until(() => agent.liveThinking?.text == '先翻一下日程，确认下午三点有会。');
      expect(agent.liveThinking!.startedAt, equals(firstStartedAt));
      expect(agent.text, isEmpty);

      stream.add(_sseEvent({'type': 'content_block_stop', 'index': 0}));
      stream.add(
        _sseEvent({
          'type': 'content_block_start',
          'index': 1,
          'content_block': {'type': 'text', 'text': ''},
        }),
      );
      stream.add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 1,
          'delta': {'type': 'text_delta', 'text': '明天下午三点有个会。'},
        }),
      );
      await until(() => agent.text == '明天下午三点有个会。');
      expect(agent.liveThinking, isNull);
      expect(agent.lightThinkings.single.streaming, isFalse);
      expect(agent.lightThinkings.single.finishedAt, isNotNull);

      stream.add(
        _sseEvent({
          'type': 'message_delta',
          'delta': {'stop_reason': 'end_turn'},
          'usage': {'output_tokens': 10},
        }),
      );
      stream.add(_sseEvent({'type': 'message_stop'}));
      await stream.close();
      await turn.timeout(const Duration(seconds: 5));

      expect(agent.running, isFalse);
      expect(agent.error, isNull);
      expect(agent.liveThinking, isNull);
      expect(agent.text, '明天下午三点有个会。');
      expect(agent.lightThinkings, hasLength(1));
      final entry = agent.lightThinkings.single;
      expect(entry.text, '先翻一下日程，确认下午三点有会。');
      expect(entry.streaming, isFalse);
      expect(entry.startedAt, firstStartedAt);
      expect(entry.finishedAt, isNotNull);
      expect(entry.duration, isNotNull);
      expect(agent.lightThinkingsBySource['light-u1'], equals([entry]));

      // Persisted assistant transcript must contain only spoken text, never thinking.
      final savedAssistant = memory.store
          .messages()
          .where((row) => row['role'] == 'assistant')
          .map((row) => row['text']! as String)
          .toList();
      expect(savedAssistant, ['明天下午三点有个会。']);
    });

    test('captures OpenAI reasoning_content deltas cleanly without leaking into spoken text', () async {
      final memory = _memory();
      addTearDown(memory.dispose);
      final stream = StreamController<List<int>>();
      final started = Completer<void>();
      final openAiMind = const CompanionMind(
        provider: 'custom-openai',
        service: 'Custom',
        label: 'reasoner',
        api: ProviderApi.openaiCompletions,
        baseUrl: 'https://example.invalid/v1',
        model: 'reasoner',
        apiKey: 'synthetic',
      );
      final agent = CompanionAgent(
        mind: () => openAiMind,
        client: () => MockClient.streaming((request, body) async {
          await body.drain<void>();
          if (!started.isCompleted) started.complete();
          return http.StreamedResponse(stream.stream, 200);
        }),
      );
      addTearDown(agent.dispose);

      final source = _source(memory, 'openai-u1', '分析一下');
      final turn = agent.say(
        memory: memory,
        source: source,
        system: 'test',
        tools: const [],
        isCurrent: () => true,
      );
      await started.future.timeout(const Duration(seconds: 5));

      stream.add(_openAiChunk({'role': 'assistant', 'reasoning_content': '先拆解问题，'}));
      await until(() => agent.liveThinking?.text == '先拆解问题，');
      expect(agent.text, isEmpty);

      stream.add(_openAiChunk({'reasoning_content': '再给结论。'}));
      await until(() => agent.liveThinking?.text == '先拆解问题，再给结论。');

      stream.add(_openAiChunk({'content': '结论很明确。'}, finishReason: 'stop'));
      stream.add(utf8.encode('data: [DONE]\n\n'));
      await stream.close();
      await turn.timeout(const Duration(seconds: 5));

      expect(agent.text, '结论很明确。');
      expect(agent.liveThinking, isNull);
      expect(agent.lightThinkings.single.text, '先拆解问题，再给结论。');
      expect(agent.lightThinkings.single.streaming, isFalse);
      expect(agent.lightThinkings.single.finishedAt, isNotNull);
    });

    test('finalizes thinking cleanly across tool handoff and captures a second thinking step', () async {
      final memory = _memory();
      addTearDown(memory.dispose);
      final round1 = StreamController<List<int>>();
      final round2 = StreamController<List<int>>();
      final round1Started = Completer<void>();
      final round2Started = Completer<void>();
      final toolEntered = Completer<void>();
      final releaseTool = Completer<CompanionAgentToolResult>();
      var roundCount = 0;

      final agent = CompanionAgent(
        mind: () => const CompanionMind.deepseek(apiKey: 'synthetic'),
        client: () => MockClient.streaming((request, body) async {
          await body.drain<void>();
          roundCount++;
          if (roundCount == 1) {
            round1Started.complete();
            return http.StreamedResponse(round1.stream, 200);
          }
          round2Started.complete();
          return http.StreamedResponse(round2.stream, 200);
        }),
      );
      addTearDown(agent.dispose);

      const sampleTool = CompanionAgentTool(
        name: 'check_weather',
        description: 'Check weather.',
        inputSchema: {'type': 'object', 'properties': <String, Object?>{}},
      );
      final source = _source(memory, 'tool-u1', '查天气');
      final turn = agent.say(
        memory: memory,
        source: source,
        system: 'test',
        tools: [
          (
            definition: sampleTool,
            execute: (_) {
              toolEntered.complete();
              return releaseTool.future;
            },
          ),
        ],
        isCurrent: () => true,
      );

      await round1Started.future.timeout(const Duration(seconds: 5));
      round1.add(
        _sseEvent({
          'type': 'content_block_start',
          'index': 0,
          'content_block': {'type': 'thinking', 'thinking': ''},
        }),
      );
      round1.add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'thinking_delta', 'thinking': '需要调用天气工具。'},
        }),
      );
      await until(() => agent.liveThinking?.text == '需要调用天气工具。');

      round1.add(_sseEvent({'type': 'content_block_stop', 'index': 0}));
      round1.add(
        _sseEvent({
          'type': 'content_block_start',
          'index': 1,
          'content_block': {'type': 'tool_use', 'id': 'call-w1', 'name': 'check_weather', 'input': <String, Object?>{}},
        }),
      );
      round1.add(_sseEvent({'type': 'content_block_stop', 'index': 1}));
      round1.add(
        _sseEvent({
          'type': 'message_delta',
          'delta': {'stop_reason': 'tool_use'},
          'usage': {'output_tokens': 5},
        }),
      );
      round1.add(_sseEvent({'type': 'message_stop'}));
      await round1.close();

      await toolEntered.future.timeout(const Duration(seconds: 5));
      // During tool execution, liveThinking is cleared and step 1 thinking is finalized.
      expect(agent.liveTool?.name, 'check_weather');
      expect(agent.liveThinking, isNull);
      expect(agent.lightThinkings, hasLength(1));
      expect(agent.lightThinkings.first.streaming, isFalse);
      expect(agent.lightThinkings.first.finishedAt, isNotNull);

      releaseTool.complete(const CompanionAgentToolResult(content: '{"temp":22}'));
      await round2Started.future.timeout(const Duration(seconds: 5));

      round2.add(
        _sseEvent({
          'type': 'content_block_start',
          'index': 0,
          'content_block': {'type': 'thinking', 'thinking': ''},
        }),
      );
      round2.add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'thinking_delta', 'thinking': '22度很舒服。'},
        }),
      );
      await until(() => agent.liveThinking?.text == '22度很舒服。');
      expect(agent.lightThinkings, hasLength(2));
      expect(agent.lightThinkings[0].streaming, isFalse);
      expect(agent.lightThinkings[1].streaming, isTrue);

      round2.add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 1,
          'delta': {'type': 'text_delta', 'text': '现在 22 度，挺舒服的。'},
        }),
      );
      round2.add(
        _sseEvent({
          'type': 'message_delta',
          'delta': {'stop_reason': 'end_turn'},
          'usage': {'output_tokens': 8},
        }),
      );
      round2.add(_sseEvent({'type': 'message_stop'}));
      await round2.close();
      await turn.timeout(const Duration(seconds: 5));

      expect(agent.liveThinking, isNull);
      expect(agent.liveTool, isNull);
      expect(agent.text, '现在 22 度，挺舒服的。');
      expect(agent.lightThinkings, hasLength(2));
      expect(agent.lightThinkings.every((t) => !t.streaming && t.finishedAt != null), isTrue);
      expect(agent.lightThinkings[0].id, isNot(agent.lightThinkings[1].id));
      expect(agent.lightThinkingsBySource['tool-u1'], equals(agent.lightThinkings));
    });

    test('finalizes active thinking and clears liveThinking on stream error', () async {
      final memory = _memory();
      addTearDown(memory.dispose);
      final stream = StreamController<List<int>>();
      final started = Completer<void>();
      final agent = CompanionAgent(
        mind: () => const CompanionMind.deepseek(apiKey: 'synthetic'),
        client: () => MockClient.streaming((request, body) async {
          await body.drain<void>();
          if (!started.isCompleted) started.complete();
          return http.StreamedResponse(stream.stream, 200);
        }),
      );
      addTearDown(agent.dispose);

      final source = _source(memory, 'err-u1', '试试断网');
      final turn = agent.say(
        memory: memory,
        source: source,
        system: 'test',
        tools: const [],
        isCurrent: () => true,
      );
      await started.future.timeout(const Duration(seconds: 5));

      stream.add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'thinking_delta', 'thinking': '想到一半突然断开'},
        }),
      );
      await until(() => agent.liveThinking?.text == '想到一半突然断开');

      // Closing before message_stop triggers CompanionLightFailure.network.
      await stream.close();
      await turn.timeout(const Duration(seconds: 5));

      expect(agent.running, isFalse);
      expect(agent.error, isNotNull);
      expect(agent.liveThinking, isNull);
      expect(agent.text, isEmpty);
      expect(agent.lightThinkings, hasLength(1));
      expect(agent.lightThinkings.single.text, '想到一半突然断开');
      expect(agent.lightThinkings.single.streaming, isFalse);
      expect(agent.lightThinkings.single.finishedAt, isNotNull);
      expect(agent.lightThinkingsBySource['err-u1']!.single.streaming, isFalse);
    });

    test('stop() immediately finalizes active thinking, clears liveThinking, and ignores late deltas', () async {
      final memory = _memory();
      addTearDown(memory.dispose);
      final stream = StreamController<List<int>>();
      final started = Completer<void>();
      final agent = CompanionAgent(
        mind: () => const CompanionMind.deepseek(apiKey: 'synthetic'),
        client: () => MockClient.streaming((request, body) async {
          await body.drain<void>();
          if (!started.isCompleted) started.complete();
          return http.StreamedResponse(stream.stream, 200);
        }),
      );
      addTearDown(agent.dispose);

      final source = _source(memory, 'stop-u1', '停下来');
      final turn = agent.say(
        memory: memory,
        source: source,
        system: 'test',
        tools: const [],
        isCurrent: () => true,
      );
      await started.future.timeout(const Duration(seconds: 5));

      stream.add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'thinking_delta', 'thinking': '思考被打断前'},
        }),
      );
      await until(() => agent.liveThinking?.text == '思考被打断前');
      expect(agent.lightThinkings.single.streaming, isTrue);

      agent.stop();
      expect(agent.running, isFalse);
      expect(agent.liveThinking, isNull);
      expect(agent.lightThinkings.single.streaming, isFalse);
      expect(agent.lightThinkings.single.finishedAt, isNotNull);
      expect(agent.lightThinkingsBySource['stop-u1']!.single.streaming, isFalse);

      // Even if a late frame arrives before transport teardown completes, nothing re-opens streaming.
      if (!stream.isClosed) {
        stream.add(
          _sseEvent({
            'type': 'content_block_delta',
            'index': 0,
            'delta': {'type': 'thinking_delta', 'thinking': '不应写入的尾巴'},
          }),
        );
        await stream.close();
      }
      await turn.timeout(const Duration(seconds: 5));

      expect(agent.liveThinking, isNull);
      expect(agent.lightThinkings.single.text, '思考被打断前');
      expect(agent.lightThinkings.single.streaming, isFalse);
    });

    test('stop(discard: true) clears run.lightThinkings and lightThinkingsBySource without leaking', () async {
      final memory = _memory();
      addTearDown(memory.dispose);
      final stream = StreamController<List<int>>();
      final started = Completer<void>();
      final agent = CompanionAgent(
        mind: () => const CompanionMind.deepseek(apiKey: 'synthetic'),
        client: () => MockClient.streaming((request, body) async {
          await body.drain<void>();
          if (!started.isCompleted) started.complete();
          return http.StreamedResponse(stream.stream, 200);
        }),
      );
      addTearDown(agent.dispose);

      final source = _source(memory, 'discard-u1', '丢弃这次思考');
      final turn = agent.say(
        memory: memory,
        source: source,
        system: 'test',
        tools: const [],
        isCurrent: () => true,
      );
      await started.future.timeout(const Duration(seconds: 5));

      stream.add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'thinking_delta', 'thinking': '即将被丢弃的思考'},
        }),
      );
      await until(() => agent.liveThinking?.text == '即将被丢弃的思考');
      expect(agent.lightThinkings, hasLength(1));
      expect(agent.lightThinkingsBySource['discard-u1'], hasLength(1));

      agent.stop(discard: true);
      expect(agent.running, isFalse);
      expect(agent.liveThinking, isNull);
      expect(agent.lightThinkings, isEmpty);
      expect(agent.lightThinkingsBySource, isEmpty);

      // Late frames arriving before transport teardown must not repopulate discarded thinking.
      stream.add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'thinking_delta', 'thinking': '不应该泄漏的尾巴'},
        }),
      );
      await stream.close();
      await turn.timeout(const Duration(seconds: 5));

      expect(agent.liveThinking, isNull);
      expect(agent.lightThinkings, isEmpty);
      expect(agent.lightThinkingsBySource, isEmpty);

      // Also verify CompanionAgentAttachment.stop(discard: true) clears active thinking after text began streaming.
      final root = await Directory.systemTemp.createTemp('companion-thinking-discard-');
      final visitMemory = CompanionMemoryOwner(
        CompanionMemoryStore(sqlite3.openInMemory(), nowMilliseconds: () => 1795309200000),
        CompanionLocal.at(root),
        nowMilliseconds: () => 1795309200000,
      );
      final attachStream = StreamController<List<int>>();
      final attachStarted = Completer<void>();
      final container = ProviderContainer(
        overrides: [
          activeHostProvider.overrideWith(_LocalHost.new),
          activeConnectionProvider.overrideWithValue(const AsyncData(null)),
          companionMemoryOwnerProvider(root.absolute.path).overrideWith((ref) => visitMemory),
          companionAgentProvider.overrideWith((ref) {
            final a = CompanionAgent(
              ref: ref,
              memoryTransport: () => CompanionLightMemoryTransport(mind: const CompanionMind.deepseek()),
              host: () => null,
              mind: () => const CompanionMind.deepseek(apiKey: 'test-key'),
              client: () => MockClient.streaming((request, body) async {
                await body.drain<void>();
                if (!attachStarted.isCompleted) attachStarted.complete();
                return http.StreamedResponse(attachStream.stream, 200);
              }),
            );
            ref.onDispose(a.dispose);
            return a;
          }),
        ],
      );
      final keep = container.listen(companionAgentProvider, (_, _) {});
      final visitAgent = container.read(companionAgentProvider);
      await container.read(companionModeProvider.notifier).choose(CompanionMode.light);
      final attachment = visitAgent.attach(
        root: Future.value(root),
        character: const CompanionCharacter(name: '小鲸'),
        moves: const CompanionMoves(),
        ui: TestRoomUi(),
        mapHandoff: CompanionMapHandoff(container.read(companionMapsProvider)),
      );
      addTearDown(() async {
        if (!attachStream.isClosed) await attachStream.close();
        attachment.detach();
        keep.close();
        container.dispose();
        visitMemory.dispose();
        await root.delete(recursive: true);
      });

      await attachment.openMemory();
      final attachTurn = attachment.submit('附件层丢弃测试');
      await attachStarted.future.timeout(const Duration(seconds: 5));

      attachStream.add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'thinking_delta', 'thinking': '已经完成但整轮要丢弃的思考'},
        }),
      );
      await until(() => attachment.liveThinking?.text == '已经完成但整轮要丢弃的思考');
      attachStream.add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 1,
          'delta': {'type': 'text_delta', 'text': '说了一半'},
        }),
      );
      await until(() => attachment.text == '说了一半');
      expect(attachment.liveThinking, isNull);
      expect(attachment.lightThinkings, hasLength(1));

      attachment.stop(discard: true);
      expect(attachment.lightThinkings, isEmpty);
      expect(attachment.lightThinkingsBySource, isEmpty);
      expect(visitAgent.lightThinkings, isEmpty);
      expect(visitAgent.lightThinkingsBySource, isEmpty);

      await attachStream.close();
      await attachTurn.timeout(const Duration(seconds: 5));
      expect(attachment.lightThinkings, isEmpty);
      expect(attachment.lightThinkingsBySource, isEmpty);
    });

    test('CompanionAgentAttachment exposes lightThinkingsBySource and clears on restart()', () async {
      final sseBody = utf8.encode(
        [
          {
            'type': 'content_block_start',
            'index': 0,
            'content_block': {'type': 'thinking', 'thinking': ''},
          },
          {
            'type': 'content_block_delta',
            'index': 0,
            'delta': {'type': 'thinking_delta', 'thinking': '附件层记录测试'},
          },
          {'type': 'content_block_stop', 'index': 0},
          {
            'type': 'content_block_delta',
            'index': 1,
            'delta': {'type': 'text_delta', 'text': '收到啦。'},
          },
          {
            'type': 'message_delta',
            'delta': {'stop_reason': 'end_turn'},
            'usage': {'output_tokens': 4},
          },
          {'type': 'message_stop'},
        ].map((e) => 'event: ${e['type']}\ndata: ${jsonEncode(e)}\n\n').join(),
      );
      final her = await TestCompanion.open(
        replies: [
          http.Response.bytes(sseBody, 200, headers: const {'content-type': 'text/event-stream; charset=utf-8'}),
        ],
      );

      await her.attachment.submit('你好呀');
      expect(her.attachment.liveThinking, isNull);
      expect(her.attachment.text, '收到啦。');
      expect(her.attachment.lightThinkings, hasLength(1));
      expect(her.attachment.lightThinkings.single.text, '附件层记录测试');
      expect(her.attachment.lightThinkings.single.streaming, isFalse);
      expect(her.attachment.lightThinkingsBySource.values.single, equals(her.attachment.lightThinkings));

      await her.attachment.restart();
      expect(her.attachment.lightThinkings, isEmpty);
      expect(her.attachment.lightThinkingsBySource, isEmpty);
    });

    test('detach/close and updateCharacter mid-stream leave no stale lightThinkingsBySource on re-attach', () async {
      final root = await Directory.systemTemp.createTemp('companion-thinking-close-');
      final memory = CompanionMemoryOwner(
        CompanionMemoryStore(sqlite3.openInMemory(), nowMilliseconds: () => 1795309200000),
        CompanionLocal.at(root),
        nowMilliseconds: () => 1795309200000,
      );
      final streams = <StreamController<List<int>>>[];
      final container = ProviderContainer(
        overrides: [
          activeHostProvider.overrideWith(_LocalHost.new),
          activeConnectionProvider.overrideWithValue(const AsyncData(null)),
          companionMemoryOwnerProvider(root.absolute.path).overrideWith((ref) => memory),
          companionAgentProvider.overrideWith((ref) {
            final agent = CompanionAgent(
              ref: ref,
              memoryTransport: () => CompanionLightMemoryTransport(mind: const CompanionMind.deepseek()),
              host: () => null,
              mind: () => const CompanionMind.deepseek(apiKey: 'test-key'),
              client: () => MockClient.streaming((request, body) async {
                await body.drain<void>();
                final stream = StreamController<List<int>>();
                streams.add(stream);
                return http.StreamedResponse(stream.stream, 200);
              }),
            );
            ref.onDispose(agent.dispose);
            return agent;
          }),
        ],
      );
      final keep = container.listen(companionAgentProvider, (_, _) {});
      final agent = container.read(companionAgentProvider);
      await container.read(companionModeProvider.notifier).choose(CompanionMode.light);
      addTearDown(() async {
        for (final s in streams) {
          if (!s.isClosed) await s.close();
        }
        keep.close();
        container.dispose();
        memory.dispose();
        await root.delete(recursive: true);
      });

      // 1. Mid-stream detach/close must not re-insert closed visit's thinking into the next attach().
      final attachment1 = agent.attach(
        root: Future.value(root),
        character: const CompanionCharacter(name: '小鲸'),
        moves: const CompanionMoves(),
        ui: TestRoomUi(),
        mapHandoff: CompanionMapHandoff(container.read(companionMapsProvider)),
      );
      await attachment1.openMemory();
      final turn1 = attachment1.submit('先想想别关闭');
      await until(() => streams.length == 1);
      streams[0].add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'thinking_delta', 'thinking': '旧窗口的流式思考'},
        }),
      );
      await until(() => attachment1.liveThinking?.text == '旧窗口的流式思考');

      attachment1.detach();
      await streams[0].close();
      await turn1.timeout(const Duration(seconds: 5));
      expect(agent.liveThinking, isNull);
      expect(agent.lightThinkingsBySource, isEmpty);

      final attachment2 = agent.attach(
        root: Future.value(root),
        character: const CompanionCharacter(name: '小鲸'),
        moves: const CompanionMoves(),
        ui: TestRoomUi(),
        mapHandoff: CompanionMapHandoff(container.read(companionMapsProvider)),
      );
      await attachment2.openMemory();
      expect(attachment2.lightThinkingsBySource, isEmpty);
      expect(attachment2.liveThinking, isNull);

      // 2. Character switch mid-stream immediately clears liveThinking and lightThinkingsBySource.
      final turn2 = attachment2.submit('切换角色前思考');
      await until(() => streams.length == 2);
      streams[1].add(
        _sseEvent({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'thinking_delta', 'thinking': '角色A的思考'},
        }),
      );
      await until(() => attachment2.liveThinking?.text == '角色A的思考');

      attachment2.updateCharacter(
        const CompanionCharacter(name: '另一个伙伴'),
        const CompanionMoves(),
        sourceKey: 'role-b',
      );
      expect(attachment2.liveThinking, isNull);
      expect(agent.liveThinking, isNull);
      expect(attachment2.lightThinkingsBySource, isEmpty);
      expect(agent.lightThinkingsBySource, isEmpty);
      await streams[1].close();
      await turn2.timeout(const Duration(seconds: 5));
      attachment2.detach();
    });
  });

  group('Full Mode liveThinking observability', () {
    Future<({ProviderContainer container, CompanionAgent agent, CompanionAgentAttachment attachment, _FullReasoningPeer peer})>
    openFull({
      required Future<void> Function(_FullReasoningPeer peer, String sessionId, String text, String requestId, int turn)
      onPrompt,
    }) async {
      final root = await Directory.systemTemp.createTemp('companion-full-thinking-');
      final memory = CompanionMemoryOwner(
        CompanionMemoryStore(sqlite3.openInMemory(), nowMilliseconds: () => 1795309200000),
        CompanionLocal.at(root),
        nowMilliseconds: () => 1795309200000,
      );
      final peer = _FullReasoningPeer(_NoopFullConnection(), onPrompt: onPrompt);
      final ui = TestRoomUi();
      final container = ProviderContainer(
        overrides: [
          activeHostProvider.overrideWith(_LocalHost.new),
          activeConnectionProvider.overrideWithValue(AsyncData(HostConnection(client: peer, isLocal: true))),
          companionSessionsProvider.overrideWith(_FixedCompanionSessions.new),
          companionMemoryOwnerProvider(root.absolute.path).overrideWith((ref) => memory),
          companionAgentProvider.overrideWith((ref) {
            final agent = CompanionAgent(
              ref: ref,
              memoryTransport: () => CompanionLightMemoryTransport(mind: const CompanionMind.deepseek()),
              host: () => (host: HostRef.local, client: peer),
              mind: () => const CompanionMind.deepseek(apiKey: 'test-key'),
              client: () => MockClient((_) async => http.Response('', 503)),
            );
            ref.onDispose(agent.dispose);
            return agent;
          }),
        ],
      );
      final keep = container.listen(companionAgentProvider, (_, _) {});
      final agent = container.read(companionAgentProvider);
      await container.read(companionModeProvider.notifier).choose(CompanionMode.full);
      final attachment = agent.attach(
        root: Future.value(root),
        character: const CompanionCharacter(name: '小鲸'),
        moves: const CompanionMoves(),
        ui: ui,
        mapHandoff: CompanionMapHandoff(container.read(companionMapsProvider)),
      );
      attachment.updateCharacter(
        const CompanionCharacter(name: '小鲸'),
        const CompanionMoves(),
        sourceKey: companionBundledCharacterKey,
      );
      await attachment.openMemory();
      addTearDown(() async {
        attachment.detach();
        keep.close();
        container.dispose();
        await peer.closeAll();
        memory.dispose();
        await root.delete(recursive: true);
      });
      return (container: container, agent: agent, attachment: attachment, peer: peer);
    }

    test('exposes liveThinking during streaming reasoning with stable startedAt and clears on spoken text and finish', () async {
      final allowSecondChunk = Completer<void>();
      final allowSpokenText = Completer<void>();
      final allowFinish = Completer<void>();

      final fixture = await openFull(
        onPrompt: (peer, sessionId, text, requestId, turn) async {
          peer.journal(sessionId, 'turn/start', {'turn': turn});
          peer.journal(sessionId, 'user/message', {
            'id': 'u-$turn',
            'role': 'user',
            'content': [
              {'type': 'text', 'text': text},
            ],
            'source': {'kind': 'user', 'rpcId': requestId},
          });
          peer.journal(sessionId, 'step/start', {'turn': turn, 'step': 1});
          final startedAfter = peer.records[sessionId]!.length - 1;
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'start',
            'turn': turn,
            'step': 1,
            'startedAfterSeq': startedAfter,
          });
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'chunk',
            'index': 0,
            'time': 1795260000123,
            'chunk': {'type': 'block-start', 'index': 0, 'blockType': 'reasoning'},
          });
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'chunk',
            'index': 1,
            'time': 1795260000124,
            'chunk': {'type': 'reasoning-delta', 'index': 0, 'text': '先检查日志，'},
          });
          await allowSecondChunk.future;
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'chunk',
            'index': 2,
            'time': 1795260000130,
            'chunk': {'type': 'reasoning-delta', 'index': 0, 'text': '定位问题所在。'},
          });
          await allowSpokenText.future;
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'chunk',
            'index': 3,
            'time': 1795260000131,
            'chunk': {'type': 'block-start', 'index': 1, 'blockType': 'text'},
          });
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'chunk',
            'index': 4,
            'time': 1795260000132,
            'chunk': {'type': 'text-delta', 'index': 1, 'text': '我查到原因了。'},
          });
          await allowFinish.future;
          peer.journal(sessionId, 'assistant/message', {
            'turn': turn,
            'step': 1,
            'message': {
              'role': 'assistant',
              'content': [
                {'type': 'reasoning', 'text': '先检查日志，定位问题所在。'},
                {'type': 'text', 'text': '我查到原因了。'},
              ],
            },
          });
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'end',
            'index': 5,
            'outcome': {
              'kind': 'committed',
              'eventType': 'assistant/message',
              'seq': peer.records[sessionId]!.length - 1,
            },
          });
          peer.journal(sessionId, 'step/end', {'turn': turn, 'step': 1});
          peer.journal(sessionId, 'turn/end', {
            'turn': turn,
            'reason': {'kind': 'completed'},
          });
        },
      );

      final turn = fixture.attachment.submit('帮我看看为什么报错');
      await until(() => fixture.attachment.liveThinking?.text == '先检查日志，');
      final firstStartedAt = fixture.attachment.liveThinking!.startedAt;
      expect(fixture.agent.liveThinking, equals(fixture.attachment.liveThinking));

      await Future<void>.delayed(const Duration(milliseconds: 20));
      allowSecondChunk.complete();
      await until(() => fixture.attachment.liveThinking?.text == '先检查日志，定位问题所在。');
      expect(fixture.attachment.liveThinking!.startedAt, equals(firstStartedAt));
      expect(fixture.attachment.text, isEmpty);

      // Once spoken text begins streaming in the same step, liveThinking clears immediately before commit.
      allowSpokenText.complete();
      await until(() => fixture.attachment.text == '我查到原因了。');
      expect(fixture.attachment.running, isTrue);
      expect(fixture.attachment.liveThinking, isNull);
      expect(fixture.agent.liveThinking, isNull);

      allowFinish.complete();
      await turn.timeout(const Duration(seconds: 5));

      expect(fixture.attachment.running, isFalse);
      expect(fixture.attachment.liveThinking, isNull);
      expect(fixture.agent.liveThinking, isNull);
      expect(fixture.attachment.text, '我查到原因了。');
    });

    test('Full Mode clears liveThinking immediately on streaming tool handoff within the same step', () async {
      final allowToolStream = Completer<void>();
      final allowFinish = Completer<void>();

      final fixture = await openFull(
        onPrompt: (peer, sessionId, text, requestId, turn) async {
          peer.journal(sessionId, 'turn/start', {'turn': turn});
          peer.journal(sessionId, 'user/message', {
            'id': 'u-$turn',
            'role': 'user',
            'content': [
              {'type': 'text', 'text': text},
            ],
            'source': {'kind': 'user', 'rpcId': requestId},
          });
          peer.journal(sessionId, 'step/start', {'turn': turn, 'step': 1});
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'start',
            'turn': turn,
            'step': 1,
            'startedAfterSeq': peer.records[sessionId]!.length - 1,
          });
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'chunk',
            'index': 0,
            'time': 1795260000123,
            'chunk': {'type': 'reasoning-delta', 'index': 0, 'text': '准备调用工具查群状态'},
          });
          await allowToolStream.future;
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'chunk',
            'index': 1,
            'time': 1795260000130,
            'chunk': {
              'type': 'tool-call-delta',
              'index': 1,
              'id': 'call-h1',
              'name': 'companion_hive_look',
              'argumentsDelta': '{"room":"r1"}',
            },
          });
          await allowFinish.future;
          peer.journal(sessionId, 'turn/end', {
            'turn': turn,
            'reason': {'kind': 'completed'},
          });
        },
      );

      final turn = fixture.attachment.submit('查一下蜂巢');
      await until(() => fixture.attachment.liveThinking?.text == '准备调用工具查群状态');

      allowToolStream.complete();
      await until(() => fixture.attachment.liveThinking == null);
      expect(fixture.attachment.running, isTrue);
      expect(fixture.agent.liveThinking, isNull);

      allowFinish.complete();
      await turn.timeout(const Duration(seconds: 5));
    });

    test('Full Mode clears liveThinking when streaming stops mid-turn and on stop()', () async {
      final allowCommitStep1 = Completer<void>();
      final allowStartStep2 = Completer<void>();

      final fixture = await openFull(
        onPrompt: (peer, sessionId, text, requestId, turn) async {
          peer.journal(sessionId, 'turn/start', {'turn': turn});
          peer.journal(sessionId, 'user/message', {
            'id': 'u-$turn',
            'role': 'user',
            'content': [
              {'type': 'text', 'text': text},
            ],
            'source': {'kind': 'user', 'rpcId': requestId},
          });
          peer.journal(sessionId, 'step/start', {'turn': turn, 'step': 1});
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'start',
            'turn': turn,
            'step': 1,
            'startedAfterSeq': peer.records[sessionId]!.length - 1,
          });
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'chunk',
            'index': 0,
            'time': 1795260000123,
            'chunk': {'type': 'reasoning-delta', 'index': 0, 'text': '第一步推理'},
          });
          await allowCommitStep1.future;
          peer.journal(sessionId, 'assistant/message', {
            'turn': turn,
            'step': 1,
            'message': {
              'role': 'assistant',
              'content': [
                {'type': 'reasoning', 'text': '第一步推理'},
                {'type': 'text', 'text': '第一步完成。'},
              ],
            },
          });
          peer.emitStreamFrame(sessionId, 'try-$turn-1', {
            'type': 'end',
            'index': 1,
            'outcome': {
              'kind': 'committed',
              'eventType': 'assistant/message',
              'seq': peer.records[sessionId]!.length - 1,
            },
          });
          peer.journal(sessionId, 'step/end', {'turn': turn, 'step': 1});

          await allowStartStep2.future;
          peer.journal(sessionId, 'step/start', {'turn': turn, 'step': 2});
          peer.emitStreamFrame(sessionId, 'try-$turn-2', {
            'type': 'start',
            'turn': turn,
            'step': 2,
            'startedAfterSeq': peer.records[sessionId]!.length - 1,
          });
          peer.emitStreamFrame(sessionId, 'try-$turn-2', {
            'type': 'chunk',
            'index': 0,
            'time': 1795260000200,
            'chunk': {'type': 'reasoning-delta', 'index': 0, 'text': '第二步推理'},
          });
        },
      );

      final turn = fixture.attachment.submit('分两步处理');
      await until(() => fixture.attachment.liveThinking?.text == '第一步推理');
      final step1StartedAt = fixture.attachment.liveThinking!.startedAt;

      allowCommitStep1.complete();
      await until(() => fixture.attachment.liveThinking == null && fixture.attachment.text == '第一步完成。');
      expect(fixture.attachment.running, isTrue);
      expect(fixture.agent.liveThinking, isNull);

      await Future<void>.delayed(const Duration(milliseconds: 15));
      allowStartStep2.complete();
      await until(() => fixture.attachment.liveThinking?.text == '第二步推理');
      expect(fixture.attachment.liveThinking!.startedAt.isAfter(step1StartedAt), isTrue);

      fixture.attachment.stop();
      expect(fixture.attachment.running, isFalse);
      expect(fixture.attachment.liveThinking, isNull);
      expect(fixture.agent.liveThinking, isNull);
      await turn.timeout(const Duration(seconds: 5));
    });
  });
}
