// A screenshot tool, not a test: the Skydive lab in every state it can be in, light and
// dark, as PNGs to be judged by eye, plus strips of its transitions frame by frame.
//
//   DSH_TEST_FONT_DIR=<fonts> DSH_SKYDIVE_GALLERY_OUT=<folder> \
//     flutter test --no-pub test/phone/skydive_gallery_dump_test.dart

import 'dart:io';
import 'dart:ui' as ui;

import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/skydive_state.dart';
import 'package:dsh_app/ui/phone/skydive/skydive_lab_page.dart';
import 'package:dsh_app/ui/theme/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import 'harness.dart';
import 'support.dart';

final _out = Platform.environment['DSH_SKYDIVE_GALLERY_OUT'];

class _Lab extends SkydiveController {
  _Lab(this.initial);

  final SkydiveState initial;

  @override
  SkydiveState build() => initial;

  void show(SkydiveState next) => state = next;

  @override
  Future<void> refreshStatus() async {}

  @override
  Future<bool> startSession({
    required String prompt,
    String? initialPackage,
    bool once = false,
    int? maxDurationSec,
  }) async {
    state = connecting;
    return true;
  }

  @override
  Future<bool> stopSession() async {
    state = stopped;
    return true;
  }

  @override
  Future<VoicePermission> setVoiceEnabled(bool enabled) async {
    state = state.copyWith(voiceEnabled: enabled);
    return VoicePermission.granted;
  }
}

SkydiveNativeStatus _native({bool privileged = true, bool a11y = true, bool overlay = true}) => SkydiveNativeStatus(
  ready: true,
  privilegedMode: privileged ? 'shizuku' : 'off',
  privilegedReady: privileged,
  a11yConnected: a11y,
  recommendedStreamWidth: 480,
  recommendedStreamHeight: 1056,
  micPermissionGranted: true,
  overlayMode: overlay ? 'accessibility' : 'none',
  overlayAvailable: overlay,
);

const _creds = SkydiveCredentials(
  accessToken: 'tok',
  accountId: 'acct_lab',
  email: 'chimney@example.com',
  planType: 'plus',
  expiresAt: 1798000000,
);

const _free = SkydiveCredentials(
  accessToken: 'tok',
  accountId: 'acct_lab',
  email: 'a.very.long.name.for.an.account@some-long-domain.example.com',
  planType: 'free',
  expiresAt: 1798000000,
);

final signedOut = SkydiveState(loaded: true, nativeStatus: _native());
final ready = SkydiveState(loaded: true, credentials: _creds, nativeStatus: _native());
final voice = ready.copyWith(voiceEnabled: true, speed: SkydiveSpeed.ultrafast, reasoning: SkydiveReasoning.high);

SkydiveMessage _say(String text, {String role = 'assistant', int minute = 20, bool streaming = false}) =>
    SkydiveMessage(
      id: '$role$text',
      role: role,
      text: text,
      at: DateTime(2026, 12, 21, 18, minute),
      streaming: streaming,
    );

final connecting = ready.copyWith(
  sessionActive: true,
  phase: 'connecting',
  messages: [_say('打开设置查看电池', role: 'user')],
);

final _talk = [
  _say('打开设置查看电池', role: 'user'),
  _say('已经打开系统设置'),
  _say('正在向下找“电池”', minute: 21),
  _say('当前电量 82%，正在看耗电排行，上次充电到现在用了 7 小时', minute: 21, streaming: true),
];

final running = ready.copyWith(
  sessionActive: true,
  phase: 'streaming',
  messages: _talk,
  drawingCount: 3,
  telemetry: const SkydiveTelemetry(
    fps: 19.6,
    width: 480,
    height: 1056,
    framesSent: 1284,
    rttMs: 42,
    topPackage: 'com.android.settings',
  ),
  actions: _actions,
);

final _actions = [
  SkydiveActionLogEntry(
    commandType: 'tap',
    summary: '(240, 612)',
    status: 'succeeded',
    at: DateTime(2026, 12, 21, 18, 21, 9),
  ),
  SkydiveActionLogEntry(
    commandType: 'swipe',
    summary: '(240, 900) → (240, 300)',
    status: 'succeeded',
    at: DateTime(2026, 12, 21, 18, 21, 4),
  ),
  SkydiveActionLogEntry(
    commandType: 'input_text',
    summary: '电池',
    status: 'failed',
    code: 'no_focus',
    at: DateTime(2026, 12, 21, 18, 20, 58),
  ),
  SkydiveActionLogEntry(
    commandType: 'open_app',
    summary: 'com.android.settings',
    status: 'succeeded',
    at: DateTime(2026, 12, 21, 18, 20, 51),
  ),
];

