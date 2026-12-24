import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/phone/operator/phone_operator_bridge.dart';
import 'package:dsh_app/phone/operator/phone_operator_loop.dart';
import 'package:dsh_app/phone/operator/phone_operator_model.dart';
import 'package:dsh_app/phone/operator/phone_operator_request_log.dart';
import 'package:dsh_app/state/phone_operator_state.dart';
import 'package:dsh_app/state/skydive_state.dart';
import 'package:dsh_app/state/voice_state.dart';
import 'package:dsh_app/voice/voice_bridge.dart';
import 'package:dsh_client/dsh_client.dart' show ProviderApi;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryCredStore implements SkydiveCredentialStore {
  _MemoryCredStore([this.current]);

  SkydiveCredentials? current;

  @override
  Future<SkydiveCredentials?> read() async => current;

  @override
  Future<void> write(SkydiveCredentials credentials) async => current = credentials;

  @override
  Future<void> clear() async => current = null;
}

Future<Object?> _pushOperatorCall(String method, Map<String, Object?> arguments) {
  const ch = PhoneOperatorBridge.channel;
  final reply = Completer<Object?>();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  unawaited(
    messenger.handlePlatformMessage(ch.name, ch.codec.encodeMethodCall(MethodCall(method, arguments)), (data) {
      try {
        reply.complete(data == null ? null : ch.codec.decodeEnvelope(data));
      } catch (e, st) {
        reply.completeError(e, st);
      }
    }),
  );
  return reply.future;
}

Map<String, Object?> _operatorStartArgs(String id, {int budgetMs = 15000, bool background = true}) => {
  'invocation': id,
  'sessionId': 'session-$id',
  'taskId': 42,
  'background': background,
  'goal': '打开设置查看电池电量',
  'hint': '只看不改',
  'initialOutput': {
    'text':
        '屏幕 ${background ? 'b1 · 后台屏' : 's1'} · Example · 竖屏 · 键盘收起 · 共 1 项\n中部\n  [1] 文本 列表'
        '${background ? '\n（树扫描完整；已读元素全列出）' : ''}',
    'isError': false,
  },
  'deadlineRemainingMs': budgetMs,
};

