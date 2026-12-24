import 'dart:async';
import 'dart:typed_data';

import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/skydive_state.dart';
import 'package:dsh_app/state/voice_state.dart';
import 'package:dsh_app/ui/common/capsule_chip.dart';
import 'package:dsh_app/ui/phone/dnd_mode_page.dart';
import 'package:dsh_app/ui/common/segmented_pill.dart';
import 'package:dsh_app/ui/phone/skydive/skydive_lab_page.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_app/ui/theme/motion.dart';
import 'package:dsh_app/voice/voice_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import 'harness.dart';
import 'support.dart';

class _MemCredStore implements SkydiveCredentialStore {
  _MemCredStore([this.current]);
  SkydiveCredentials? current;

  @override
  Future<SkydiveCredentials?> read() async => current;

  @override
  Future<void> write(SkydiveCredentials credentials) async => current = credentials;

  @override
  Future<void> clear() async => current = null;
}

class _LabFakeVoiceBridge implements VoiceBridge {
  _LabFakeVoiceBridge(this.permission);

  VoicePermission permission;
  int requestCount = 0;
  int openSettingsCount = 0;

  @override
  Future<VoicePermission> requestPermission() async {
    requestCount++;
    return permission;
  }

  @override
  Future<void> openSettings() async {
    openSettingsCount++;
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

class _LabFakeChannel extends SkydiveChannel {
  _LabFakeChannel(this._events, {this.overlayAvailable = true, this.micGranted = true});

  final Stream<SkydiveEvent> _events;
  final bool overlayAvailable;
  final bool micGranted;
  SkydiveStartResult startResult = const SkydiveStartResult(ok: true, sessionId: 'sd_lab_1');
  SkydiveProbeResult? probeResult;
  final List<Map<String, Object?>> starts = [];
  final List<bool> micMutes = [];
  final List<bool> speakerMutes = [];
  final List<(String, bool)> resolvedConfirms = [];
  int clearAnnotationsCalls = 0;
  int audioClearCalls = 0;
  int openOverlaySettingsCalls = 0;
  int stopCalls = 0;
  final instructions = <String>[];
  Completer<bool>? nextSend;

  @override
  Future<Map<String, String>> launchableApps() async => const {'example.maps': '地图', 'example.calc': '计算器'};

  @override
  Future<bool> sendInstruction(String text) {
    instructions.add(text);
    return nextSend?.future ?? Future.value(true);
  }

  @override
  Future<bool> handoffToMain() async => false;

  @override
  Stream<SkydiveEvent> get events => _events;

  @override
  Future<SkydiveNativeStatus> status() async => SkydiveNativeStatus(
    ready: true,
    privilegedMode: 'shizuku',
    privilegedReady: true,
    a11yConnected: overlayAvailable,
    recommendedStreamWidth: 480,
    recommendedStreamHeight: 1056,
    micPermissionGranted: micGranted,
    overlayMode: overlayAvailable ? 'accessibility' : 'none',
    overlayAvailable: overlayAvailable,
  );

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
    bool overlayEnabled = true,
    bool pointerEnabled = true,
    bool pointerGlides = true,
  }) async {
    starts.add({
      'prompt': prompt,
      'initialPackage': initialPackage,
      'captureMode': captureMode.wire,
      'liveGrants': liveGrants,
      'allowSettings': allowSettings,
      'speed': speed.wire,
      'reasoning': reasoning.wire,
      'maxDurationSec': maxDurationSec,
      'uiContext': uiContext,
      'voiceEnabled': voiceEnabled,
      'voicePlayback': voicePlayback,
      'drawingEnabled': drawingEnabled,
      'overlayEnabled': overlayEnabled,
      'pointerEnabled': pointerEnabled,
      'pointerGlides': pointerGlides,
    });
    return startResult;
  }

  @override
  Future<bool> setMicMuted(bool muted) async {
    micMutes.add(muted);
    return true;
  }

  @override
  Future<bool> setSpeakerMuted(bool muted) async {
    speakerMutes.add(muted);
    return true;
  }

  @override
  Future<bool> clearAnnotations() async {
    clearAnnotationsCalls++;
    return true;
  }

  @override
  Future<bool> resolveConfirm({required String commandId, required bool approved}) async {
    resolvedConfirms.add((commandId, approved));
    return true;
  }

  @override
  Future<bool> sendAudioClear() async {
    audioClearCalls++;
    return true;
  }

  @override
  Future<bool> openOverlaySettings() async {
    openOverlaySettingsCalls++;
    return true;
  }

  @override
  Future<SkydiveProbeResult> probe({
    required String accessToken,
    String? accountId,
    SkydiveSpeed speed = SkydiveSpeed.standard,
    SkydiveReasoning reasoning = SkydiveReasoning.low,
    String? model,
  }) async =>
      probeResult ??
      const SkydiveProbeResult(
        ok: true,
        sessionId: 'sd_probe_1',
        handshakeMs: 112,
        iceMs: 48,
        sessionCreatedMs: 190,
        rttMs: 36,
      );

  @override
  Future<bool> stopSession() async {
    stopCalls++;
    return true;
  }
}

