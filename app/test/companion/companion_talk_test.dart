// The log set as talk: how a reply falls into bubbles, what stands between them, and changing
// over from the page and back.

import 'package:dsh_app/l10n/gen/app_localizations.dart';
import 'package:dsh_app/state/companion_appearance_state.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/ui/companion/companion_appearance_sheet.dart';
import 'package:dsh_app/ui/companion/companion_hive_card.dart';
import 'package:dsh_app/ui/companion/companion_log.dart';
import 'package:dsh_app/ui/companion/companion_log_rows.dart';
import 'package:dsh_app/ui/companion/companion_process_card.dart';
import 'package:dsh_app/ui/companion/companion_talk.dart';
import 'package:dsh_app/ui/companion/companion_tool_card.dart';
import 'package:dsh_app/ui/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../hive/hive_sample.dart';

const _reply =
    '查到了。\n\n'
    '问题出在重试的间隔没有上限：\n\n'
    '```dart\nfinal wait = base;\n\nawait wait;\n```\n\n'
    '加上上限就好。\n\n'
    '| 档 | 价 |\n|---|---|\n| 轻 | 18 |\n\n'
    '![雨](/work/rain.png)\n\n'
    '看完叫我。';

final _theme = buildLightTheme();

Widget _app(Widget child) => ProviderScope(
  overrides: [hiveSourcesProvider.overrideWithValue(hiveSample())],
  child: MaterialApp(
    theme: _theme,
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    locale: const Locale('zh'),
    home: Scaffold(body: child),
  ),
);

Widget _log(List<CompanionLogEntry> entries, {bool bubbles = true, bool showProcess = false}) => _app(
  CompanionLog(
    entries: entries,
    name: '小鲸',
    onClose: () {},
    layout: CompanionLogLayout.full,
    bubbles: bubbles,
    showProcess: showProcess,
  ),
);