http.Response _sseResponse(String text) {
  final payload = jsonEncode({
    'choices': [
      {
        'delta': {'content': text},
        'finish_reason': 'stop',
      },
    ],
  });
  return http.Response.bytes(utf8.encode('data: $payload\n\ndata: [DONE]\n\n'), 200);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SkydiveChannel serialization & SkydiveEvent parsing', () {
    const methods = MethodChannel('test/skydive');
    const events = EventChannel('test/skydive/events');
    final recorded = <MethodCall>[];
    late SkydiveChannel channel;

    setUp(() {
      recorded.clear();
      channel = SkydiveChannel(methods: methods, events: events);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(methods, (
        call,
      ) async {
        recorded.add(call);
        return switch (call.method) {
          'launchableApps' => {'example.maps': '地图'},
          'status' => {
            'privilegedMode': 'shizuku',
            'privilegedReady': true,
            'a11yConnected': true,
            'active': false,
            'phase': 'idle',
            'deviceWidth': 1260,
            'deviceHeight': 2800,
            'recommendedStreamWidth': 480,
            'recommendedStreamHeight': 1056,
            'micPermissionGranted': true,
            'voiceEnabled': false,
            'micMuted': false,
            'speakerMuted': true,
            'overlayMode': 'accessibility',
            'overlayAvailable': true,
            'drawingCount': 2,
          },
          'probe' => {
            'ok': true,
            'sessionId': 'sd_sess_01',
            'handshakeMs': 320,
            'iceMs': 180,
            'sessionCreatedMs': 610,
            'rttMs': 42.5,
          },
          'startSession' => {'ok': true, 'sessionId': 'sd_live_02'},
          'runOnceTask' => {
            'completed': true,
            'stopReason': 'computer_stop',
            'actionsExecuted': 4,
            'summary': '当前电量 86%',
            'topPackage': 'com.android.settings',
          },
          'sendInstruction' ||
          'handoffToMain' ||
          'stopSession' ||
          'setMicMuted' ||
          'setSpeakerMuted' ||
          'setPointerEnabled' ||
          'setPointerGlides' ||
          'clearAnnotations' ||
          'resolveConfirm' ||
          'sendAudioClear' ||
          'openOverlaySettings' => true,
          _ => null,
        };
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(methods, null);
    });

    test('serializes all method channel calls with exact keys', () async {
      expect(await channel.launchableApps(), {'example.maps': '地图'});
      final st = await channel.status();
      expect(st.ready, isTrue);
      expect(st.privilegedMode, 'shizuku');
      expect(st.privilegedReady, isTrue);
      expect(st.recommendedStreamWidth, 480);
      expect(st.recommendedStreamHeight, 1056);
      expect(st.micPermissionGranted, isTrue);
      expect(st.overlayMode, 'accessibility');
      expect(st.overlayAvailable, isTrue);
      expect(st.drawingCount, 2);

      final probe = await channel.probe(
        accessToken: 'tok_a',
        accountId: 'acct_a',
        model: 'sd-fast',
        reasoning: SkydiveReasoning.medium,
      );
      expect(probe.ok, isTrue);
      expect(probe.sessionId, 'sd_sess_01');
      expect(probe.handshakeMs, 320);
      expect(probe.rttMs, 42.5);
      expect(recorded.last.arguments, {
        'accessToken': 'tok_a',
        'accountId': 'acct_a',
        'model': 'sd-fast',
        'reasoning': 'medium',
      });

      final started = await channel.startSession(
        accessToken: 'tok_a',
        accountId: 'acct_a',
        prompt: '打开设置',
        captureMode: SkydiveCaptureMode.backgroundVirtual,
        speed: SkydiveSpeed.ultrafast,
        reasoning: SkydiveReasoning.high,
        once: false,
        maxDurationSec: 120,
        initialPackage: 'com.android.settings',
        allowSettings: true,
        liveGrants: const {SkydiveGrant.ownApp, SkydiveGrant.systemUi},
        uiContext: false,
        voiceEnabled: true,
        voicePlayback: false,
        drawingEnabled: true,
        overlayEnabled: false,
      );
      expect(started.ok, isTrue);
      expect(started.sessionId, 'sd_live_02');
      expect(recorded.last.arguments, {
        'accessToken': 'tok_a',
        'accountId': 'acct_a',
        'prompt': '打开设置',
        'captureMode': 'background_virtual',
        'speed': 'ultrafast',
        'model': 'sd-ultrafast',
        'reasoning': 'high',
        'once': false,
        'maxDurationSec': 120,
        'initialPackage': 'com.android.settings',
        'allowSettings': true,
        'liveGrants': ['ownApp', 'systemUi'],
        'uiContext': false,
        'voiceEnabled': true,
        'voicePlayback': false,
        'drawingEnabled': true,
        'pointerEnabled': true,
        'pointerGlides': true,
        'overlayEnabled': false,
      });

      final task = await channel.runOnceTask(
        accessToken: 'tok_a',
        accountId: 'acct_a',
        prompt: '查看电池',
        captureMode: SkydiveCaptureMode.mainPrivileged,
      );
      expect(task.completed, isTrue);
      expect(task.actionsExecuted, 4);
      expect(task.topPackage, 'com.android.settings');
      expect((recorded.last.arguments as Map)['once'], isTrue);
      expect((recorded.last.arguments as Map)['captureMode'], 'main_privileged');

      expect(await channel.sendInstruction('继续下滑'), isTrue);
      expect(recorded.last.arguments, {'text': '继续下滑'});
      expect(await channel.setMicMuted(true), isTrue);
      expect(recorded.last.arguments, {'muted': true});
      expect(await channel.setSpeakerMuted(false), isTrue);
      expect(recorded.last.arguments, {'muted': false});
      expect(await channel.setPointerEnabled(false), isTrue);
      expect(recorded.last.method, 'setPointerEnabled');
      expect(recorded.last.arguments, {'enabled': false});
      expect(await channel.setPointerGlides(false), isTrue);
      expect(recorded.last.method, 'setPointerGlides');
      expect(recorded.last.arguments, {'glides': false});
      expect(await channel.clearAnnotations(), isTrue);
      expect(recorded.last.method, 'clearAnnotations');
      expect(await channel.resolveConfirm(commandId: 'cfm_1', approved: true), isTrue);
      expect(recorded.last.arguments, {'commandId': 'cfm_1', 'approved': true});
      expect(await channel.sendAudioClear(), isTrue);
      expect(recorded.last.method, 'sendAudioClear');
      expect(await channel.openOverlaySettings(), isTrue);
      expect(recorded.last.method, 'openOverlaySettings');
      expect(await channel.handoffToMain(), isTrue);
      expect(await channel.stopSession(), isTrue);
    });

    test('parses every SkydiveEvent variant cleanly', () {
      final phase = SkydiveEvent.fromMap({'type': 'phase', 'phase': 'streaming', 'sessionId': 's1'});
      expect(phase, isA<SkydivePhaseEvent>());
      expect((phase as SkydivePhaseEvent).phase, 'streaming');
      expect(phase.sessionId, 's1');

      final telemetry = SkydiveEvent.fromMap({
        'type': 'telemetry',
        'fps': 19.5,
        'width': 480,
        'height': 1056,
        'framesSent': 120,
        'previewTextureId': 0,
        'keyFramesSent': 6,
        'rttMs': 38.2,
        'topPackage': 'com.android.settings',
      });
      expect(telemetry, isA<SkydiveTelemetryEvent>());
      expect((telemetry as SkydiveTelemetryEvent).fps, 19.5);
      expect(telemetry.framesSent, 120);
      expect(telemetry.previewTextureId, 0);
      expect(telemetry.previewFloating, isFalse);
      final floating = SkydiveEvent.fromMap({'type': 'telemetry', 'previewFloating': true}) as SkydiveTelemetryEvent;
      expect(floating.previewFloating, isTrue);
      expect(floating.previewTextureId, isNull);
      expect(telemetry.previewFailed, isFalse);
      expect(telemetry.topPackage, 'com.android.settings');

      final action = SkydiveEvent.fromMap({
        'type': 'action',
        'commandId': 'cmd_1',
        'commandType': 'computer.click',
        'summary': 'click (240, 520)',
        'status': 'succeeded',
        'timestampMs': 1700000000000,
      });
      expect(action, isA<SkydiveActionEvent>());
      expect((action as SkydiveActionEvent).commandType, 'computer.click');

      final safety = SkydiveEvent.fromMap({
        'type': 'safety',
        'code': 'deny_package',
        'reason': '命中敏感金融应用',
        'packageName': 'com.eg.android.AlipayGphone',
        'canHandoff': true,
        'paused': true,
      });
      expect(safety, isA<SkydiveSafetyEvent>());
      expect((safety as SkydiveSafetyEvent).canHandoff, isTrue);
      expect(safety.packageName, 'com.eg.android.AlipayGphone');

      final error = SkydiveEvent.fromMap({'type': 'error', 'code': 'rate_limit_exceeded', 'message': '限流'});
      expect(error, isA<SkydiveErrorEvent>());
      expect((error as SkydiveErrorEvent).code, 'rate_limit_exceeded');

      final voiceState = SkydiveEvent.fromMap({
        'type': 'voice_state',
        'voiceEnabled': true,
        'micMuted': true,
        'speakerMuted': false,
      });
      expect(voiceState, isA<SkydiveVoiceStateEvent>());
      expect((voiceState as SkydiveVoiceStateEvent).voiceEnabled, isTrue);
      expect(voiceState.micMuted, isTrue);
      expect(voiceState.speakerMuted, isFalse);

      final labelEv = SkydiveEvent.fromMap({
        'type': 'label',
        'text': '正在打开设置',
        'streaming': true,
        'source': 'preview',
        'labelId': 'lbl_1',
        'timestampMs': 1700000001000,
      });
      expect(labelEv, isA<SkydiveLabelEvent>());
      expect((labelEv as SkydiveLabelEvent).text, '正在打开设置');
      expect(labelEv.streaming, isTrue);
      expect(labelEv.labelId, 'lbl_1');

      final confirmReq = SkydiveEvent.fromMap({
        'type': 'confirm_request',
        'commandId': 'cfm_9',
        'prompt': '确认发送消息？',
      });
      expect(confirmReq, isA<SkydiveConfirmRequestEvent>());
      expect((confirmReq as SkydiveConfirmRequestEvent).commandId, 'cfm_9');
      expect(confirmReq.prompt, '确认发送消息？');

      final confirmRes = SkydiveEvent.fromMap({
        'type': 'confirm_resolved',
        'commandId': 'cfm_9',
        'approved': true,
      });
      expect(confirmRes, isA<SkydiveConfirmResolvedEvent>());
      expect((confirmRes as SkydiveConfirmResolvedEvent).approved, isTrue);

      final drawState = SkydiveEvent.fromMap({'type': 'drawing_state', 'count': 4});
      expect(drawState, isA<SkydiveDrawingStateEvent>());
      expect((drawState as SkydiveDrawingStateEvent).count, 4);

      final reconnect = SkydiveEvent.fromMap({
        'type': 'reconnect',
        'attempt': 2,
        'maxAttempts': 5,
        'reason': 'webrtc_failed',
      });
      expect(reconnect, isA<SkydiveReconnectEvent>());
      expect((reconnect as SkydiveReconnectEvent).attempt, 2);
      expect(reconnect.maxAttempts, 5);

      final stopped = SkydiveEvent.fromMap({
        'type': 'stopped',
        'reason': 'computer_stop',
        'completed': true,
        'actionsExecuted': 3,
        'topPackage': 'com.android.settings',
      });
      expect(stopped, isA<SkydiveStoppedEvent>());
      expect((stopped as SkydiveStoppedEvent).completed, isTrue);

      final unknown = SkydiveEvent.fromMap({'type': 'future_event', 'x': 1});
      expect(unknown, isA<SkydiveUnknownEvent>());
    });
  });

  group('PhoneOperatorBridge Skydive experimental channel routing', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final nativeOperatorCalls = <MethodCall>[];
    late PhoneOperatorRequestLog requestLog;
    PhoneOperatorBridge? bridge;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      nativeOperatorCalls.clear();
      requestLog = PhoneOperatorRequestLog();
      bridge = null;
      messenger.setMockMethodCallHandler(PhoneOperatorBridge.channel, (call) async {
        nativeOperatorCalls.add(call);
        if (call.method == 'operatorStep') {
          return {
            'text': '屏幕 b2 · 后台屏 · 设置 · 竖屏 · 键盘收起 · 共 1 项\n中部\n  [1] 文本 电池 86%\n（树扫描完整；已读元素全列出）',
            'isError': false,
          };
        }
        return true;
      });
    });

    tearDown(() {
      bridge?.dispose();
      requestLog.dispose();
      messenger.setMockMethodCallHandler(PhoneOperatorBridge.channel, null);
    });

    test('uses Skydive experimental runner when it returns a non-null handoff and skips legacy model', () async {
      var loadModelCalls = 0;
      bridge = PhoneOperatorBridge(
        requestLog: requestLog,
        loadModel: (_) async {
          loadModelCalls++;
          return null;
        },
        runSkydiveExperimental: ({
          required goal,
          hint,
          required background,
          required budget,
          required cancellation,
        }) async {
          expect(goal, '打开设置查看电池电量');
          expect(hint, '只看不改');
          expect(background, isTrue);
          return formatSkydiveTaskHandoff(
            goal: goal,
            result: const SkydiveTaskResult(
              completed: true,
              stopReason: 'computer_stop',
              actionsExecuted: 3,
              summary: '当前电池电量为 86%',
              topPackage: 'com.android.settings',
            ),
          );
        },
      )..attach();

      final reply = await _pushOperatorCall('operatorStart', _operatorStartArgs('skydive-1')) as Map?;
      expect(reply, isNotNull);
      expect(reply!['isError'], isFalse);
      final text = reply['text'] as String;
      expect(text, contains('打开设置查看电池电量'));
      expect(text, contains('已完成'));
      expect(text, contains('执行步数：3'));
      expect(text, contains('computer_stop'));
      expect(text, contains('com.android.settings'));
      expect(text, contains('86%'));
      expect(loadModelCalls, 0);
      expect(nativeOperatorCalls.where((c) => c.method == 'operatorStep'), isEmpty);
    });

    test('propagates operatorCancel to Skydive cancellation hook and stops cleanly', () async {
      final started = Completer<void>();
      final neverReturns = Completer<Map<String, Object>?>();
      var stopCalled = 0;

      bridge = PhoneOperatorBridge(
        requestLog: requestLog,
        loadModel: (_) async => null,
        runSkydiveExperimental: ({
          required goal,
          hint,
          required background,
          required budget,
          required cancellation,
        }) {
          cancellation.onCancel(() => stopCalled++);
          started.complete();
          return neverReturns.future;
        },
      )..attach();

      final pending = _pushOperatorCall('operatorStart', _operatorStartArgs('skydive-cancel'));
      await started.future;
      await _pushOperatorCall('operatorCancel', {'invocation': 'skydive-cancel'});

      final reply = await pending as Map?;
      expect(stopCalled, 1);
      expect(reply?['isError'], isFalse);
      expect(reply?['text'], contains('已中止'));
    });

    test('falls back seamlessly to standard PhoneOperator loop when Skydive returns null', () async {
      var skydiveInvoked = 0;
      var loadModelCalls = 0;
      final testModel = PhoneOperatorModel(
        endpoint: Uri.parse('https://example.invalid/v1/chat/completions'),
        protocol: ProviderApi.openaiCompletions,
        model: 'mobile',
        apiKey: '',
      );

      bridge = PhoneOperatorBridge(
        requestLog: requestLog,
        runSkydiveExperimental: ({
          required goal,
          hint,
          required background,
          required budget,
          required cancellation,
        }) async {
          skydiveInvoked++;
          return null;
        },
        loadModel: (_) async {
          loadModelCalls++;
          return testModel;
        },
        clientFactory: () => MockClient((_) async => _sseResponse('{"do":"read"}\n{"handoff":"已读完"}\n')),
      )..attach();

      final reply = await _pushOperatorCall('operatorStart', _operatorStartArgs('skydive-fallback')) as Map?;
      expect(skydiveInvoked, 1);
      expect(loadModelCalls, 1);
      expect(reply?['isError'], isFalse);
      expect(reply?['text'], contains('已读完'));
    });

    test('native send failures preserve the reason and a no-op handoff is not a successful move', () async {
      const methods = MethodChannel('test/skydive/errors');
      final channel = SkydiveChannel(methods: methods);
      messenger.setMockMethodCallHandler(methods, (call) async => switch (call.method) {
        'sendInstruction' => {'ok': false, 'errorMessage': '请先解锁'},
        'handoffToMain' => {'ok': true, 'moved': false},
        'stopSession' => {'ok': false},
        _ => null,
      });
      addTearDown(() => messenger.setMockMethodCallHandler(methods, null));

      await expectLater(
        channel.sendInstruction('继续'),
        throwsA(isA<SkydiveSendFailure>().having((e) => e.message, 'message', '请先解锁')),
      );
      expect(await channel.handoffToMain(), isFalse);
      expect(await channel.stopSession(), isFalse);
    });

    test('runSkydiveExperimentalOperatorTask gates on toggle/login and binds stopSession on cancel', () async {
      const skydiveMethods = MethodChannel('test/skydive/op');
      final skydiveCalls = <MethodCall>[];
      Completer<Map<Object?, Object?>>? blockedTask;

      messenger.setMockMethodCallHandler(skydiveMethods, (call) async {
        skydiveCalls.add(call);
        if (call.method == 'runOnceTask') {
          if (blockedTask case final pending?) return pending.future;
          return {
            'completed': true,
            'stopReason': 'computer_stop',
            'actionsExecuted': 2,
            'summary': '电池电量 91%',
            'lastAction': '点击电池',
            'topPackage': 'com.android.settings',
          };
        }
        if (call.method == 'stopSession') return true;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(skydiveMethods, null));

      final store = _MemoryCredStore(
        const SkydiveCredentials(
          accessToken: 'fresh_token',
          accountId: 'acct_live',
          planType: 'pro',
          expiresAt: 9999999999,
        ),
      );
      final channel = SkydiveChannel(methods: skydiveMethods);
      final auth = SkydiveAuthService(store: store, nowUnixSecs: () => 1000);

      final container = ProviderContainer(
        overrides: [
          skydiveChannelProvider.overrideWithValue(channel),
          skydiveAuthServiceProvider.overrideWithValue(auth),
        ],
      );
      addTearDown(container.dispose);

      // Expose a Ref through a lightweight test provider.
      final runnerProvider = Provider<
        Future<Map<String, Object>?> Function(PhoneOperatorCancellation)
      >(
        (ref) => (cancel) => runSkydiveExperimentalOperatorTask(
          ref,
          goal: '查看电池',
          hint: '快速',
          background: true,
          budget: const Duration(seconds: 30),
          cancellation: cancel,
        ),
      );
      final run = container.read(runnerProvider);

      // 1) Toggle off -> returns null without touching native channel.
      await container.read(skydiveStateProvider.notifier).ensureLoaded();
      expect(await run(PhoneOperatorCancellation()), isNull);
      expect(skydiveCalls, isEmpty);

      // 2) Toggle on + signed in -> invokes runOnceTask and returns formatted handoff.
      await container.read(skydiveStateProvider.notifier).setUseAsExperimentalChannel(true);
      await container.read(skydiveStateProvider.notifier).setCaptureMode(SkydiveCaptureMode.mainA11y);
      final handoff = await run(PhoneOperatorCancellation());
      expect(handoff, isNotNull);
      expect(handoff!['text'], contains('电池电量 91%'));
      expect(handoff['text'], contains('最后动作：点击电池'));
      expect(handoff['text'], contains('需核对结果'));
      expect(skydiveCalls.map((c) => c.method), ['runOnceTask']);
      final args = skydiveCalls.single.arguments as Map;
      expect(args['captureMode'], 'background_virtual');
      final firstId = args['requestId'];
      expect(firstId, isNotNull);

      // 3) Cancellation triggers stopSession.
      skydiveCalls.clear();
      blockedTask = Completer<Map<Object?, Object?>>();
      final cancelToken = PhoneOperatorCancellation();
      final inFlight = run(cancelToken);
      await Future<void>.delayed(Duration.zero);
      cancelToken.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(skydiveCalls.map((c) => c.method), ['runOnceTask', 'stopSession']);
      final secondId = (skydiveCalls.first.arguments as Map)['requestId'];
      expect(secondId, isNotNull);
      expect(secondId, isNot(firstId));
      expect((skydiveCalls.last.arguments as Map)['requestId'], secondId);
      blockedTask.complete({
        'completed': false,
        'stopReason': 'cancelled',
        'actionsExecuted': 0,
      });
      await inFlight;

      // 4) Logged out -> returns null seamlessly.
      skydiveCalls.clear();
      blockedTask = null;
      await store.clear();
      expect(await run(PhoneOperatorCancellation()), isNull);
      expect(skydiveCalls, isEmpty);
    });

    test('runSkydiveExperimentalOperatorTask falls back on 0-step setup errors and adapts captureMode to background flag', () async {
      const skydiveMethods = MethodChannel('test/skydive/fallback');
      final recordedCaptureModes = <String?>[];
      var nextResponse = <Object?, Object?>{};

      messenger.setMockMethodCallHandler(skydiveMethods, (call) async {
        if (call.method == 'status') {
          return {
            'privilegedMode': 'shizuku',
            'privilegedReady': true,
            'a11yConnected': true,
            'active': false,
            'phase': 'idle',
          };
        }
        if (call.method == 'runOnceTask') {
          recordedCaptureModes.add((call.arguments as Map?)?['captureMode'] as String?);
          return nextResponse;
        }
        if (call.method == 'stopSession') return true;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(skydiveMethods, null));

      final store = _MemoryCredStore(
        const SkydiveCredentials(
          accessToken: 'fresh_token',
          accountId: 'acct_live',
          planType: 'pro',
          expiresAt: 9999999999,
        ),
      );
      final channel = SkydiveChannel(methods: skydiveMethods);
      final auth = SkydiveAuthService(store: store, nowUnixSecs: () => 1000);
      final container = ProviderContainer(
        overrides: [
          skydiveChannelProvider.overrideWithValue(channel),
          skydiveAuthServiceProvider.overrideWithValue(auth),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(skydiveStateProvider.notifier);
      await ctrl.refreshStatus();
      await ctrl.setUseAsExperimentalChannel(true);
      await ctrl.setCaptureMode(SkydiveCaptureMode.mainA11y);

      final runTaskProvider = Provider<
        Future<Map<String, Object>?> Function({required bool background})
      >(
        (ref) => ({required background}) => runSkydiveExperimentalOperatorTask(
          ref,
          goal: '查看电池',
          background: background,
          budget: const Duration(seconds: 30),
          cancellation: PhoneOperatorCancellation(),
        ),
      );
      final runTask = container.read(runTaskProvider);

      // 1) Pre-execution 0-step failures fall back to null so legacy PhoneOperator handles the task.
      for (final code in ['privileged_unavailable', 'not_signed_in', 'unauthorized', 'forbidden']) {
        nextResponse = {
          'completed': false,
          'stopReason': 'error',
          'actionsExecuted': 0,
          'errorCode': code,
          'errorMessage': 'pre-check failed: $code',
        };
        expect(await runTask(background: true), isNull, reason: 'expected fallback for $code');
      }
      // background=true + privilegedReady=true overrides mainA11y to background_virtual.
      expect(recordedCaptureModes, everyElement('background_virtual'));

      // 2) Failure AFTER executing steps returns a handoff instead of re-running via legacy loop.
      nextResponse = {
        'completed': false,
        'stopReason': 'error',
        'actionsExecuted': 2,
        'errorCode': 'unauthorized',
        'errorMessage': 'token expired mid-task',
      };
      final partial = await runTask(background: true);
      expect(partial, isNotNull);
      expect(partial!['text'], contains('执行步数：2'));

      // 3) background=false maps background_virtual to main_privileged when privilegedReady.
      recordedCaptureModes.clear();
      await ctrl.setCaptureMode(SkydiveCaptureMode.backgroundVirtual);
      nextResponse = {
        'completed': true,
        'stopReason': 'computer_stop',
        'actionsExecuted': 1,
        'summary': '完成',
      };
      final mainRes = await runTask(background: false);
      expect(mainRes, isNotNull);
      expect(recordedCaptureModes, ['main_privileged']);
    });
  });

  group('SkydiveController state, persistence & event stream', () {
    test('persists preferences and caps action history at 80 entries', () async {
      SharedPreferences.setMockInitialValues({});
      final controllerEvents = StreamController<SkydiveEvent>.broadcast();
      addTearDown(controllerEvents.close);

      final fakeChannel = _StreamSkydiveChannel(controllerEvents.stream);
      final auth = SkydiveAuthService(store: _MemoryCredStore());

      final container = ProviderContainer(
        overrides: [
          skydiveChannelProvider.overrideWithValue(fakeChannel),
          skydiveAuthServiceProvider.overrideWithValue(auth),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(skydiveStateProvider.notifier);
      await ctrl.ensureLoaded();
      expect(container.read(skydiveStateProvider).uiContext, isTrue);
      expect(container.read(skydiveStateProvider).pointerEnabled, isTrue);

      await ctrl.setUseAsExperimentalChannel(true);
      await ctrl.setCaptureMode(SkydiveCaptureMode.mainPrivileged);
      await ctrl.setSpeed(SkydiveSpeed.ultrafast);
      await ctrl.setReasoning(SkydiveReasoning.high);
      await ctrl.setAllowSettings(true);
      await ctrl.setUiContext(false);
      expect(await ctrl.setPointerEnabled(false), isTrue);
      expect(container.read(skydiveStateProvider).pointerGlides, isTrue);
      expect(await ctrl.setPointerGlides(false), isTrue);

      // Re-reading into a fresh container verifies SharedPreferences persistence.
      final container2 = ProviderContainer(
        overrides: [
          skydiveChannelProvider.overrideWithValue(fakeChannel),
          skydiveAuthServiceProvider.overrideWithValue(auth),
        ],
      );
      addTearDown(container2.dispose);
      final loaded = await container2.read(skydiveStateProvider.notifier).ensureLoaded();
      expect(loaded.useAsExperimentalChannel, isTrue);
      expect(loaded.captureMode, SkydiveCaptureMode.mainPrivileged);
      expect(loaded.speed, SkydiveSpeed.ultrafast);
      expect(loaded.reasoning, SkydiveReasoning.high);
      expect(loaded.allowSettings, isTrue);
      expect(loaded.uiContext, isFalse);
      expect(loaded.pointerEnabled, isFalse);
      expect(loaded.pointerGlides, isFalse);

      // Refreshing ready status subscribes to event stream.
      await ctrl.refreshStatus();
      controllerEvents.add(const SkydivePhaseEvent(phase: 'streaming', sessionId: 'sd_1'));
      controllerEvents.add(
        const SkydiveTelemetryEvent(
          fps: 18.0,
          width: 480,
          height: 1056,
          framesSent: 50,
          keyFramesSent: 3,
          rttMs: 25.0,
          topPackage: 'com.android.settings',
        ),
      );
      for (var i = 0; i < 95; i++) {
        controllerEvents.add(
          SkydiveActionEvent(commandType: 'computer.click', summary: 'step $i', status: 'succeeded'),
        );
      }
      controllerEvents.add(
        const SkydiveSafetyEvent(
          code: 'deny_package',
          reason: '金融应用拦截',
          packageName: 'com.example.bank',
          canHandoff: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final state = container.read(skydiveStateProvider);
      expect(state.sessionId, 'sd_1');
      expect(state.telemetry.fps, 18.0);
      expect(state.telemetry.topPackage, 'com.android.settings');
      expect(state.actions.length, SkydiveController.maxActionEntries);
      expect(state.actions.first.summary, 'step 94');
      expect(state.safetyAlert?.canHandoff, isTrue);
      expect(state.phase, 'paused_safety');
    });

    test('startSession rejects re-entrant double tap while ensureFreshCredentials is in flight', () async {
      SharedPreferences.setMockInitialValues({});
      final authGate = Completer<SkydiveCredentials?>();
      final fakeChannel = _CountingStartSkydiveChannel();
      final auth = _DelayedAuthService(authGate.future);

      final container = ProviderContainer(
        overrides: [
          skydiveChannelProvider.overrideWithValue(fakeChannel),
          skydiveAuthServiceProvider.overrideWithValue(auth),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(skydiveStateProvider.notifier);
      final first = ctrl.startSession(prompt: '打开设置');
      final second = ctrl.startSession(prompt: '打开设置');

      expect(await second, isFalse);
      authGate.complete(
        const SkydiveCredentials(
          accessToken: 'tok_1',
          accountId: 'acct_1',
          planType: 'pro',
          expiresAt: 9999999999,
        ),
      );
      expect(await first, isTrue);
      expect(fakeChannel.startCount, 1);
    });

    test('default live voice does not enable the mic or allow blank prompts for a one-shot task', () async {
      SharedPreferences.setMockInitialValues({});
      final channel = _CountingStartSkydiveChannel();
      final container = ProviderContainer(
        overrides: [
          skydiveChannelProvider.overrideWithValue(channel),
          skydiveAuthServiceProvider.overrideWithValue(
            _DelayedAuthService(
              Future.value(const SkydiveCredentials(accessToken: 'test', accountId: 'test', expiresAt: 9999999999)),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final ctrl = container.read(skydiveStateProvider.notifier);
      expect((await ctrl.ensureLoaded()).voiceEnabled, isTrue);
      ctrl.setLiveGrants(SkydiveGrant.values.toSet());
      expect(await ctrl.startSession(prompt: '  ', once: true), isFalse);
      expect(channel.startCount, 0);
      expect(await ctrl.startSession(prompt: '查看电量', once: true), isTrue);
      expect(channel.lastVoiceEnabled, isFalse);
      expect(channel.lastGrants, isEmpty);
    });

    test('voice toggle enforces VoiceBridge permission flow and allows blank prompt in live voice mode', () async {
      SharedPreferences.setMockInitialValues({});
      final fakeVoice = _FakeVoiceBridge(VoicePermission.blocked);
      final fakeChannel = _CountingStartSkydiveChannel();
      final store = _MemoryCredStore(
        const SkydiveCredentials(
          accessToken: 'tok_voice',
          accountId: 'acct_voice',
          planType: 'pro',
          expiresAt: 9999999999,
        ),
      );
      final auth = SkydiveAuthService(store: store, nowUnixSecs: () => 1000);

      final container = ProviderContainer(
        overrides: [
          skydiveChannelProvider.overrideWithValue(fakeChannel),
          skydiveAuthServiceProvider.overrideWithValue(auth),
          voiceBridgeProvider.overrideWithValue(fakeVoice),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(skydiveStateProvider.notifier);
      await ctrl.ensureLoaded();

      // 1) Permanently blocked permission keeps voice disabled and exposes settings prompt.
      expect(await ctrl.setVoiceEnabled(true), VoicePermission.blocked);
      var st = container.read(skydiveStateProvider);
      expect(st.voiceEnabled, isFalse);
      expect(st.micPermissionBlocked, isTrue);
      expect(st.voiceNotice, isNotNull);
      await ctrl.openVoiceSettings();
      expect(fakeVoice.settingsOpened, 1);

      // 2) Granted permission persists voiceEnabled=true and allows starting with empty prompt.
      fakeVoice.nextPermission = VoicePermission.granted;
      expect(await ctrl.setVoiceEnabled(true), VoicePermission.granted);
      st = container.read(skydiveStateProvider);
      expect(st.voiceEnabled, isTrue);
      expect(st.micPermissionBlocked, isFalse);

      await ctrl.setLiveGrants({SkydiveGrant.ownApp});
      expect(await ctrl.startSession(prompt: ''), isTrue);
      expect(fakeChannel.lastGrants, {SkydiveGrant.ownApp});
      await ctrl.setLiveGrants(SkydiveGrant.values.toSet());
      await ctrl.setAllowSettings(true);
      expect(fakeChannel.lastGrants, {SkydiveGrant.ownApp});
      expect(fakeChannel.lastVoiceEnabled, isTrue);
      expect(fakeChannel.lastVoicePlayback, isTrue);

      // 3) Live mic/speaker mute controls forward to channel and update state.
      expect(container.read(skydiveStateProvider).activeVoiceEnabled, isTrue);
      expect(await ctrl.setMicMuted(true), isTrue);
      expect(container.read(skydiveStateProvider).micMuted, isTrue);
      expect(await ctrl.setSpeakerMuted(true), isTrue);
      expect(container.read(skydiveStateProvider).speakerMuted, isTrue);

      // 4) Stopping resets activeVoiceEnabled cleanly while preserving user's voiceEnabled preference.
      fakeChannel.stopSucceeds = false;
      await ctrl.stopSession();
      expect(container.read(skydiveStateProvider).sessionActive, isTrue);
      expect(container.read(skydiveStateProvider).lastError, 'skydive_stop_failed');
      fakeChannel.stopSucceeds = true;
      await ctrl.stopSession();
      final afterStop = container.read(skydiveStateProvider);
      expect(afterStop.activeVoiceEnabled, isFalse);
      expect(afterStop.liveGrants, SkydiveGrant.values.toSet());
      expect(afterStop.voiceEnabled, isTrue);
      container.invalidate(skydiveStateProvider);
      final restored = container.read(skydiveStateProvider.notifier);
      final loaded = await restored.ensureLoaded();
      expect(loaded.liveGrants, SkydiveGrant.values.toSet());
      expect(loaded.allowSettings, isTrue);
      expect(await restored.startSession(prompt: '查看电量'), isTrue);
      expect(fakeChannel.lastGrants, SkydiveGrant.values.toSet());
      await restored.stopSession();
      await restored.setLiveGrants({});
      await restored.setAllowSettings(false);
      container.invalidate(skydiveStateProvider);
      final cleared = await container.read(skydiveStateProvider.notifier).ensureLoaded();
      expect(cleared.liveGrants, isEmpty);
      expect(cleared.allowSettings, isFalse);
    });

    test('live pointer changes only persist after native acceptance, independently of drawing and HUD', () async {
      SharedPreferences.setMockInitialValues({'skydive_pointer_enabled_v1': false});
      final fakeChannel = _CountingStartSkydiveChannel();
      final auth = _DelayedAuthService(
        Future.value(const SkydiveCredentials(accessToken: 'test', accountId: 'test', expiresAt: 9999999999)),
      );
      final container = ProviderContainer(
        overrides: [
          skydiveChannelProvider.overrideWithValue(fakeChannel),
          skydiveAuthServiceProvider.overrideWithValue(auth),
        ],
      );
      addTearDown(container.dispose);
      final ctrl = container.read(skydiveStateProvider.notifier);
      await ctrl.ensureLoaded();
      await ctrl.setDrawingEnabled(false);
      await ctrl.setOverlayEnabled(false);
      expect(await ctrl.startSession(prompt: '查看电量'), isTrue);
      expect(fakeChannel.lastPointerEnabled, isFalse);

      final prefs = await SharedPreferences.getInstance();
      fakeChannel.pointerSucceeds = false;
      expect(await ctrl.setPointerEnabled(true), isFalse);
      expect(container.read(skydiveStateProvider).lastError, 'skydive_send_failed');
      expect(container.read(skydiveStateProvider).pointerEnabled, isFalse);
      expect(prefs.getBool('skydive_pointer_enabled_v1'), isFalse);

      fakeChannel.pointerSucceeds = true;
      expect(await ctrl.setPointerEnabled(true), isTrue);
      final active = container.read(skydiveStateProvider);
      expect(active.lastError, isNull);
      expect(active.pointerEnabled, isTrue);
      expect(active.drawingEnabled, isFalse);
      expect(active.overlayEnabled, isFalse);
      expect(prefs.getBool('skydive_pointer_enabled_v1'), isTrue);
      expect(await ctrl.setPointerEnabled(false), isTrue);
      expect(fakeChannel.pointerCalls, [true, true, false]);
      expect(prefs.getBool('skydive_pointer_enabled_v1'), isFalse);
    });

    test('refreshStatus during startSession never clobbers optimistic active state', () async {
      SharedPreferences.setMockInitialValues({});
      final authGate = Completer<SkydiveCredentials?>();
      final fakeChannel = _CountingStartSkydiveChannel();
      final auth = _DelayedAuthService(authGate.future);

      final container = ProviderContainer(
        overrides: [
          skydiveChannelProvider.overrideWithValue(fakeChannel),
          skydiveAuthServiceProvider.overrideWithValue(auth),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(skydiveStateProvider.notifier);
      await ctrl.ensureLoaded();
      final starting = ctrl.startSession(prompt: '打开设置');

      // Simulate onResume -> refreshStatus while startSession is awaiting credentials (native still idle).
      await ctrl.refreshStatus();
      authGate.complete(
        const SkydiveCredentials(
          accessToken: 'tok_race',
          accountId: 'acct_race',
          planType: 'pro',
          expiresAt: 9999999999,
        ),
      );
      expect(await starting, isTrue);
      expect(container.read(skydiveStateProvider).sessionActive, isTrue);
      expect(fakeChannel.lastMaxDurationSec, 0);
      expect(fakeChannel.lastDrawingEnabled, isTrue);
      expect(fakeChannel.lastOverlayEnabled, isTrue);
    });

    test('handles streaming labels, confirmations, drawing count, and reconnect notices', () async {
      SharedPreferences.setMockInitialValues({});
      final events = StreamController<SkydiveEvent>.broadcast();
      addTearDown(events.close);
      final fakeChannel = _StreamSkydiveChannel(events.stream);
      final container = ProviderContainer(
        overrides: [
          skydiveChannelProvider.overrideWithValue(fakeChannel),
          skydiveAuthServiceProvider.overrideWithValue(
            SkydiveAuthService(
              store: _MemoryCredStore(
                const SkydiveCredentials(
                  accessToken: 'tok_full',
                  accountId: 'acct_full',
                  planType: 'pro',
                  expiresAt: 9999999999,
                ),
              ),
              nowUnixSecs: () => 1000,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(skydiveStateProvider.notifier);
      await ctrl.refreshStatus();

      // Streaming label merges in place by labelId.
      events.add(const SkydiveLabelEvent(text: '正在', streaming: true, labelId: 'lbl_a'));
      events.add(const SkydiveLabelEvent(text: '正在打开设置', streaming: false, labelId: 'lbl_a'));
      events.add(const SkydiveConfirmRequestEvent(commandId: 'cfm_7', prompt: '确认提交订单？'));
      events.add(const SkydiveDrawingStateEvent(count: 3));
      events.add(const SkydiveReconnectEvent(attempt: 1, maxAttempts: 5, reason: 'webrtc_failed'));
      await Future<void>.delayed(Duration.zero);

      var st = container.read(skydiveStateProvider);
      expect(st.messages, hasLength(1));
      expect(st.messages.single.text, '正在打开设置');
      expect(st.messages.single.streaming, isFalse);
      expect(st.pendingConfirm?.commandId, 'cfm_7');
      expect(st.drawingCount, 3);
      expect(st.phase, 'reconnecting');
      expect(st.reconnectNotice, contains('1/5'));

      // Reconnected phase clears reconnect notice.
      events.add(const SkydivePhaseEvent(phase: 'streaming'));
      await Future<void>.delayed(Duration.zero);
      st = container.read(skydiveStateProvider);
      expect(st.reconnectNotice, isNull);
      expect(st.phase, 'streaming');

      // Resolving confirm & clearing annotations forward to channel and update state.
      expect(await ctrl.resolveConfirm(true, commandId: 'cfm_7'), isTrue);
      expect(fakeChannel.resolvedConfirms, [('cfm_7', true)]);
      expect(container.read(skydiveStateProvider).pendingConfirm, isNull);

      expect(await ctrl.clearAnnotations(), isTrue);
      expect(fakeChannel.clearAnnotationsCount, 1);
      expect(container.read(skydiveStateProvider).drawingCount, 0);
    });

    test('stale resolveConfirm(commandId) completing late never clears newer confirm request (R12)', () async {
      final events = StreamController<SkydiveEvent>.broadcast();
      addTearDown(events.close);
      final resolveGate = Completer<bool>();
      final fakeChannel = _StreamSkydiveChannel(events.stream, nextResolveFuture: resolveGate.future);
      final container = ProviderContainer(
        overrides: [
          skydiveChannelProvider.overrideWithValue(fakeChannel),
          skydiveAuthServiceProvider.overrideWithValue(
            SkydiveAuthService(
              store: _MemoryCredStore(
                const SkydiveCredentials(
                  accessToken: 'tok_r12',
                  accountId: 'acct_r12',
                  email: 'r12@example.com',
                  planType: 'pro',
                  expiresAt: 9999999999,
                ),
              ),
              nowUnixSecs: () => 1000,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(skydiveStateProvider.notifier);
      await ctrl.refreshStatus();

      events.add(const SkydiveConfirmRequestEvent(commandId: 'cfm_old', prompt: '旧确认请求'));
      await Future<void>.delayed(Duration.zero);
      expect(container.read(skydiveStateProvider).pendingConfirm?.commandId, 'cfm_old');

      // Start resolving cfm_old asynchronously while a newer cfm_new arrives before completion.
      final pendingCall = ctrl.resolveConfirm(true, commandId: 'cfm_old');
      events.add(const SkydiveConfirmRequestEvent(commandId: 'cfm_new', prompt: '新确认请求'));
      await Future<void>.delayed(Duration.zero);
      expect(container.read(skydiveStateProvider).pendingConfirm?.commandId, 'cfm_new');

      resolveGate.complete(true);
      expect(await pendingCall, isTrue);
      expect(fakeChannel.resolvedConfirms, [('cfm_old', true)]);
      // Newer confirm MUST stay visible!
      expect(container.read(skydiveStateProvider).pendingConfirm?.commandId, 'cfm_new');
    });

    test('drawing & overlay preference setters lock while session is active (R15)', () async {
      final events = StreamController<SkydiveEvent>.broadcast();
      addTearDown(events.close);
      final fakeChannel = _StreamSkydiveChannel(events.stream);
      final container = ProviderContainer(
        overrides: [
          skydiveChannelProvider.overrideWithValue(fakeChannel),
          skydiveAuthServiceProvider.overrideWithValue(
            SkydiveAuthService(
              store: _MemoryCredStore(
                const SkydiveCredentials(
                  accessToken: 'tok_r15',
                  accountId: 'acct_r15',
                  email: 'r15@example.com',
                  planType: 'pro',
                  expiresAt: 9999999999,
                ),
              ),
              nowUnixSecs: () => 1000,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(skydiveStateProvider.notifier);
      await ctrl.refreshStatus();
      expect(container.read(skydiveStateProvider).drawingEnabled, isTrue);
      expect(container.read(skydiveStateProvider).overlayEnabled, isTrue);

      events.add(const SkydivePhaseEvent(phase: 'streaming'));
      await Future<void>.delayed(Duration.zero);
      expect(container.read(skydiveStateProvider).sessionActive, isTrue);

      await ctrl.setDrawingEnabled(false);
      await ctrl.setOverlayEnabled(false);
      expect(container.read(skydiveStateProvider).drawingEnabled, isTrue);
      expect(container.read(skydiveStateProvider).overlayEnabled, isTrue);

      events.add(const SkydiveStoppedEvent(reason: 'user_stopped'));
      await Future<void>.delayed(Duration.zero);
      await ctrl.setDrawingEnabled(false);
      await ctrl.setOverlayEnabled(false);
      expect(container.read(skydiveStateProvider).drawingEnabled, isFalse);
      expect(container.read(skydiveStateProvider).overlayEnabled, isFalse);
    });
  });
}

class _FakeVoiceBridge implements VoiceBridge {
  _FakeVoiceBridge(this.nextPermission);

  VoicePermission nextPermission;
  int settingsOpened = 0;

  @override
  Future<VoicePermission> requestPermission() async => nextPermission;

  @override
  Future<void> openSettings() async {
    settingsOpened++;
  }

  @override
  Future<VoiceCapabilities> capabilities() async => VoiceCapabilities.none;

  @override
  Stream<VoiceEvent> get events => const Stream<VoiceEvent>.empty();

  @override
  Future<void> startRecognizer({String? language}) async {}

  @override
  Future<void> startRecorder({required int maxSeconds}) async {}

  @override
  Future<Uint8List?> stop() async => null;

  @override
  Future<void> cancel() async {}
}

class _DelayedAuthService extends SkydiveAuthService {
  _DelayedAuthService(this._future) : super(store: _MemoryCredStore());

  final Future<SkydiveCredentials?> _future;

  @override
  Future<SkydiveCredentials?> ensureFreshCredentials() => _future;
}

class _CountingStartSkydiveChannel extends SkydiveChannel {
  int startCount = 0;
  bool stopSucceeds = true;

  @override
  Future<bool> stopSession() async => stopSucceeds;

  bool? lastVoiceEnabled;
  Set<SkydiveGrant>? lastGrants;
  bool? lastVoicePlayback;
  bool? lastDrawingEnabled;
  bool? lastPointerEnabled;
  bool? lastOverlayEnabled;
  bool pointerSucceeds = true;
  final List<bool> pointerCalls = [];
  int? lastMaxDurationSec;
  final List<bool> micMuteCalls = [];
  final List<bool> speakerMuteCalls = [];

  @override
  Stream<SkydiveEvent> get events => const Stream<SkydiveEvent>.empty();

  @override
  Future<SkydiveStartResult> startSession({
    required String accessToken,
    String? accountId,
    required String prompt,
    SkydiveCaptureMode captureMode = SkydiveCaptureMode.backgroundVirtual,
    SkydiveSpeed speed = SkydiveSpeed.standard,
    SkydiveReasoning reasoning = SkydiveReasoning.low,
    String? model,
    bool once = false,
    int? maxDurationSec,
    String? initialPackage,
    bool allowSettings = false,
    Set<SkydiveGrant> liveGrants = const {},
    bool uiContext = true,
    bool voiceEnabled = false,
    bool voicePlayback = true,
    bool drawingEnabled = true,
    bool pointerEnabled = true,
    bool pointerGlides = true,
    bool overlayEnabled = true,
  }) async {
    startCount++;
    lastVoiceEnabled = voiceEnabled;
    lastGrants = liveGrants;
    lastVoicePlayback = voicePlayback;
    lastDrawingEnabled = drawingEnabled;
    lastPointerEnabled = pointerEnabled;
    lastOverlayEnabled = overlayEnabled;
    lastMaxDurationSec = maxDurationSec;
    return const SkydiveStartResult(ok: true, sessionId: 'sd_once');
  }

  @override
  Future<bool> setPointerEnabled(bool enabled) async {
    pointerCalls.add(enabled);
    return pointerSucceeds;
  }

  @override
  Future<bool> setMicMuted(bool muted) async {
    micMuteCalls.add(muted);
    return true;
  }

  @override
  Future<bool> setSpeakerMuted(bool muted) async {
    speakerMuteCalls.add(muted);
    return true;
  }
}

class _StreamSkydiveChannel extends SkydiveChannel {
  _StreamSkydiveChannel(this._stream, {this.nextResolveFuture});

  final Stream<SkydiveEvent> _stream;
  final Future<bool>? nextResolveFuture;
  final List<(String, bool)> resolvedConfirms = [];
  int clearAnnotationsCount = 0;

  @override
  Stream<SkydiveEvent> get events => _stream;

  @override
  Future<SkydiveNativeStatus> status() async => const SkydiveNativeStatus(
    ready: true,
    privilegedMode: 'shizuku',
    privilegedReady: true,
    overlayMode: 'accessibility',
    overlayAvailable: true,
  );

  @override
  Future<bool> resolveConfirm({required String commandId, required bool approved}) async {
    resolvedConfirms.add((commandId, approved));
    if (nextResolveFuture != null) {
      return nextResolveFuture!;
    }
    return true;
  }

  @override
  Future<bool> clearAnnotations() async {
    clearAnnotationsCount++;
    return true;
  }
}
