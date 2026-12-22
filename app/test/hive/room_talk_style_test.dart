// Who speaks to whom in a room, and what they answer, in both ways its talk may be set.

import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/hive_talk_style.dart';
import 'package:dsh_app/ui/hive/hive_page.dart' show hiveClockProvider;
import 'package:dsh_app/ui/hive/hive_recipient.dart';
import 'package:dsh_app/ui/hive/room_entries.dart';
import 'package:dsh_app/ui/hive/room_page.dart';
import 'package:dsh_app/ui/hive/room_talk.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';
import 'hive_sample.dart';

HiveEvent _say(String id, String from, List<String> to, {bool all = false, bool ask = false, String? about}) =>
    HiveEvent(
      id: id,
      time: hiveNow,
      kind: HiveEventKind.say,
      from: from,
      to: to,
      all: all,
      ask: ask,
      about: about,
      text: id,
      room: 'r1',
    );

Future<void> _open(WidgetTester tester, {String room = 'r1', List<HiveSource> Function()? sources}) async {
  usePhoneView(tester);
  tester.view.physicalSize = const Size(390, 2400) * tester.view.devicePixelRatio;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        hiveSourcesProvider.overrideWith((ref) => (sources ?? hiveSample)()),
        hiveClockProvider.overrideWithValue(() => hiveNow),
      ],
      child: MaterialApp(
        theme: testTheme(Brightness.light),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: RoomPage(room: room),
      ),
    ),
  );
  await pumpFrames(tester, 40);
}

Finder _inTalk(String text) => find.descendant(of: find.byType(RoomTalk), matching: find.text(text));

/// A line of who speaks to whom, with when that was after it or not.
Finder _said(String line) =>
    find.descendant(of: find.byType(RoomTalk), matching: find.textContaining(RegExp('^$line(  .+)?\$')));

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('who speaks to whom is said again once either changes, and answers keep to what they answer', () {
    final container = ProviderContainer(overrides: [hiveSourcesProvider.overrideWith((ref) => hiveSample())]);
    addTearDown(container.dispose);
    final room = container.read(hiveProvider).room('r1')!;
    const a = 'a', b = 'b', c = 'c';
    final said = roomEntries(room, [
      _say('to all', a, [b, c], all: true),
      _say('to all again', a, [b, c], all: true),
      _say('to b', a, [b]),
      _say('asks b and c', a, [b, c], ask: true, about: 'q'),
      _say('b answers', b, [a], about: 'q'),
      _say('c answers', c, [a], about: 'q'),
      _say('b on its own', b, [a, c], all: true),
      _say('c again', c, [a], about: 'q'),
    ]).whereType<RoomSaid>().toList();
    RoomSaid of(String id) => said.firstWhere((entry) => entry.id == id);
    expect(said.where((entry) => entry.goesOn).map((entry) => entry.id), ['to all again']);
    expect(said.where((entry) => entry.under).map((entry) => entry.id), ['b answers', 'c answers']);
    expect(said.where((entry) => entry.answered).map((entry) => entry.id), ['asks b and c', 'b answers']);
    expect(of('c again').quote?.id, 'asks b and c', reason: 'further up, and still known');
  });

  for (final style in HiveTalkStyle.values) {
    testWidgets('${style.name}: every line says who speaks to whom, an answer also what it answers', (tester) async {
      SharedPreferences.setMockInitialValues({'hive_talk_style_v1': style.name});
      await _open(tester);
      expect(tester.widget<RoomTalk>(find.byType(RoomTalk)).style, style);
      expect(_said('Codex 问 Claude'), findsOneWidget);
      // In bubbles whom it answers stands with their words.
      final page = style == HiveTalkStyle.page;
      expect(_said('Claude 回复 Codex'), page ? findsOneWidget : findsNothing);
      expect(_inTalk('只看 lib/auth 就够吗？'), findsNWidgets(2), reason: 'asked, and again over its answer');
      expect(_said('DSH 问 Codex'), findsOneWidget);
      expect(_said('Codex 回复 DSH'), page ? findsOneWidget : findsNothing);
      if (!page) expect(_inTalk('DSH'), findsOneWidget);
      // What is said to everybody needs no more than a name.
      expect(_said('Claude'), page ? findsOneWidget : findsNWidgets(3));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('what is for the person says so', (tester) async {
    await _open(tester, room: 'r4', sources: () => hiveSampleTalk(more: 4));
    expect(_said('Claude 问你'), findsOneWidget);
    expect(_said('Claude 对你说'), findsOneWidget);
  });

  testWidgets('the talk is in bubbles till the person sets it down the page, and that is kept', (tester) async {
    await _open(tester);
    HiveTalkStyle style() => tester.widget<RoomTalk>(find.byType(RoomTalk, skipOffstage: false)).style;
    expect(style(), HiveTalkStyle.bubbles);
    await tester.tap(find.byType(HiveDial));
    await pumpFrames(tester, 60);
    await tester.tap(find.text('纯文字'));
    await pumpFrames(tester, 30);
    expect(style(), HiveTalkStyle.page);
    expect((await SharedPreferences.getInstance()).getString('hive_talk_style_v1'), 'page');
  });
}