List<CompanionBubble> _bubbles(WidgetTester tester) =>
    tester.widgetList<CompanionBubble>(find.byType(CompanionBubble)).toList();

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a reply falls into short sentences first, and what is not words stands alone', () {
    expect(companionTalkParts(_reply).map((part) => (part.text.split('\n').first, part.wide)), [
      ('查到了。', false),
      ('问题出在重试的间隔没有上限：', false),
      ('```dart', true),
      ('加上上限就好。', false),
      ('| 档 | 价 |', true),
      ('![雨](/work/rain.png)', true),
      ('看完叫我。', false),
    ]);
    // Once she goes on at length, it is one bubble; a list stays with what it is a list of.
    final long = '这一段很长。' * 12;
    expect(companionTalkParts('先说结论。\n\n$long\n\n短句。\n\n又一句。').map((part) => part.text), [
      '先说结论。',
      '$long\n\n短句。\n\n又一句。',
    ]);
    expect(companionTalkParts('有三件：\n\n1. 甲\n2. 乙\n\n先看甲。'), hasLength(1));
    // Code written right up against its sentence is still taken out of it.
    expect(companionTalkParts('看这里\n```sh\nls\n```\n就这样').map((part) => part.wide), [false, true, false]);
    // On the phone's own model she writes plain words, and nothing in them is Markdown.
    expect(companionTalkParts('| 轻 |\n\n重', marked: false).map((part) => part.wide), [false, false]);
  });

  test('a cut once made is never taken back while the rest is still coming', () {
    var before = const <CompanionTalkPart>[];
    for (var end = 1; end <= _reply.length; end++) {
      final now = companionTalkParts(_reply.substring(0, end));
      expect(now.length, greaterThanOrEqualTo(before.length), reason: _reply.substring(0, end));
      if (now.length > before.length && before.isNotEmpty) {
        expect(now.take(before.length - 1), before.take(before.length - 1));
      }
      before = now;
    }
    expect(before, companionTalkParts(_reply));
  });

  testWidgets('lines said one after another are one group, the foot under the last', (tester) async {
    await tester.pumpWidget(
      _log(const [
        CompanionLogEntry.you('早'),
        CompanionLogEntry.you('今天做什么'),
        CompanionLogEntry.her('早呀。\n\n先看发版。', messageId: 'a1'),
        CompanionLogEntry.her('它挡着后面的。', messageId: 'a2'),
        CompanionLogEntry.you('好'),
      ]),
    );
    await tester.pumpAndSettle();
    expect(_bubbles(tester).map((bubble) => (bubble.yours, bubble.follows, bubble.followed, bubble.tail)).toSet(), {
      (true, false, true, false),
      (true, true, false, true),
      (false, false, true, false),
      (false, true, true, false),
      (false, true, false, true),
      (true, false, false, true),
    });
    final first = tester.getRect(find.text('早呀。')), second = tester.getRect(find.text('先看发版。'));
    final asked = tester.getRect(find.text('今天做什么'));
    expect(first.left, second.left);
    expect(second.top - first.bottom, lessThan(first.top - asked.bottom));
  });

  testWidgets('while she speaks only the bubble she is at is drawn again', (tester) async {
    Widget at(String said, {bool streaming = true}) =>
        _log([const CompanionLogEntry.you('查到了吗'), CompanionLogEntry.her(said, messageId: 'a1', streaming: streaming)]);
    await tester.pumpWidget(at('查到了。\n\n问题'));
    await tester.pump(const Duration(seconds: 1));
    // Newest rows first, as the list builds them.
    final [first, last, yours] = _bubbles(tester);
    double width() => tester
        .getSize(find.descendant(of: find.byType(CompanionBubble).at(1), matching: find.byType(AnimatedContainer)))
        .width;
    final short = width();
    await tester.pumpWidget(at('查到了。\n\n问题出在重试的间隔'));
    final growing = <double>[];
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      growing.add(width());
    }
    final [sameFirst, grown, sameYours] = _bubbles(tester);
    expect(identical(sameYours, yours), isTrue);
    expect(identical(sameFirst, first), isTrue);
    expect(identical(grown, last), isFalse);
    // It gets there, and not at once.
    expect(growing.where((now) => now > short && now < width()).length, greaterThan(3));

    await tester.pumpWidget(at('查到了。\n\n问题出在重试的间隔。\n\n改好了', streaming: false));
    await tester.pump(const Duration(seconds: 1));
    expect(identical(_bubbles(tester).first, first), isTrue);
    expect(_bubbles(tester).map((bubble) => bubble.tail), [false, false, true, true]);
  });

  testWidgets('what she did, and a room in the hive, are cards between the bubbles', (tester) async {
    final entries = [
      const CompanionLogEntry.you('修一下登录'),
      CompanionLogEntry.did(
        '读取 retry.dart',
        toolEntry: CompanionToolEntry.fromLight(
          id: 't1',
          name: 'companion_hive_overview',
          status: CompanionToolStatus.succeeded,
          args: const {},
          resultJson: const {'ok': true},
        ),
      ),
      const CompanionLogEntry.her('我拉了个群。', messageId: 'a1'),
      const CompanionLogEntry.room('r1'),
      const CompanionLogEntry.her('看这张表：\n\n| 档 | 价 |\n|---|---|\n| 轻 | 18 |', messageId: 'a2'),
    ];
    await tester.pumpWidget(_log(entries, showProcess: true));
    await tester.pump(const Duration(seconds: 1));
    final left = tester.getRect(find.ancestor(of: find.text('我拉了个群。'), matching: find.byType(AnimatedContainer))).left;
    for (final card in [find.byType(CompanionProcessCard), find.byType(CompanionHiveCard), find.byType(Table)]) {
      expect(card, findsOneWidget);
      expect(find.ancestor(of: card, matching: find.byType(CompanionBubble)), findsNothing);
    }
    for (final pane in find.byType(CompanionLogPane).evaluate()) {
      expect(tester.getRect(find.byElementPredicate((element) => element == pane)).left, left);
    }
    // One line each, until opened.
    expect(tester.getSize(find.byType(CompanionProcessCard)).height, lessThan(48));

    // Put away, the process is gone from here as it is from the page.
    await tester.pumpWidget(_log(entries));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CompanionProcessCard), findsNothing);
    expect(find.byType(CompanionHiveCard), findsOneWidget);
  });

  testWidgets('changed over, the log stays at the line being read', (tester) async {
    final entries = [
      for (var i = 0; i < 60; i++) ...[
        CompanionLogEntry.you('第 $i 问'),
        CompanionLogEntry.her('第 $i 答。\n\n${'这一段很长。' * (i % 7 + 1)}', messageId: 'a$i'),
      ],
    ];
    await tester.pumpWidget(_log(entries, bubbles: false));
    await tester.pumpAndSettle();
    final list = tester.widget<ListView>(find.byType(ListView)).controller!;
    list.jumpTo(3000);
    await tester.pumpAndSettle();
    final middle = tester.view.physicalSize.height / tester.view.devicePixelRatio / 2;
    String nearest() {
      final asked = find.textContaining(RegExp(r'^第 \d+ 问$')).evaluate().toList()
        ..sort((a, b) {
          double off(Element element) =>
              ((element.renderObject! as RenderBox).localToGlobal(Offset.zero).dy - middle).abs();
          return off(a).compareTo(off(b));
        });
      final found = asked.first.widget;
      return found is Text ? found.data! : (found as EditableText).controller.text;
    }

    int number() => int.parse(RegExp(r'\d+').firstMatch(nearest())!.group(0)!);
    final reading = number();
    await tester.pumpWidget(_log(entries));
    await tester.pumpAndSettle();
    expect(find.byType(CompanionBubble), findsWidgets);
    expect(number(), closeTo(reading, 1));
    await tester.pumpWidget(_log(entries, bubbles: false));
    await tester.pumpAndSettle();
    expect(find.byType(CompanionBubble), findsNothing);
    expect(number(), closeTo(reading, 1));
  });

  testWidgets('the style is chosen in how the room looks, and kept on the phone', (tester) async {
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: _theme,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(onPressed: () => showCompanionAppearanceSheet(context), child: const Text('外观')),
            ),
          ),
        ),
      ),
    );
    container = ProviderScope.containerOf(tester.element(find.text('外观')));
    await tester.tap(find.text('外观'));
    await tester.pumpAndSettle();
    // Bubbles, till something else is picked; the room in small shows them.
    expect(container.read(companionAppearanceProvider).talk, CompanionTalkStyle.bubbles);
    expect(find.byType(CompanionBubble), findsNWidgets(3));
    await tester.tap(find.text('纯文字'));
    await tester.pumpAndSettle();
    expect(container.read(companionAppearanceProvider).talk, CompanionTalkStyle.page);
    expect(find.byType(CompanionBubble), findsNothing);

    // Another start of the app on this phone.
    final later = ProviderContainer();
    addTearDown(later.dispose);
    later.read(companionAppearanceProvider);
    await tester.pumpAndSettle();
    expect(later.read(companionAppearanceProvider).talk, CompanionTalkStyle.page);
    expect(CompanionAppearance.fromJson(const {}).talk, CompanionTalkStyle.bubbles);
  });
}
