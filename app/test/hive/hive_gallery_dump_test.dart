// A screenshot tool, not a test: the hive, its panel and a room over an hour of sample
// work (hive_sample.dart), light and dark, as PNGs to be judged by eye.
//
//   DSH_TEST_FONT_DIR=<fonts> DSH_HIVE_GALLERY_OUT=<folder> \
//     flutter test --no-pub test/hive/hive_gallery_dump_test.dart

import 'dart:io';
import 'dart:ui' as ui;

import 'package:dsh_app/state/agent_backend_state.dart' show agentNewChatCwdProvider;
import 'package:dsh_app/state/agent_known_state.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/hive_talk_style.dart';
import 'package:dsh_app/ui/chat/dock/dock_stack.dart';
import 'package:dsh_app/ui/common/side_insets.dart';
import 'package:dsh_app/ui/hive/hive_bits.dart';
import 'package:dsh_app/ui/hive/hive_map.dart';
import 'package:dsh_app/ui/hive/hive_page.dart';
import 'package:dsh_app/ui/hive/hive_recipient.dart';
import 'package:dsh_app/ui/hive/hive_timeline.dart';
import 'package:dsh_app/ui/hive/room_page.dart';
import 'package:dsh_app/ui/hive/room_talk.dart';
import 'package:dsh_app/ui/hive/second_look_sheet.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';
import 'hive_sample.dart';

final _out = Platform.environment['DSH_HIVE_GALLERY_OUT'];

class _More extends Notifier<int> {
  @override
  int build() => 0;

  void tell() => state++;
}

class _Known extends KnownAgents {
  @override
  List<KnownAgent> build() => const [
    KnownAgent(id: 'claude', label: 'Claude Code'),
    KnownAgent(id: 'codex', label: 'Codex'),
    KnownAgent(id: 'acp:agy', label: 'Antigravity'),
  ];
}

/// How much more has happened since the page opened.
final _more = NotifierProvider<_More, int>(_More.new);