Future<void> _pumpLab(
  WidgetTester tester, {
  required _LabFakeChannel channel,
  required _LabFakeVoiceBridge voice,
  Size size = const Size(390, 2200),
  Brightness brightness = Brightness.light,
  bool animations = false,
  SkydiveCredentials? creds,
  FakePhoneNative? phone,
}) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = size * 2;
  tester.view.padding = const FakeViewPadding(top: 32 * 2, bottom: 24 * 2);
  tester.view.viewPadding = const FakeViewPadding(top: 32 * 2, bottom: 24 * 2);
  addTearDown(tester.view.reset);

  final fakePhone =
      phone ??
      FakePhoneNative(
        status: phoneStatus(a11y: channel.overlayAvailable, mode: 'shizuku', backgroundReady: true),
      );
  fakePhone.install();
  addTearDown(removePhoneNative);
  final runtime = PhoneTestRuntime(const LocalRuntimeState(loaded: true, status: runningRuntime));
  final auth = SkydiveAuthService(store: _MemCredStore(creds), nowUnixSecs: () => 1000);

  await tester.pumpWidget(
    goldenApp(
      home: const AppMotionScope(fluid: true, child: SkydiveLabPage()),
      animations: animations,
      brightness: brightness,
      overrides: [
        ...phoneOverrides(runtime),
        skydiveChannelProvider.overrideWithValue(channel),
        skydiveAuthServiceProvider.overrideWithValue(auth),
        voiceBridgeProvider.overrideWithValue(voice),
      ],
    ),
  );
  await settlePhone(tester);
  expect(fakePhone.calls, isNotEmpty);
}

Future<void> _startPhoneSession(
  WidgetTester tester,
  _LabFakeChannel channel,
  Brightness brightness, {
  bool animations = false,
  Size size = const Size(390, 844),
}) async {
  await _pumpLab(
    tester,
    channel: channel,
    voice: _LabFakeVoiceBridge(VoicePermission.granted),
    size: size,
    brightness: brightness,
    animations: animations,
    creds: const SkydiveCredentials(
      accessToken: 'tok_lab',
      accountId: 'acct_lab',
      planType: 'plus',
      expiresAt: 9999999999,
    ),
  );
  await tester.tap(find.text('打开设置查看电池'));
  await settlePhone(tester);
  await tester.tap(find.byKey(const ValueKey('skydive-start-button')));
  await settlePhone(tester);
  if (find.byKey(const ValueKey('skydive-app-search')).evaluate().isNotEmpty) {
    await tester.tap(find.text('计算器'));
    await settlePhone(tester);
  }
  expect(channel.starts, hasLength(1));
  expect(find.byKey(const ValueKey('skydive-send')).hitTestable(), findsOneWidget);
}

/// A key or tile that is on or off, by what it tells a screen reader.
SemanticsProperties _toggle(WidgetTester tester, String key) => tester
    .widget<Semantics>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(Semantics)).first)
    .properties;