final live = running.copyWith(voiceEnabled: true, activeVoiceEnabled: true);
final confirming = live.copyWith(
  micMuted: true,
  pendingConfirm: const SkydivePendingConfirm(commandId: 'c', prompt: '是否开启省电模式？开启后，后台同步会暂停。'),
);
final paused = running.copyWith(
  phase: 'paused_safety',
  safetyAlert: const SkydiveSafetyEvent(
    code: 'payment',
    reason: '这一页会花钱，需要你自己操作',
    packageName: 'com.eg.android.AlipayGphone',
    paused: true,
    canHandoff: true,
  ),
);
final reconnecting = running.copyWith(phase: 'reconnecting', reconnectNotice: '网络波动，正在自动重连（2/5）…');
final stopped = ready.copyWith(
  phase: 'stopped',
  lastStopReason: 'user_stopped',
  messages: [for (final m in _talk) m],
  actions: _actions,
  telemetry: running.telemetry,
);
final failed = ready.copyWith(phase: 'failed', lastError: 'webrtc_failed: 实时通道没有建立');
final needsSetup = SkydiveState(
  loaded: true,
  credentials: _creds,
  nativeStatus: _native(privileged: false, a11y: false, overlay: false),
);

void main() {
  group('skydive gallery', skip: _out == null ? 'set DSH_SKYDIVE_GALLERY_OUT=<folder> to render the PNGs' : false, () {
    setUpAll(() async {
      await loadGoldenFonts();
      Directory(_out!).createSync(recursive: true);
    });
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Future<void> run(WidgetTester tester, int milliseconds) async {
      for (var passed = 0; passed < milliseconds; passed += 16) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    late GlobalKey boundaryKey;
    Future<ui.Image> grab(WidgetTester tester, {double ratio = 2}) async {
      final boundary = boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await tester.runAsync(() => boundary.toImage(pixelRatio: ratio)))!;
    }

    Future<void> save(WidgetTester tester, String name, ui.Image image) async {
      await tester.runAsync(() async {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        await File('$_out/$name.png').writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
      });
    }

    Future<void> open(
      WidgetTester tester,
      SkydiveState state, {
      required Brightness brightness,
      Size size = const Size(390, 844),
      double textScale = 1,
      bool animations = true,
    }) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = size * 2;
      tester.view.padding = const FakeViewPadding(top: 32 * 2, bottom: 24 * 2);
      tester.view.viewPadding = const FakeViewPadding(top: 32 * 2, bottom: 24 * 2);
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      FakePhoneNative().install();
      addTearDown(removePhoneNative);
      final runtime = PhoneTestRuntime(const LocalRuntimeState(loaded: true, status: runningRuntime));
      boundaryKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: goldenApp(
            home: const AppMotionScope(fluid: true, textShimmer: true, child: SkydiveLabPage()),
            animations: animations,
            brightness: brightness,
            overrides: [...phoneOverrides(runtime), skydiveStateProvider.overrideWith(() => _Lab(state))],
          ),
        ),
      );
      await settlePhone(tester);
      await run(tester, 900);
    }

    void show(WidgetTester tester, SkydiveState next) {
      final container = ProviderScope.containerOf(tester.element(find.byType(SkydiveLabPage)));
      (container.read(skydiveStateProvider.notifier) as _Lab).show(next);
    }

    for (final brightness in Brightness.values) {
      void shot(
        String name,
        SkydiveState state, {
        Size size = const Size(390, 844),
        double textScale = 1,
        Future<void> Function(WidgetTester tester)? act,
      }) {
        testWidgets('$name ${brightness.name}', (tester) async {
          await open(tester, state, brightness: brightness, size: size, textScale: textScale);
          await act?.call(tester);
          await save(tester, '$name-${brightness.name}', await grab(tester));
          await tester.pumpWidget(const SizedBox());
          expect(tester.takeException(), isNull);
        });
      }

      shot('1-signed-out', signedOut);
      // Late enough for the small screen to have everything on it.
      shot('2-ready', ready, act: (tester) => run(tester, 3600));
      shot(
        '2-ready-typed',
        ready,
        act: (tester) async {
          await tester.enterText(find.byType(TextField).first, '打开设置查看电池');
          FocusManager.instance.primaryFocus?.unfocus();
          await run(tester, 600);
        },
      );
      shot('2-ready-voice', voice);
      shot('2-ready-setup', needsSetup);
      shot('2-ready-free', ready.copyWith(credentials: _free));
      shot('3-connecting', connecting);
      shot('4-running', running);
      shot('4-running-voice', live);
      shot('4-confirm', confirming);
      shot('4-paused', paused);
      shot('4-reconnecting', reconnecting);
      shot('5-stopped', stopped);
      shot('5-failed', failed);
      shot('6-big-text', ready, textScale: 1.3);
      shot('6-narrow', voice, size: const Size(360, 760));
      shot('6-narrow-big', confirming, size: const Size(360, 760), textScale: 1.3);
      shot('8-full-page', stopped, size: const Size(390, 1900));

      shot(
        '7-sheet-mode',
        ready,
        act: (tester) async {
          await tester.tap(find.byKey(const ValueKey('skydive-capture-mode-row')));
          await run(tester, 900);
        },
      );
      shot(
        '7-sheet-account',
        ready,
        act: (tester) async {
          await tester.tap(find.byKey(const ValueKey('skydive-account-row')));
          await run(tester, 900);
        },
      );
      shot(
        '7-sheet-more',
        stopped,
        act: (tester) async {
          await tester.ensureVisible(find.byKey(const ValueKey('skydive-more-row')));
          await tester.pump();
          await tester.tap(find.byKey(const ValueKey('skydive-more-row')));
          await run(tester, 900);
        },
      );
      shot(
        '7-sheet-paste',
        signedOut,
        act: (tester) async {
          await tester.tap(find.text('粘贴回调链接'));
          await run(tester, 900);
        },
      );
    }

    // ── Strips: one transition, frame by frame ──

    void strip(
      String name,
      SkydiveState from,
      Future<void> Function(WidgetTester tester) act, {
      List<int> at = const [0, 60, 120, 200, 300, 450, 700],
      Brightness brightness = Brightness.light,
    }) {
      testWidgets('strip $name', (tester) async {
        await open(tester, from, brightness: brightness);
        await act(tester);
        await tester.pump();
        final frames = <ui.Image>[];
        var clock = 0;
        for (final t in at) {
          while (clock < t) {
            await tester.pump(const Duration(milliseconds: 10));
            clock += 10;
          }
          frames.add(await grab(tester, ratio: 1));
        }
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        var x = 0.0;
        for (final frame in frames) {
          canvas.drawImage(frame, Offset(x, 0), Paint());
          x += frame.width + 8;
        }
        final sheet = await tester.runAsync(() => recorder.endRecording().toImage(x.round(), frames.first.height));
        await save(tester, 'strip-$name', sheet!);
        await tester.pumpWidget(const SizedBox());
        expect(tester.takeException(), isNull);
      });
    }

    strip('start', ready, (tester) async {
      await tester.enterText(find.byType(TextField).first, '打开设置查看电池');
      FocusManager.instance.primaryFocus?.unfocus();
      await run(tester, 400);
      show(tester, connecting);
    });
    for (final brightness in Brightness.values) {
      strip(
        'sketch-${brightness.name}',
        ready,
        (tester) async {},
        brightness: brightness,
        at: const [
          0, 200, 400, 600, 900, 1300, 1700, 2100, 2500, 3200, 5150, 5300, 6000, 6900, //
        ],
      );
    }
    strip(
      'pointer',
      ready.copyWith(captureMode: SkydiveCaptureMode.mainA11y),
      (tester) async => show(tester, ready.copyWith(captureMode: SkydiveCaptureMode.mainA11y, pointerGlides: false)),
    );
    strip(
      'mode',
      ready,
      (tester) async => show(
        tester,
        ready.copyWith(captureMode: SkydiveCaptureMode.mainA11y, voiceEnabled: true, speed: SkydiveSpeed.ultrafast),
      ),
    );
    strip('say', live, (tester) async => show(tester, live.copyWith(messages: [..._talk, _say('地图占了 22%，排在第一')])));
    strip('confirm', live, (tester) async => show(tester, confirming));
    strip('stop', running, (tester) async => show(tester, stopped));
  });
}