void main() {
  group('hive gallery', skip: _out == null ? 'set DSH_HIVE_GALLERY_OUT=<folder> to render the PNGs' : false, () {
    // The deck over the composer remembers whether it is folded.
    setUp(() => SharedPreferences.setMockInitialValues({}));
    setUpAll(() async {
      await loadTestFonts();
      Directory(_out!).createSync(recursive: true);
    });

    for (final brightness in Brightness.values) {
      Widget app(
        Widget home,
        GlobalKey key, {
        bool quiet = false,
        List<HiveSource> Function()? sources,
        List<HiveSource> Function(int more)? live,
        double scale = 1,
        bool still = false,
        HiveTalkStyle? style,
      }) => RepaintBoundary(
        key: key,
        child: ProviderScope(
          overrides: [
            hiveSourcesProvider.overrideWith(
              (ref) =>
                  live?.call(ref.watch(_more)) ?? sources?.call() ?? hiveSample(quiet: quiet, more: ref.watch(_more)),
            ),
            knownAgentsProvider.overrideWith(_Known.new),
            hiveClockProvider.overrideWithValue(() => hiveNow),
            if (style != null) hiveTalkStyleProvider.overrideWithBuild((ref, notifier) => style),
            agentNewChatCwdProvider.overrideWithValue('/work/dsh-app'),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: testTheme(brightness),
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale), disableAnimations: still),
              child: MirroredSideInsets(child: child!),
            ),
            home: home,
          ),
        ),
      );

      Future<void> ready(WidgetTester tester) async {
        await pumpFrames(tester, 12);
        await tester.runAsync(() async {
          for (final element in find.byType(Image).evaluate().toList()) {
            await precacheImage((element.widget as Image).image, element);
          }
        });
        await pumpFrames(tester, 40);
      }

      Future<void> save(WidgetTester tester, ui.Image image, String name) => tester.runAsync(() async {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        await File('$_out/$name-${brightness.name}.png').writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
      });

      void shot(
        String name,
        Widget home, {
        bool quiet = false,
        List<HiveSource> Function()? sources,
        Size size = const Size(390, 844),
        double scale = 1,
        bool still = false,
        HiveTalkStyle? style,
        Future<void> Function(WidgetTester tester)? act,
      }) {
        testWidgets('$name ${brightness.name}', (tester) async {
          usePhoneView(tester);
          // Shades as they are, not as the solid shapes tests put in their place.
          debugDisableShadows = false;
          tester.view.physicalSize = size * 2;
          mockClipboard(tester);
          final key = GlobalKey();
          await tester.pumpWidget(
            app(home, key, quiet: quiet, sources: sources, scale: scale, still: still, style: style),
          );
          await ready(tester);
          await act?.call(tester);
          final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          late ui.Image image;
          await tester.runAsync(() async => image = await boundary.toImage(pixelRatio: 2));
          await save(tester, image, name);
          debugDisableShadows = true;
          expect(tester.takeException(), isNull);
        });
      }

      /// A strip of moments, [at] milliseconds after [act], of the part [crop] of the page.
      /// [reopen]: the page is opened anew first, its pictures already read.
      void film(
        String name,
        Widget home, {
        required List<int> at,
        required Rect crop,
        bool reopen = false,
        List<HiveSource> Function(int more)? live,
        Future<void> Function(WidgetTester tester)? before,
        Future<void> Function(WidgetTester tester)? act,
        int across = 6,
      }) {
        testWidgets('film-$name ${brightness.name}', (tester) async {
          usePhoneView(tester);
          debugDisableShadows = false;
          final key = GlobalKey();
          await tester.pumpWidget(app(home, key, live: live));
          await ready(tester);
          if (reopen) {
            await tester.pumpWidget(const SizedBox());
            await tester.pump(const Duration(milliseconds: 100));
            await tester.pumpWidget(app(home, key, live: live));
            await tester.pump();
          }
          await before?.call(tester);
          await act?.call(tester);
          final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final frames = <ui.Image>[];
          var now = 0;
          for (final moment in at) {
            while (now < moment) {
              await tester.pump(const Duration(milliseconds: 8));
              now += 8;
            }
            await tester.runAsync(() async => frames.add(await boundary.toImage(pixelRatio: 1.5)));
          }
          final rows = (frames.length / across).ceil(), cell = Size(crop.width * 1.5, crop.height * 1.5);
          final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
          final whole = Size(across * (cell.width + 6), rows * (cell.height + 24));
          canvas.drawRect(Offset.zero & whole, Paint()..color = const Color(0xFF888888));
          for (final (index, frame) in frames.indexed) {
            final to = Offset(index % across * (cell.width + 6), index ~/ across * (cell.height + 24));
            canvas.drawImageRect(
              frame,
              Rect.fromLTWH(crop.left * 1.5, crop.top * 1.5, cell.width, cell.height),
              (to + const Offset(0, 22)) & cell,
              Paint(),
            );
            TextPainter(
                text: TextSpan(
                  text: '${at[index]} ms',
                  style: const TextStyle(fontSize: 16, color: Colors.white, fontFamily: cjkFamily),
                ),
                textDirection: TextDirection.ltr,
              )
              ..layout()
              ..paint(canvas, to + const Offset(6, 1));
          }
          late ui.Image image;
          await tester.runAsync(
            () async => image = await recorder.endRecording().toImage(whole.width.round(), whole.height.round()),
          );
          await save(tester, image, 'film-$name');
          debugDisableShadows = true;
          expect(tester.takeException(), isNull);
        });
      }

      Future<void> run(WidgetTester tester, int milliseconds) async {
        for (var passed = 0; passed < milliseconds; passed += 16) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      Future<void> tell(WidgetTester tester) async => ProviderScope.containerOf(
        tester.element(find.byWidgetPredicate((widget) => widget is HivePage || widget is RoomPage).first),
      ).read(_more.notifier).tell();
      Future<void> pull(WidgetTester tester) async {
        // To the left, from the middle of the page.
        final finger = await tester.startGesture(const Offset(300, 400));
        for (var i = 0; i < 12; i++) {
          await finger.moveBy(const Offset(-16, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await finger.up();
      }

      const map = Rect.fromLTWH(0, 80, 390, 370);
      film(
        'open',
        const HivePage(),
        reopen: true,
        crop: map,
        at: const [0, 80, 160, 240, 340, 440, 560, 700, 860, 1040, 1300, 1700],
      );
      film(
        'pick',
        const HivePage(),
        crop: const Rect.fromLTWH(0, 60, 390, 784),
        at: const [0, 64, 128, 200, 300, 420, 600, 900],
        across: 8,
        act: (tester) async {
          final map = tester.widget<HiveMap>(find.byType(HiveMap));
          map.onPick!(map.model.cells.values.firstWhere((cell) => cell.agent == 'codex').id);
        },
      );
      film(
        'say',
        const HivePage(),
        crop: map,
        at: const [40, 160, 300, 440, 600, 760, 900, 1060, 1240, 1500, 1900, 2400],
        act: tell,
      );
      film(
        'done',
        const HivePage(),
        crop: map,
        at: const [40, 200, 360, 520, 700, 900, 1120, 1360, 1700, 2100, 2500, 3000],
        before: (tester) async {
          await tell(tester);
          await run(tester, 5200);
        },
        act: tell,
      );
      const talk = Rect.fromLTWH(0, 380, 390, 464), page = Rect.fromLTWH(0, 0, 390, 844);
      List<HiveSource> talking(int more) => hiveSampleTalk(more: more);
      film(
        'room-say',
        const RoomPage(room: 'r4'),
        live: talking,
        crop: talk,
        at: const [0, 64, 128, 200, 280, 380, 520, 800],
        across: 8,
        act: tell,
      );
      film(
        'room-goes-on',
        const RoomPage(room: 'r4'),
        live: talking,
        crop: talk,
        at: const [0, 64, 128, 200, 280, 380, 520, 800],
        across: 8,
        before: (tester) async {
          await tell(tester);
          await run(tester, 1200);
        },
        act: tell,
      );
      film(
        'room-done',
        const RoomPage(room: 'r4'),
        live: talking,
        crop: talk,
        at: const [0, 120, 240, 360, 480, 600, 720, 840, 960, 1100, 1300, 1700],
        across: 6,
        before: (tester) async {
          for (var i = 0; i < 2; i++) {
            await tell(tester);
            await run(tester, 1200);
          }
        },
        act: tell,
      );
      // The deck over the composer as who is at work goes and comes, and as its cards change places.
      const deck = Rect.fromLTWH(0, 690, 390, 80);
      const steps = [0, 16, 32, 48, 64, 80, 104, 128, 152, 176, 200, 224, 256, 288, 320, 360, 400, 480];
      film(
        'dock-goes',
        const RoomPage(room: 'r4'),
        live: talking,
        crop: deck,
        at: steps,
        across: 3,
        before: (tester) async {
          for (var i = 0; i < 2; i++) {
            await tell(tester);
            await run(tester, 1200);
          }
        },
        act: tell,
      );
      film(
        'dock-comes',
        const RoomPage(room: 'r4'),
        live: (more) => hiveSampleTalk(more: more == 0 ? 3 : 0),
        crop: deck,
        at: steps,
        across: 3,
        act: tell,
      );
      film(
        'dock-turns',
        const RoomPage(room: 'r1'),
        crop: deck,
        at: steps,
        across: 3,
        act: (tester) => tester.fling(find.byType(DockStack), const Offset(0, -40), 900),
      );
      film(
        'room-files',
        const RoomPage(room: 'r4'),
        live: talking,
        crop: talk,
        at: const [0, 48, 96, 160, 240, 340, 460, 700],
        across: 8,
        act: (tester) => tester.tap(find.text('3 个文件')),
      );
      film(
        'room-dock',
        const RoomPage(room: 'r1'),
        crop: talk,
        at: const [0, 48, 96, 160, 240, 340, 460, 700],
        across: 8,
        before: (tester) async {
          await tester.tap(find.text('编辑 login_test.dart'), warnIfMissed: false);
          await run(tester, 900);
        },
        act: (tester) => tester.tap(find.text('编辑 login_test.dart')),
      );
      film(
        'room-side',
        const RoomPage(room: 'r1'),
        crop: page,
        at: const [0, 48, 96, 160, 240, 340, 460, 700],
        across: 8,
        act: (tester) => tester.tap(find.text('登录重构')),
      );
      // Both ways the talk may be set, over the same rooms.
      for (final style in HiveTalkStyle.values) {
        final name = '13-${style.name}';
        shot('$name-login', const RoomPage(room: 'r1'), style: style);
        shot(
          '$name-login-named',
          const RoomPage(room: 'r1'),
          sources: () => hiveSample(named: true),
          style: style,
        );
        shot(
          '$name-export',
          const RoomPage(room: 'r4'),
          sources: hiveSampleTalk,
          style: style,
        );
        shot(
          '$name-export-above',
          const RoomPage(room: 'r4'),
          sources: hiveSampleTalk,
          style: style,
          act: (tester) async {
            await tester.drag(find.byType(RoomTalk), const Offset(0, 620));
            await run(tester, 900);
          },
        );
        shot(
          '$name-export-over',
          const RoomPage(room: 'r4'),
          sources: () => hiveSampleTalk(more: 4),
          style: style,
        );
        shot(
          '$name-each',
          const RoomPage(room: 'r7'),
          sources: () => hiveSampleEach(over: true),
          style: style,
        );
        shot(
          '$name-across',
          const RoomPage(room: 'r9'),
          sources: hiveSampleAcross,
          style: style,
        );
        shot(
          '$name-large',
          const RoomPage(room: 'r4'),
          sources: hiveSampleTalk,
          scale: 1.6,
          style: style,
        );
        shot(
          '$name-360',
          const RoomPage(room: 'r4'),
          sources: hiveSampleTalk,
          size: const Size(360, 740),
          style: style,
        );
      }
      shot('11-talk', const RoomPage(room: 'r4'), sources: hiveSampleTalk);
      shot(
        '11-talk-above',
        const RoomPage(room: 'r4'),
        sources: hiveSampleTalk,
        act: (tester) async {
          await tester.drag(find.byType(RoomTalk), const Offset(0, 620));
          await run(tester, 900);
        },
      );
      shot('11-talk-over', const RoomPage(room: 'r4'), sources: () => hiveSampleTalk(more: 4));
      shot(
        '11-talk-unread',
        const RoomPage(room: 'r1'),
        act: (tester) async {
          await tester.drag(find.byType(RoomTalk), const Offset(0, 420));
          await run(tester, 900);
          for (var i = 0; i < 3; i++) {
            await tell(tester);
            await run(tester, 300);
          }
          await run(tester, 900);
        },
      );
      shot('1-hive', const HivePage());
      shot('1-hive-360', const HivePage(), size: const Size(360, 740));
      shot('1-hive-large', const HivePage(), scale: 1.6);
      shot('1-hive-one', const HivePage(), sources: () => hiveSampleOf(const [1]));
      shot('1-hive-alone', const HivePage(), sources: () => hiveSampleOf(const [4]));
      shot('1-hive-three', const HivePage(), sources: () => hiveSampleOf(const [1, 4, 3]));
      shot('1-hive-four', const HivePage(), sources: () => hiveSampleOf(const [1, 5, 2, 3]));
      shot('1-hive-crowd', const HivePage(), sources: () => hiveSampleOf(const [2, 7, 4, 6, 3]));
      shot('1-hive-none', const HivePage(), sources: () => hiveSampleOf(const [0]));
      shot('1-hive-long', const HivePage(), sources: () => hiveSampleOf(const [1, 3], long: true));
      shot('5-room-360', const RoomPage(room: 'r1'), size: const Size(360, 740));
      shot('5-room-large', const RoomPage(room: 'r1'), scale: 1.6);
      shot('1-hive-quiet', const HivePage(), quiet: true);
      shot(
        '2-flying',
        const HivePage(),
        act: (tester) async {
          await tell(tester);
          await run(tester, 620);
        },
      );
      shot(
        '2-arrived',
        const HivePage(),
        act: (tester) async {
          await tell(tester);
          await tell(tester);
          await run(tester, 1500);
        },
      );
      shot(
        '3-agent',
        const HivePage(),
        act: (tester) async {
          final context = tester.element(find.byType(HiveMap));
          final map = context.widget as HiveMap;
          map.onPick!(map.model.cells.values.firstWhere((cell) => cell.agent == 'codex').id);
          await run(tester, 900);
        },
      );
      shot(
        '3-device',
        const HivePage(),
        act: (tester) async {
          await tester.tap(find.text('书房电脑'));
          await run(tester, 900);
        },
      );
      shot('7-each', const RoomPage(room: 'r7'), sources: hiveSampleEach);
      shot('7-each-over', const RoomPage(room: 'r7'), sources: () => hiveSampleEach(over: true));
      shot('8-across', const HivePage(), sources: hiveSampleAcross);
      shot('8-across-room', const RoomPage(room: 'r9'), sources: hiveSampleAcross);
      shot('8-across-away', const RoomPage(room: 'r9'), sources: () => hiveSampleAcross(away: true));
      shot(
        '8-across-device',
        const HivePage(),
        sources: hiveSampleAcross,
        act: (tester) async {
          await tester.tap(find.text('书房电脑'));
          await run(tester, 900);
        },
      );
      shot(
        '8-across-new',
        const HivePage(),
        sources: hiveSampleAcross,
        act: (tester) async {
          await tester.tap(find.byTooltip('拉一个群'));
          await run(tester, 900);
          await tester.tap(find.text('各想各的'));
          await tester.tap(find.text('DSH').last);
          await run(tester, 900);
        },
      );
      shot(
        '9-look',
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showSecondLookSheet(context, self: 'claude'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
        act: (tester) async {
          await tester.tap(find.text('open'));
          await run(tester, 900);
        },
      );
      shot(
        '4-past',
        const HivePage(),
        act: (tester) async {
          final bar = tester.getRect(find.byType(HiveTimeline));
          final drag = await tester.startGesture(Offset(bar.left + 200, bar.bottom - 20));
          await drag.moveTo(Offset(bar.left + 110, bar.bottom - 20));
          await drag.moveTo(Offset(bar.left + 85, bar.bottom - 20));
          await run(tester, 600);
          await drag.cancel();
          await run(tester, 300);
          addTearDown(() {});
        },
      );
      shot(
        '1-hive-below',
        const HivePage(),
        act: (tester) async {
          await tester.drag(find.byType(HiveTimeline), const Offset(0, -560));
          await run(tester, 900);
        },
      );
      shot('5-room', const RoomPage(room: 'r1'));
      shot('5-room-named', const RoomPage(room: 'r1'), sources: () => hiveSample(named: true));
      shot('1-hive-named', const HivePage(), sources: () => hiveSample(named: true));
      shot('10-ask-hive', const HivePage(), sources: () => hiveSample(asking: true));
      shot('10-ask-room', const RoomPage(room: 'r1'), sources: () => hiveSample(asking: true));
      shot(
        '5-room-task',
        const RoomPage(room: 'r1'),
        act: (tester) async {
          // Folded, the first tap lays the cards out.
          await tester.tap(find.text('编辑 login_test.dart'), warnIfMissed: false);
          await run(tester, 900);
          await tester.tap(find.text('2/5'));
          await run(tester, 600);
          await tester.tap(find.text('补登录测试').first);
          await run(tester, 600);
        },
      );
      shot(
        '5-room-whole',
        const RoomPage(room: 'r1'),
        act: (tester) async {
          await tester.tap(find.textContaining('看原文').first);
          await run(tester, 600);
        },
      );
      shot(
        '5-room-board',
        const RoomPage(room: 'r1'),
        act: (tester) async {
          // Folded, the first tap lays the cards out.
          await tester.tap(find.text('编辑 login_test.dart'), warnIfMissed: false);
          await run(tester, 900);
          await tester.tap(find.text('2/5'));
          await run(tester, 600);
        },
      );
      shot(
        '5-room-live',
        const RoomPage(room: 'r1'),
        act: (tester) async {
          await tester.tap(find.text('编辑 login_test.dart'), warnIfMissed: false);
          await run(tester, 900);
          await tester.tap(find.text('编辑 login_test.dart'));
          await run(tester, 600);
        },
      );
      shot(
        '5-room-to',
        const RoomPage(room: 'r1'),
        act: (tester) async {
          // Held, and slid along the dial to Codex.
          final key = tester.getCenter(find.byType(HiveDial));
          final finger = await tester.startGesture(key);
          await run(tester, 800);
          await finger.moveTo(tester.getCenter(find.bySemanticsLabel('Codex').last));
          await run(tester, 400);
        },
      );
      shot('5-room-plus', const RoomPage(room: 'r1'), sources: hiveSampleFiles);
      shot(
        '5-room-side',
        const RoomPage(room: 'r1'),
        sources: hiveSampleFiles,
        act: (tester) async {
          await pull(tester);
          await run(tester, 900);
        },
      );
      shot(
        '5-room-side-open',
        const RoomPage(room: 'r1'),
        sources: hiveSampleFiles,
        act: (tester) async {
          await pull(tester);
          await run(tester, 900);
          await tester.tap(find.byKey(const ValueKey('room-seat-more-ssh:pc/codex')));
          await run(tester, 600);
        },
      );
      shot(
        '5-room-members',
        const RoomPage(room: 'r1'),
        act: (tester) async {
          await tester.tap(find.byType(HiveDial));
          await run(tester, 900);
        },
      );
      shot('12-wide-hive', const HivePage(), size: const Size(1180, 760));
      shot('12-wide-room', const RoomPage(room: 'r1'), size: const Size(1180, 760));
      shot(
        '12-wide-talk',
        const RoomPage(room: 'r4'),
        size: const Size(1180, 760),
        sources: hiveSampleTalk,
      );
      shot('1-hive-none-large', const HivePage(), sources: () => hiveSampleOf(const [0]), scale: 1.6);
      shot(
        '11-talk-360',
        const RoomPage(room: 'r4'),
        sources: hiveSampleTalk,
        size: const Size(360, 740),
      );
      shot('11-talk-large', const RoomPage(room: 'r4'), sources: hiveSampleTalk, scale: 1.6);
      shot(
        '7-new-360',
        const HivePage(),
        size: const Size(360, 740),
        act: (tester) async {
          await tester.tap(find.byTooltip('拉一个群'));
          await run(tester, 1900);
        },
      );
      shot(
        '7-new-large',
        const HivePage(),
        scale: 1.6,
        act: (tester) async {
          await tester.tap(find.byTooltip('拉一个群'));
          await run(tester, 1900);
        },
      );
      shot(
        '7-new-crowd',
        const HivePage(),
        sources: () => hiveSampleOf(const [2, 7, 4], long: true),
        act: (tester) async {
          await tester.tap(find.byTooltip('拉一个群'));
          await run(tester, 1900);
        },
      );
      shot(
        '5-room-side-below',
        const RoomPage(room: 'r1'),
        sources: hiveSampleFiles,
        act: (tester) async {
          await pull(tester);
          await run(tester, 900);
          await tester.drag(find.text('成员'), const Offset(0, -640));
          await run(tester, 900);
        },
      );
      shot(
        '6-question-side',
        const RoomPage(room: 'r2'),
        act: (tester) async {
          await pull(tester);
          await run(tester, 900);
        },
      );
      shot('6-question', const RoomPage(room: 'r2'));
      shot(
        '7-new',
        const HivePage(),
        act: (tester) async {
          await tester.tap(find.byTooltip('拉一个群'));
          await run(tester, 900);
          expect(find.byType(HiveKey), findsWidgets);
        },
      );
      shot(
        '7-new-more',
        const HivePage(),
        act: (tester) async {
          await tester.tap(find.byTooltip('拉一个群'));
          await run(tester, 900);
          await tester.tap(find.bySemanticsLabel(RegExp('^Codex 更多')).last);
          await run(tester, 400);
        },
      );
      shot(
        '7-new-config',
        const HivePage(),
        act: (tester) async {
          await tester.tap(find.byTooltip('拉一个群'));
          await run(tester, 900);
          await tester.tap(find.bySemanticsLabel(RegExp('^Codex 更多')).last);
          await run(tester, 400);
          await tester.tap(find.byIcon(AppIcons.configure).last);
          await run(tester, 900);
        },
      );
      shot(
        '7-new-first',
        const HivePage(),
        act: (tester) async {
          await tester.tap(find.byTooltip('拉一个群'));
          await run(tester, 900);
          final codex = find.descendant(of: find.byKey(const ValueKey('new-room-first')), matching: find.text('Codex'));
          await tester.ensureVisible(codex);
          await tester.tap(codex);
          await run(tester, 600);
        },
      );
    }
  });
}