Future<void> _openMore(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(const ValueKey('skydive-more-row')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('skydive-more-row')));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('what is picked on the page is what the session starts with', (tester) async {
    SharedPreferences.setMockInitialValues({
      'skydive_capture_mode_v1': 'background_virtual',
      'skydive_voice_enabled_v1': false,
    });
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream);
    final voice = _LabFakeVoiceBridge(VoicePermission.granted);

    await _pumpLab(
      tester,
      channel: channel,
      voice: voice,
      creds: const SkydiveCredentials(
        accessToken: 'tok_ui',
        accountId: 'acct_ui',
        email: 'tester@example.com',
        planType: 'pro',
        expiresAt: 9999999999,
      ),
    );

    expect(find.byType(CapsuleChoiceChip), findsNWidgets(3));
    expect(find.text('后台屏'), findsOneWidget);
    expect(find.text('开始后，所选屏幕将共享给 ChatGPT'), findsOneWidget);
    expect(find.text('tester@example.com'), findsOneWidget);
    expect(find.text('Pro'), findsOneWidget);

    // Nothing typed yet: the key puts the cursor where it goes.
    await tester.tap(find.byKey(const ValueKey('skydive-start-button')));
    await settlePhone(tester);
    expect(channel.starts, isEmpty);
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus, isTrue);

    expect(find.text('极速会多用额度'), findsNothing);
    await tester.tap(find.text('极速'));
    await tester.pumpAndSettle();
    expect(find.text('极速会多用额度'), findsOneWidget);
    await tester.tap(find.text('高'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开设置查看电池'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('skydive-capture-mode-row')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('skydive-mode-main_privileged')));
    await tester.pumpAndSettle();
    expect(find.text('主屏'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('skydive-start-button')));
    await settlePhone(tester);
    expect(channel.starts, hasLength(1));
    expect(channel.starts.single['speed'], 'ultrafast');
    expect(channel.starts.single['reasoning'], 'high');
    expect(channel.starts.single['captureMode'], 'main_privileged');
    expect(channel.starts.single['initialPackage'], isNull);
    expect(channel.starts.single['prompt'], '打开设置查看电池');
    expect(channel.starts.single['voiceEnabled'], isFalse);
    expect(voice.requestCount, 0);
    expect(find.text('正在与 ChatGPT 共享所选屏幕'), findsOneWidget);
  });

  testWidgets('background starts on a selected app, previews live frames and drops old textures on pause', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'skydive_capture_mode_v1': 'background_virtual'});
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream);
    await _pumpLab(
      tester,
      channel: channel,
      size: const Size(360, 780),
      voice: _LabFakeVoiceBridge(VoicePermission.granted),
      creds: const SkydiveCredentials(accessToken: 'tok', accountId: 'acct', expiresAt: 9999999999),
    );
    final start = find.byKey(const ValueKey('skydive-start-button'));
    final search = find.byKey(const ValueKey('skydive-app-search'));
    await tester.tap(start);
    await settlePhone(tester);
    expect(channel.starts, isEmpty);
    Navigator.pop(tester.element(search));
    await settlePhone(tester);
    expect(channel.starts, isEmpty);
    await tester.tap(find.byKey(const ValueKey('skydive-first-app')));
    await settlePhone(tester);
    await tester.enterText(search, 'CALC');
    await tester.pump();
    expect(find.text('地图'), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settlePhone(tester);
    expect(search, findsOneWidget);
    await tester.tap(find.text('计算器'));
    await settlePhone(tester);
    await tester.tap(start);
    await settlePhone(tester);
    expect(channel.starts.single['initialPackage'], 'example.calc');
    expect(channel.starts.single['prompt'], isEmpty);
    expect(channel.starts.single['voiceEnabled'], isTrue);
    events.add(const SkydivePhaseEvent(phase: 'streaming'));
    await settlePhone(tester);
    expect(find.text('等待后台屏画面…'), findsOneWidget);
    events.add(
      const SkydiveTelemetryEvent(
        fps: 12,
        width: 480,
        height: 1056,
        framesSent: 24,
        keyFramesSent: 2,
        previewFloating: true,
      ),
    );
    await settlePhone(tester);
    expect(find.text('悬浮预览 · 24 帧'), findsOneWidget);
    expect(find.byType(Texture), findsNothing);
    expect(find.byKey(const ValueKey('skydive-stop-button')).hitTestable(), findsOneWidget);
    const frame = SkydiveTelemetryEvent(
      fps: 12,
      width: 480,
      height: 1056,
      framesSent: 36,
      keyFramesSent: 2,
      previewTextureId: 7,
    );
    events.add(frame);
    await settlePhone(tester);
    final texture = find.byType(Texture);
    expect(tester.widget<Texture>(texture).textureId, 7);
    final size = tester.getSize(texture);
    expect(size.aspectRatio, closeTo(480 / 1056, 0.001));
    await tester.tap(texture);
    await settlePhone(tester);
    expect(tester.getSize(texture).height, greaterThan(size.height));
    events.add(const SkydiveSafetyEvent(code: 'deny_package', reason: 'blocked'));
    await settlePhone(tester);
    expect(texture, findsNothing);
    events.add(frame);
    events.add(const SkydivePhaseEvent(phase: 'streaming'));
    await settlePhone(tester);
    expect(texture, findsNothing);
    events.add(frame);
    await settlePhone(tester);
    expect(texture, findsOneWidget);
    events.add(const SkydivePhaseEvent(phase: 'reconnecting'));
    await settlePhone(tester);
    expect(texture, findsNothing);
    events.add(const SkydivePhaseEvent(phase: 'streaming'));
    events.add(
      const SkydiveTelemetryEvent(
        fps: 12,
        width: 480,
        height: 1056,
        framesSent: 42,
        keyFramesSent: 3,
        previewFailed: true,
      ),
    );
    await settlePhone(tester);
    expect(find.textContaining('本机无法显示预览'), findsOneWidget);
    events.add(frame);
    await settlePhone(tester);
    events.add(const SkydiveStoppedEvent(reason: 'user_stopped'));
    await settlePhone(tester);
    expect(texture, findsNothing);
    expect(start, findsOneWidget);
  });

  testWidgets('background launch failure offers another app and keeps the task', (tester) async {
    SharedPreferences.setMockInitialValues({'skydive_capture_mode_v1': 'background_virtual'});
    final channel = _LabFakeChannel(const Stream.empty())
      ..startResult = const SkydiveStartResult(ok: false, errorCode: 'launchNotVisible', errorMessage: 'example.calc');
    await _pumpLab(
      tester,
      channel: channel,
      size: const Size(320, 640),
      voice: _LabFakeVoiceBridge(VoicePermission.granted),
      creds: const SkydiveCredentials(accessToken: 'tok', accountId: 'acct', expiresAt: 9999999999),
    );
    await tester.enterText(find.byType(TextField), '计算 1+1');
    await tester.tap(find.byKey(const ValueKey('skydive-start-button')));
    await settlePhone(tester);
    await tester.tap(find.text('计算器'));
    await settlePhone(tester);
    expect(channel.starts.single['initialPackage'], 'example.calc');
    expect(find.textContaining('应用未能在后台屏打开'), findsOneWidget);
    expect(find.text('计算 1+1'), findsOneWidget);
    expect(find.byKey(const ValueKey('skydive-first-app')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('skydive-first-app')));
    await settlePhone(tester);
    await tester.enterText(find.byKey(const ValueKey('skydive-app-search')), 'example.other');
    await tester.pump();
    expect(find.textContaining('未找到应用'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settlePhone(tester);
    channel.startResult = const SkydiveStartResult(ok: false, errorCode: 'appNotFound', errorMessage: 'example.other');
    await tester.tap(find.byKey(const ValueKey('skydive-start-button')));
    await settlePhone(tester);
    expect(channel.starts.last['initialPackage'], 'example.other');
    expect(find.textContaining('找不到这个应用'), findsOneWidget);
  });

  testWidgets('first start uses the main screen and voice and asks for the mic only on start', (tester) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream, micGranted: false);
    final voice = _LabFakeVoiceBridge(VoicePermission.granted);
    await _pumpLab(
      tester,
      channel: channel,
      voice: voice,
      creds: const SkydiveCredentials(accessToken: 'tok', accountId: 'acct', expiresAt: 9999999999),
    );

    expect(find.text('主屏'), findsOneWidget);
    expect(_toggle(tester, 'skydive-voice-switch').toggled, isTrue);
    expect(find.text('开始后，屏幕和麦克风声音将共享给 ChatGPT'), findsOneWidget);
    expect(voice.requestCount, 0);
    expect(channel.starts, isEmpty);
    await tester.tap(find.byKey(const ValueKey('skydive-start-button')));
    await settlePhone(tester);
    expect(voice.requestCount, 1);
    expect(channel.starts.single['captureMode'], 'main_privileged');
    expect(channel.starts.single['prompt'], '');
    expect(channel.starts.single['voiceEnabled'], isTrue);
    expect(channel.starts.single['liveGrants'], isEmpty);
    events.add(const SkydivePhaseEvent(phase: 'streaming'));
    await settlePhone(tester);
    expect(find.text('直接说出你想做的事'), findsOneWidget);
    expect(channel.instructions, isEmpty);
  });

  testWidgets('permission switches save immediately and survive stopping and starting again', (tester) async {
    SharedPreferences.setMockInitialValues({'skydive_allow_settings_v1': true});
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream);
    await _pumpLab(
      tester,
      channel: channel,
      voice: _LabFakeVoiceBridge(VoicePermission.granted),
      creds: const SkydiveCredentials(accessToken: 'tok', accountId: 'acct', expiresAt: 9999999999),
    );
    final permissions = find.byKey(const ValueKey('skydive-permissions'));
    final start = find.byKey(const ValueKey('skydive-start-button'));
    final settings = find.byKey(const ValueKey('skydive-allow-settings-switch'));
    Finder field(SkydiveGrant grant) => find.byKey(ValueKey('skydive-grant-${grant.name}'));
    await tester.tap(permissions.hitTestable());
    await tester.pumpAndSettle();
    for (final grant in SkydiveGrant.values) {
      expect(tester.widget<Switch>(field(grant)).value, isFalse);
      await tester.tap(field(grant));
      await tester.pumpAndSettle();
    }
    expect(tester.widget<Switch>(settings).value, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(start);
    await settlePhone(tester);
    expect(channel.starts.single['liveGrants'], SkydiveGrant.values.toSet());
    expect(channel.starts.single['allowSettings'], isTrue);
    events.add(const SkydiveStoppedEvent(reason: 'user_stopped'));
    await settlePhone(tester);
    await tester.tap(permissions);
    await tester.pumpAndSettle();
    for (final grant in SkydiveGrant.values) {
      expect(tester.widget<Switch>(field(grant)).value, isTrue);
    }
    expect(tester.widget<Switch>(settings).value, isTrue);
    await tester.tap(field(SkydiveGrant.ownApp));
    await tester.pumpAndSettle();
    await tester.tap(settings);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(start);
    await settlePhone(tester);
    expect(channel.starts.last['liveGrants'], SkydiveGrant.values.toSet()..remove(SkydiveGrant.ownApp));
    expect(channel.starts.last['allowSettings'], isFalse);
  });

  testWidgets('late Shizuku and accessibility connection events replace the startup snapshot', (tester) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final phone = FakePhoneNative(status: phoneStatus(mode: 'shizuku', a11y: true, serviceConnected: false));
    await _pumpLab(
      tester,
      channel: _LabFakeChannel(events.stream),
      phone: phone,
      voice: _LabFakeVoiceBridge(VoicePermission.granted),
      creds: const SkydiveCredentials(accessToken: 'tok', accountId: 'acct', expiresAt: 9999999999),
    );
    final disconnected = find.text('先连接 Shizuku、无线 ADB 或 Root');
    final unbound = find.text('无障碍已开启，服务尚未连接');
    expect(disconnected, findsOneWidget);
    await tester.tap(find.text('主屏'));
    await tester.pumpAndSettle();
    expect(unbound, findsOneWidget);
    phone.push(phoneStatus(mode: 'shizuku', backgroundReady: true, a11y: true));
    await tester.pumpAndSettle();
    expect(disconnected, findsNothing);
    expect(unbound, findsNothing);
    await tester.tap(find.byKey(const ValueKey('skydive-mode-main_a11y')));
    await tester.pumpAndSettle();
    phone.push(phoneStatus(mode: 'shizuku', backgroundReady: true, a11y: true, serviceConnected: false));
    await tester.pumpAndSettle();
    expect(unbound, findsOneWidget);
    phone.push(phoneStatus(mode: 'shizuku', backgroundReady: true, a11y: true));
    await tester.pumpAndSettle();
    expect(unbound, findsNothing);
  });

  testWidgets('denying the mic keeps the typed task for an explicit text-only retry', (tester) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream, micGranted: false);
    final voice = _LabFakeVoiceBridge(VoicePermission.denied);
    await _pumpLab(
      tester,
      channel: channel,
      voice: voice,
      creds: const SkydiveCredentials(accessToken: 'tok', accountId: 'acct', expiresAt: 9999999999),
    );
    await tester.enterText(find.byType(TextField), '查看电量');
    final start = find.byKey(const ValueKey('skydive-start-button'));
    await tester.tap(start);
    await settlePhone(tester);
    expect(channel.starts, isEmpty);
    expect(_toggle(tester, 'skydive-voice-switch').toggled, isFalse);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '查看电量');
    await tester.tap(start);
    await settlePhone(tester);
    expect(voice.requestCount, 1);
    expect(channel.starts.single['prompt'], '查看电量');
    expect(channel.starts.single['voiceEnabled'], isFalse);
  });

  testWidgets('blocked microphone prevents a blank start until the voice switch is enabled again with permission', (
    tester,
  ) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream, micGranted: false);
    final voice = _LabFakeVoiceBridge(VoicePermission.blocked);

    await _pumpLab(
      tester,
      channel: channel,
      voice: voice,
      creds: const SkydiveCredentials(
        accessToken: 'tok_voice',
        accountId: 'acct_voice',
        email: 'voice@example.com',
        planType: 'plus',
        expiresAt: 9999999999,
      ),
    );

    // 1) A blocked microphone must not start a text-only session.
    await tester.tap(find.byKey(const ValueKey('skydive-start-button')));
    await tester.pumpAndSettle();
    expect(channel.starts, isEmpty);
    expect(voice.requestCount, 1);
    expect(_toggle(tester, 'skydive-voice-switch').toggled, isFalse);
    expect(find.text('去设置'), findsOneWidget);
    await tester.tap(find.text('去设置'));
    await tester.pumpAndSettle();
    expect(voice.openSettingsCount, 1);

    // 2) Granted: on, with the replies' own switch, and the footnote now counts the microphone in.
    voice.permission = VoicePermission.granted;
    await tester.tap(find.byKey(const ValueKey('skydive-voice-switch')));
    await tester.pumpAndSettle();
    expect(_toggle(tester, 'skydive-voice-switch').toggled, isTrue);
    expect(find.text('播放语音回复'), findsOneWidget);
    expect(find.text('开始后，屏幕和麦克风声音将共享给 ChatGPT'), findsOneWidget);

    // 3) By voice it starts with nothing typed.
    await tester.tap(find.byKey(const ValueKey('skydive-start-button')));
    await settlePhone(tester);
    expect(channel.starts, hasLength(1));
    expect(channel.starts.single['prompt'], '');
    expect(channel.starts.single['voiceEnabled'], isTrue);
    expect(channel.starts.single['voicePlayback'], isTrue);

    expect(find.byKey(const ValueKey('skydive-mic-mute-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('skydive-speaker-mute-button')), findsOneWidget);

    // What the running session was started with can't be changed under it (R15).
    expect(find.byKey(const ValueKey('skydive-voice-switch')), findsNothing);
    expect(tester.widget<Switch>(find.byKey(const ValueKey('skydive-voice-playback-switch'))).onChanged, isNull);
    expect(_toggle(tester, 'skydive-drawing-switch').enabled, isFalse);
    expect(_toggle(tester, 'skydive-overlay-switch').enabled, isFalse);
    await tester.tap(find.byKey(const ValueKey('skydive-drawing-switch')));
    await tester.pump();
    expect(find.text('会话进行中，停止后可以改'), findsOneWidget);
    expect(_toggle(tester, 'skydive-drawing-switch').toggled, isTrue);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('skydive-mic-mute-button')));
    await tester.pumpAndSettle();
    expect(channel.micMutes, [true]);
    expect(_toggle(tester, 'skydive-mic-mute-button').toggled, isFalse);
    expect(find.text('正在与 ChatGPT 共享所选屏幕'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('skydive-speaker-mute-button')));
    await tester.pumpAndSettle();
    expect(channel.speakerMutes, [true]);
    expect(_toggle(tester, 'skydive-speaker-mute-button').toggled, isFalse);

    await tester.tap(find.byKey(const ValueKey('skydive-stop-button')));
    await tester.pumpAndSettle();
    expect(channel.stopCalls, 1);

    expect(_toggle(tester, 'skydive-voice-switch').enabled, isTrue);
    expect(_toggle(tester, 'skydive-drawing-switch').enabled, isTrue);
    expect(_toggle(tester, 'skydive-overlay-switch').enabled, isTrue);
  });

  testWidgets('paste callback sheet disposes controller cleanly across exit animation without error', (tester) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream);
    final voice = _LabFakeVoiceBridge(VoicePermission.granted);

    await _pumpLab(tester, channel: channel, voice: voice, creds: null);

    // Open paste callback sheet from logged-out card.
    await tester.tap(find.text('粘贴回调链接'));
    await tester.pumpAndSettle();
    expect(find.text('完成登录'), findsOneWidget);

    // Submit empty input shows validation message, then dismiss sheet cleanly during exit animation.
    await tester.tap(find.text('完成登录'));
    await tester.pump();
    expect(find.text('请先粘贴回调链接'), findsOneWidget);

    // Pop the sheet and pump through full exit transition to verify zero TextEditingController use-after-dispose.
    Navigator.of(tester.element(find.text('完成登录'))).pop();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'full interactive controls: overlay prompt, live messages, confirm card, clear annotations, audio clear',
    (tester) async {
      final events = StreamController<SkydiveEvent>.broadcast();
      addTearDown(events.close);
      final channel = _LabFakeChannel(events.stream, overlayAvailable: false);
      final voice = _LabFakeVoiceBridge(VoicePermission.granted);

      await _pumpLab(
        tester,
        channel: channel,
        voice: voice,
        creds: const SkydiveCredentials(
          accessToken: 'tok_full',
          accountId: 'acct_full',
          email: 'full@example.com',
          planType: 'pro',
          expiresAt: 9999999999,
        ),
      );

      // Both are on to begin with, which takes a permission this phone hasn't given.
      expect(_toggle(tester, 'skydive-drawing-switch').toggled, isTrue);
      expect(_toggle(tester, 'skydive-overlay-switch').toggled, isTrue);
      expect(find.byKey(const ValueKey('skydive-overlay-permission-note')), findsOneWidget);
      await tester.tap(find.text('去开启'));
      await tester.pumpAndSettle();
      expect(channel.openOverlaySettingsCalls, 1);

      // A live session has no time limit.
      await tester.tap(find.byKey(const ValueKey('skydive-start-button')));
      await settlePhone(tester);
      expect(channel.starts.single['maxDurationSec'], 0);
      expect(channel.starts.single['drawingEnabled'], isTrue);
      expect(channel.starts.single['overlayEnabled'], isTrue);
      expect(channel.starts.single['pointerEnabled'], isTrue);

      // Emit streaming label, confirmation request, drawing count, and reconnect notice.
      events.add(const SkydiveLabelEvent(text: '我已找到设置开关', streaming: true, labelId: 'lbl_1'));
      events.add(const SkydiveConfirmRequestEvent(commandId: 'cfm_42', prompt: '确认打开蓝牙吗？'));
      events.add(const SkydiveDrawingStateEvent(count: 3));
      events.add(const SkydiveReconnectEvent(attempt: 1, maxAttempts: 5, reason: 'webrtc_failed'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('skydive-messages-box')), findsOneWidget);
      expect(find.text('我已找到设置开关'), findsOneWidget);
      expect(find.byKey(const ValueKey('skydive-confirm-card')), findsOneWidget);
      expect(find.text('确认打开蓝牙吗？'), findsOneWidget);
      expect(find.text('清除标注 3'), findsOneWidget);
      expect(find.text('打断播报'), findsOneWidget);
      expect(find.text('重连中'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('skydive-confirm-allow')));
      await tester.pumpAndSettle();
      expect(channel.resolvedConfirms, [('cfm_42', true)]);
      expect(find.byKey(const ValueKey('skydive-confirm-card')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('skydive-clear-annotations-button')));
      await tester.pumpAndSettle();
      expect(channel.clearAnnotationsCalls, 1);

      await tester.tap(find.byKey(const ValueKey('skydive-audio-clear-button')));
      await tester.pumpAndSettle();
      expect(channel.audioClearCalls, 1);
    },
  );

  testWidgets('follow-up drafts wait for connection and protect edits across send replies', (tester) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream);
    await _startPhoneSession(tester, channel, Brightness.light);

    final send = find.byKey(const ValueKey('skydive-send'));
    final draft = find.byType(TextField).first;
    await tester.enterText(draft, '  回到桌面  ');
    expect(tester.widget<IconButton>(send).onPressed, isNull);
    events.add(const SkydivePhaseEvent(phase: 'streaming'));
    await settlePhone(tester);

    final sending = channel.nextSend = Completer<bool>();
    await tester.tap(send);
    await tester.pump();
    expect(tester.widget<IconButton>(send).onPressed, isNull);
    expect(channel.instructions, ['回到桌面']);
    await tester.enterText(draft, '查看系统版本');
    sending.complete(true);
    await settlePhone(tester);
    expect(tester.widget<TextField>(draft).controller!.text, '查看系统版本');

    channel.nextSend = Completer<bool>()..complete(false);
    await tester.tap(send);
    await settlePhone(tester);
    expect(tester.widget<TextField>(draft).controller!.text, '查看系统版本');
    expect(find.text('未能发送，已保留输入内容'), findsWidgets);
    channel.nextSend = null;
    await tester.tap(send);
    await settlePhone(tester);
    expect(tester.widget<TextField>(draft).controller!.text, isEmpty);
  });

  testWidgets('streaming captions preserve history position and isolate fast updates', (tester) async {
    SharedPreferences.setMockInitialValues({'skydive_capture_mode_v1': 'background_virtual'});
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    await _startPhoneSession(tester, _LabFakeChannel(events.stream), Brightness.dark);
    events.add(const SkydivePhaseEvent(phase: 'streaming'));
    await settlePhone(tester);
    expect(find.text('正在与 ChatGPT 共享屏幕和麦克风声音'), findsOneWidget);
    events.add(const SkydiveLabelEvent(text: '当前电量 18%，省电模式未开启。', labelId: 'battery'));
    events.add(const SkydiveConfirmRequestEvent(commandId: 'cfm', prompt: '是否开启省电模式？后台同步可能会暂停。'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('skydive-confirm-deny')).hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('skydive-confirm-deny')));
    await tester.pumpAndSettle();
    final prefer = find.byKey(const ValueKey('skydive-experimental-switch'));
    final previous = tester.widget<Switch>(prefer);
    const captions = [
      '正在查看耗电统计',
      '上次充电到现在',
      '已使用 7 小时',
      '亮屏 3 小时',
      '按耗电量排序',
      '查看后台用电',
      '已找到主要耗电应用',
      '地图占比 22%',
      '浏览器占比 15%',
      '检查屏幕亮度',
      '自动亮度已开启',
      '核对电池健康度',
      '电池状态正常',
      '未连接充电器',
      '正在估算剩余时间',
      '预计还能使用 2 小时',
    ];
    for (var i = 0; i < captions.length; i++) {
      events.add(
        SkydiveLabelEvent(
          text: captions[i],
          streaming: i == 15,
          labelId: 'label_$i',
          timestampMs: DateTime(2026, 1, 1, 18, 20 + i ~/ 2).millisecondsSinceEpoch,
        ),
      );
    }
    events.add(
      const SkydiveTelemetryEvent(fps: 10, width: 480, height: 1056, framesSent: 100, keyFramesSent: 5, rttMs: 38),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(prefer), same(previous));
    expect(find.text(captions.last).hitTestable(), findsOneWidget);
    expect(find.textContaining(captions[14]), findsNothing);
    final compact = find.byKey(const ValueKey('skydive-messages-box'));
    expect(tester.getSize(compact).height, lessThan(104));
    expect(find.descendant(of: compact, matching: find.byIcon(AppIcons.generating)), findsNothing);
    expect(find.descendant(of: compact, matching: find.byIcon(AppIcons.steer)), findsNothing);
    expect(tester.getTopLeft(find.text(captions.last)).dx, tester.getTopLeft(compact).dx);
    await tester.tap(find.byKey(const ValueKey('skydive-history-toggle')));
    await tester.pumpAndSettle();
    final timeline = find.byKey(const ValueKey('skydive-history'));
    expect(find.descendant(of: timeline, matching: find.byType(Icon)), findsNothing);
    expect(tester.getTopLeft(find.text(captions.last)).dx, tester.getTopLeft(timeline).dx);
    expect(find.textContaining(captions[14]).hitTestable(), findsOneWidget);
    await tester.drag(timeline, const Offset(0, 170));
    await tester.pumpAndSettle();
    events.add(const SkydiveLabelEvent(text: '预计还能使用 2 小时 10 分钟', streaming: false, labelId: 'label_15'));
    await tester.pumpAndSettle();
    expect(find.text('预计还能使用 2 小时 10 分钟').hitTestable(), findsNothing);
    await tester.tap(find.text('回到最新'));
    await tester.pumpAndSettle();
    expect(find.text('预计还能使用 2 小时 10 分钟').hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('skydive-history-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('预计还能使用 2 小时 10 分钟').hitTestable(), findsOneWidget);
    expect(find.textContaining(captions[14]), findsNothing);

    events.add(const SkydiveSafetyEvent(code: 'blocked', reason: '需要手动操作', canHandoff: true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移到主屏接管'));
    await tester.pumpAndSettle();
    expect(find.text('未能移到主屏，请重试'), findsOneWidget);
    expect(find.byKey(const ValueKey('skydive-stop-button')).hitTestable(), findsOneWidget);

    // The numbers are for whoever goes looking.
    await _openMore(tester);
    expect(find.textContaining('100 帧'), findsOneWidget);
  });

  testWidgets('smart UI assistance follows the selected display and is fixed for a running session', (tester) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream);
    await _pumpLab(
      tester,
      channel: channel,
      voice: _LabFakeVoiceBridge(VoicePermission.granted),
      creds: const SkydiveCredentials(accessToken: 'tok_lab', accountId: 'acct_lab', expiresAt: 9999999999),
    );
    final toggle = find.byKey(const ValueKey('skydive-ui-context-switch'));
    await tester.tap(find.text('打开设置查看电池'));
    await tester.pumpAndSettle();

    for (final (mode, enabled) in [('background_virtual', false), ('main_a11y', true), ('main_privileged', false)]) {
      await tester.tap(find.byKey(const ValueKey('skydive-capture-mode-row')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('skydive-mode-$mode')));
      await tester.pumpAndSettle();
      await _openMore(tester);
      expect(find.textContaining('只随你的文字指令'), findsOneWidget);
      expect(tester.widget<Switch>(toggle).value, !enabled);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggle).value, enabled);
      Navigator.of(tester.element(toggle)).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('skydive-start-button')));
      await settlePhone(tester);
      if (mode == 'background_virtual') {
        await tester.tap(find.text('计算器'));
        await settlePhone(tester);
      }
      expect(channel.starts.last['initialPackage'], mode == 'background_virtual' ? 'example.calc' : null);
      expect(channel.starts.last['captureMode'], mode);
      expect(channel.starts.last['uiContext'], enabled);
      await _openMore(tester);
      expect(tester.widget<Switch>(toggle).onChanged, isNull);
      Navigator.of(tester.element(toggle)).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('skydive-stop-button')));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('the non-disruptive mode is one tap from the choice of screen, set up or not', (tester) async {
    await _pumpLab(
      tester,
      channel: _LabFakeChannel(const Stream<SkydiveEvent>.empty()),
      voice: _LabFakeVoiceBridge(VoicePermission.granted),
      creds: const SkydiveCredentials(accessToken: 'tok_lab', accountId: 'acct_lab', expiresAt: 9999999999),
    );
    await tester.tap(find.byKey(const ValueKey('skydive-capture-mode-row')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('skydive-dnd-row')));
    await tester.pumpAndSettle();
    expect(find.byType(PhoneDndPage), findsOneWidget);
    expect(find.byKey(const ValueKey('skydive-dnd-row')), findsNothing);
  });

  testWidgets('pointer and phone edge glow can be changed separately from drawing', (tester) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    await _pumpLab(
      tester,
      channel: _LabFakeChannel(events.stream),
      voice: _LabFakeVoiceBridge(VoicePermission.granted),
      creds: const SkydiveCredentials(accessToken: 'test', accountId: 'demo', planType: 'plus', expiresAt: 9999999999),
    );
    bool on(String name) => _toggle(tester, 'skydive-$name-switch').toggled!;
    expect(on('pointer'), isTrue);
    final glow = on('edge-glow');
    await tester.tap(find.byKey(const ValueKey('skydive-pointer-switch')));
    await tester.pumpAndSettle();
    expect(on('pointer'), isFalse);
    expect(on('edge-glow'), glow);
    await tester.tap(find.byKey(const ValueKey('skydive-edge-glow-switch')));
    await tester.pumpAndSettle();
    expect(on('edge-glow'), !glow);
    expect(on('drawing'), isTrue);
  });

  testWidgets('how the pointer gets about is a choice while there is a pointer on this screen', (tester) async {
    SharedPreferences.setMockInitialValues({'skydive_capture_mode_v1': 'main_a11y'});
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    await _pumpLab(
      tester,
      channel: _LabFakeChannel(events.stream),
      voice: _LabFakeVoiceBridge(VoicePermission.granted),
      creds: const SkydiveCredentials(accessToken: 'test', accountId: 'demo', planType: 'plus', expiresAt: 9999999999),
    );
    final pill = find.byKey(const ValueKey('skydive-pointer-pill')).hitTestable();
    bool glides() => tester.widget<SegmentedPill<bool>>(find.byKey(const ValueKey('skydive-pointer-pill'))).selected;
    expect(pill, findsOneWidget);
    expect(glides(), isTrue);
    await tester.tap(find.text('速度优先'));
    await tester.pumpAndSettle();
    expect(glides(), isFalse);
    expect((await SharedPreferences.getInstance()).getBool('skydive_pointer_glides_v1'), isFalse);
    await tester.tap(find.byKey(const ValueKey('skydive-pointer-switch')));
    await tester.pumpAndSettle();
    expect(pill, findsNothing);
  });

  testWidgets('motion keeps the stop control available and captions stationary as text finalizes', (tester) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream);
    await _startPhoneSession(tester, channel, Brightness.light, animations: true);
    events.add(const SkydivePhaseEvent(phase: 'streaming'));
    events.add(const SkydiveLabelEvent(text: '正在查看电池用量', streaming: true, labelId: 'battery'));
    await settlePhone(tester);
    await tester.pump(AppMotion.standard);
    final caption = find.text('正在查看电池用量');
    final original = tester.getRect(caption);
    events.add(const SkydiveLabelEvent(text: '正在查看电池用量', labelId: 'battery'));
    await settlePhone(tester);
    expect(tester.getRect(caption), original);

    events.add(const SkydiveConfirmRequestEvent(commandId: 'approve', prompt: '是否启用省电模式？'));
    await tester.pump();
    await tester.pump(AppMotion.press);
    final stop = find.byKey(const ValueKey('skydive-stop-button'));
    expect(stop.hitTestable(), findsOneWidget);
    await tester.tap(stop);
    await settlePhone(tester);
    expect(channel.stopCalls, 1);
    expect(find.byKey(const ValueKey('skydive-confirm-card')), findsNothing);
    expect(find.byKey(const ValueKey('skydive-start-button')).hitTestable(), findsOneWidget);
  });

  testWidgets('Stop follows into the bar once its own key has scrolled away', (tester) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream);
    await _startPhoneSession(tester, channel, Brightness.light, size: const Size(390, 340));
    final pinned = find.byKey(const ValueKey('skydive-stop-pinned'));
    expect(pinned, findsNothing);
    await tester.dragFrom(const Offset(195, 320), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(pinned.hitTestable(), findsOneWidget);
    await tester.tap(pinned);
    await settlePhone(tester);
    expect(channel.stopCalls, 1);
    expect(pinned, findsNothing);
  });

  testWidgets('a double tap on Start does not also stop', (tester) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream);
    await _pumpLab(
      tester,
      channel: channel,
      voice: _LabFakeVoiceBridge(VoicePermission.granted),
      creds: const SkydiveCredentials(accessToken: 'tok', accountId: 'acct', planType: 'plus', expiresAt: 9999999999),
    );
    await tester.tap(find.text('打开设置查看电池'));
    await tester.pumpAndSettle();
    final spot = tester.getCenter(find.byKey(const ValueKey('skydive-start-button')));
    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 100));
    expect(channel.starts, hasLength(1));
    expect(channel.stopCalls, 0);
    await settlePhone(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byKey(const ValueKey('skydive-stop-button')));
    await settlePhone(tester);
    expect(channel.stopCalls, 1);
  });

  testWidgets('start and probe explain a forbidden handshake without assuming the plan is at fault', (tester) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    final channel = _LabFakeChannel(events.stream)
      ..startResult = const SkydiveStartResult(ok: false, errorCode: 'forbidden', errorMessage: 'invalid_request_error')
      ..probeResult = const SkydiveProbeResult(
        ok: false,
        errorCode: 'forbidden',
        errorMessage: 'invalid_request_error',
      );
    final voice = _LabFakeVoiceBridge(VoicePermission.granted);
    await _pumpLab(
      tester,
      channel: channel,
      voice: voice,
      creds: const SkydiveCredentials(accessToken: 'tok', accountId: 'acct', expiresAt: 9999999999),
    );
    await tester.tap(find.byKey(const ValueKey('skydive-start-button')));
    await settlePhone(tester);
    expect(voice.requestCount, 0);
    expect(find.textContaining('服务器拒绝了连接（403）'), findsOneWidget);
    await _openMore(tester);
    await tester.tap(find.text('自检'));
    await settlePhone(tester);
    expect(find.textContaining('forbidden · invalid_request_error'), findsOneWidget);
    expect(find.textContaining('客户端版本、账号权限或所在地区'), findsOneWidget);
    expect(find.textContaining('请检查套餐'), findsNothing);
    channel.probeResult = const SkydiveProbeResult(ok: false, errorCode: 'unauthorized');
    await tester.tap(find.text('自检'));
    await settlePhone(tester);
    expect(find.textContaining('登录已失效'), findsOneWidget);
    expect(find.textContaining('服务器拒绝了连接（403）'), findsNothing);
    expect(voice.requestCount, 0);
  });

  testWidgets('the connection test shows its result where it was asked for', (tester) async {
    final events = StreamController<SkydiveEvent>.broadcast();
    addTearDown(events.close);
    await _pumpLab(
      tester,
      channel: _LabFakeChannel(events.stream),
      voice: _LabFakeVoiceBridge(VoicePermission.granted),
      animations: true,
      creds: const SkydiveCredentials(accessToken: 'tok', accountId: 'acct', planType: 'plus', expiresAt: 9999999999),
    );
    // The small screen is still playing: settle by the clock.
    Future<void> pass() async {
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    await tester.tap(find.byKey(const ValueKey('skydive-more-row')));
    await pass();
    await tester.tap(find.text('自检'));
    await pass();
    expect(find.text('连接正常'), findsOneWidget);
    expect(find.textContaining('sd_probe_1'), findsOneWidget);
  });
}
