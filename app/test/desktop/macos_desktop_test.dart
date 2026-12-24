// The Dart side of the Mac desktop: the menu bar, closing and quitting, the login item, the room for
// the system's window buttons, where the bundled Node is, what `open` may not be given. The native
// side is walked through on a real Mac by tooling/desktop/macos/smoke.sh.

import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:dsh_app/desktop/local_computer.dart';
import 'package:dsh_app/desktop/macos_menu.dart';
import 'package:dsh_app/desktop/native/files_channel.dart';
import 'package:dsh_app/desktop/platform.dart';
import 'package:dsh_app/desktop/ui/desktop_bits.dart' show DesktopKey;
import 'package:dsh_app/desktop/ui/desktop_shortcuts.dart';
import 'package:dsh_app/desktop/ui/desktop_title_bar.dart';
import 'package:dsh_app/desktop/ui/mac_window_insets.dart';
import 'package:dsh_app/desktop/ui/window_controls.dart';
import 'package:dsh_app/desktop/window.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/web/web_view_background.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../chat/support/harness.dart' show testTheme;
import '../web/support/fake_webview.dart';

class _MacWindow implements WindowControls {
  @override
  final ValueNotifier<bool> maximized = ValueNotifier(false);
  @override
  final ValueNotifier<bool> fullScreen = ValueNotifier(false);
  @override
  bool get drawsKeys => false;
  @override
  void minimize() {}
  @override
  void toggleMaximize() {}
  @override
  void close() {}
  @override
  void startDragging() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const runner = MethodChannel('dsh/desktop'), tray = MethodChannel('tray_manager'), wm = MethodChannel('window_manager');
  final window = DesktopWindow.instance;
  late List<MethodCall> runnerCalls, trayCalls;
  late List<String> wmCalls;
  late List<int> exits;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppLocale.use(AppLocale.zhCN);
    window
      ..debugReset()
      ..debugIsWindows = false
      ..debugIsLinux = false
      ..debugIsMacOS = true
      ..debugQuitGrace = Duration.zero;
    runnerCalls = [];
    trayCalls = [];
    wmCalls = [];
    exits = [];
    window.debugExit = exits.add;
    messenger
      ..setMockMethodCallHandler(runner, (call) async {
        runnerCalls.add(call);
        return switch (call.method) {
          'getAutoStart' => true,
          'setAutoStart' => (call.arguments as Map)['enabled'],
          _ => null,
        };
      })
      ..setMockMethodCallHandler(tray, (call) async {
        trayCalls.add(call);
        return true;
      })
      ..setMockMethodCallHandler(wm, (call) async {
        wmCalls.add(call.method);
        if (call.method.startsWith('is')) return false;
        if (call.method == 'setFullScreen') window.onWindowLeaveFullScreen();
        return null;
      });
  });

  tearDown(() {
    window.debugReset();
    AppLocale.use(AppLocale.zhCN);
    for (final channel in [runner, tray, wm]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  Future<void> fromRunner(String method, Object? arguments) => messenger.handlePlatformMessage(
    'dsh/desktop',
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
    (_) {},
  );

  group('menu bar', () {
    test('has every command once, in the language of the app', () async {
      final items = [for (final menu in macMenuBar(appL10n)) ...(menu['items']! as List).cast<Map<String, Object>>()];
      expect(items.map((i) => i['id']).nonNulls.toSet(), {for (final c in DesktopCommand.values) c.name});
      expect(items.map((i) => i['id']).nonNulls, hasLength(DesktopCommand.values.length));
      final keys = [for (final i in items) if (i['key'] case final key?) '$key${i['modifiers'] ?? ''}'];
      expect(keys.toSet(), hasLength(keys.length));

      await window.refreshTrayMenu(locale: const Locale('en'));
      final sent = runnerCalls.singleWhere((c) => c.method == 'setMenu').arguments as List;
      expect([for (final menu in sent) (menu as Map)['title']], ['DSH Go', 'File', 'Edit', 'View', 'Window', 'Help']);
    });

    test('a command brings the window forward and reaches the screens', () async {
      await window.refreshTrayMenu();
      final got = <DesktopCommand>[];
      final updates = <void>[];
      final listening = [window.onMenuCommand.listen(got.add), window.onUpdateCheckRequested.listen(updates.add)];
      await fromRunner('onMenu', 'newChat');
      await fromRunner('onMenu', 'checkUpdate');
      await fromRunner('onMenu', 'nothing of ours');
      await pumpEventQueue();
      expect(got, [DesktopCommand.newChat]);
      expect(window.consumeMenuCommand(), isNull);
      expect(updates, hasLength(1));
      expect(wmCalls, contains('show'));
      for (final l in listening) {
        await l.cancel();
      }
      // Asked for before the screens were built: kept for them, once.
      await fromRunner('onMenu', 'settings');
      await pumpEventQueue();
      expect(window.consumeMenuCommand(), DesktopCommand.settings);
      expect(window.consumeMenuCommand(), isNull);
    });
  });

  group('window', () {
    test('the menu bar icon is a template and opens its menu on a click', () async {
      await window.debugInitTray();
      final icon = trayCalls.singleWhere((c) => c.method == 'setIcon').arguments as Map;
      expect(icon['isTemplate'], isTrue);
      window.onTrayIconMouseDown();
      await pumpEventQueue();
      expect(trayCalls.last.method, 'popUpContextMenu');
      expect(wmCalls, isNot(contains('show')));
    });

    test('closing leaves full screen before it hides', () async {
      await window.debugInitTray();
      window.onWindowEnterFullScreen();
      window.close();
      await pumpEventQueue();
      expect(wmCalls, containsAllInOrder(['setFullScreen', 'hide']));
      expect(exits, isEmpty);
    });

    test('⌘Q takes the ordinary way out: nothing ends before the host was stopped', () async {
      var stopped = false;
      window.onBeforeQuit = () async => stopped = true;
      expect(await window.didRequestAppExit(), AppExitResponse.cancel);
      expect(await window.didRequestAppExit(), AppExitResponse.cancel);
      await pumpEventQueue();
      expect(stopped, isTrue);
      expect(wmCalls.where((m) => m == 'destroy'), hasLength(1));
      expect(await window.didRequestAppExit(), AppExitResponse.exit);
      expect(exits, [0]);
    });

    test('starting at sign-in is a login item', () async {
      await window.debugSyncAutoStart();
      expect(window.autoStart.value, isTrue);
      // macOS wants it switched on in System Settings: not on yet.
      messenger.setMockMethodCallHandler(runner, (call) async => false);
      window.autoStart.value = false;
      expect(await window.setAutoStart(true), isFalse);
      expect(window.autoStart.value, isFalse);
    });

    test('a double-click on the title bar does what System Settings says', () async {
      window.toggleMaximize();
      await pumpEventQueue();
      expect(runnerCalls.single.method, 'titleDoubleClicked');
      expect(wmCalls, isEmpty);
    });
  });

  testWidgets('pages over the whole window clear the system buttons, except in full screen', (tester) async {
    debugDesktop = true;
    addTearDown(() => debugDesktop = null);
    late MediaQueryData seen;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(),
        child: MacWindowInsets(
          child: Builder(
            builder: (context) {
              seen = MediaQuery.of(context);
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    expect(seen.padding.top, desktopTitleBar);
    expect(seen.viewPadding.top, desktopTitleBar);
    window.onWindowEnterFullScreen();
    await tester.pump();
    expect(seen.padding.top, 0);
  });

  testWidgets('the sidebar key stands beside the system buttons and takes their place in full screen', (tester) async {
    final controls = _MacWindow();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [windowControlsProvider.overrideWithValue(controls)],
        child: MaterialApp(
          theme: testTheme(Brightness.light),
          locale: AppLocale.zhCN,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: AppLocale.supported,
          home: Material(
            child: DesktopTitleBar(folded: false, onFold: () {}, onSearch: () {}, searchKeys: '⌘K'),
          ),
        ),
      ),
    );
    double left() => tester.getTopLeft(find.byType(DesktopKey)).dx;
    final beside = left();
    expect(beside, greaterThan(68));
    controls.fullScreen.value = true;
    await tester.pump();
    expect(left(), beside - DesktopTitleBar.systemKeysWidth);
    expect(find.byKey(const ValueKey('desktop-window-close')), findsNothing);
  });

  testWidgets('⌥← stays with the text field; ⌘[ goes back', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    var backs = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: DesktopShortcuts(
          onSearch: () {},
          onNewChat: () {},
          onSection: (_) {},
          onFold: () {},
          onSettings: () {},
          onBack: () => backs++,
          child: const Focus(autofocus: true, child: SizedBox()),
        ),
      ),
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    expect(backs, 0);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    expect(backs, 1);
    expect(commandKeysInText('K'), '⌘K');
    debugDefaultTargetPlatformOverride = null;
  });

  test('a page keeps its colour where webview_flutter has none', () async {
    WebViewPlatform.instance = FakeWebViewPlatform();
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await WebViewController().setBackdrop(const Color(0xFF0B1020));
    final call = runnerCalls.singleWhere((c) => c.method == 'setWebViewBackground');
    expect((call.arguments as Map)['color'], 0xFF0B1020);
  });

  test('the Node of a Mac app is among its resources', () {
    String? node({bool there = true}) => LocalHostPlace.resolveBundledNode(
      executablePath: '/Applications/DSH Go.app/Contents/MacOS/DSH Go',
      environment: const {},
      isWindows: false,
      isMacOS: true,
      fileExists: (_) => there,
    );
    expect(node()!.replaceAll(r'\', '/'), '/Applications/DSH Go.app/Contents/Resources/node/bin/node');
    expect(node(there: false), isNull);
  });

  test('what macOS would run is shown in Finder', () async {
    List<String> open(String path, {bool isExecutable = false}) =>
        desktopOpenCommand(path, operatingSystem: 'macos', isExecutable: isExecutable).arguments;
    expect(open('/w/report.pdf'), ['/w/report.pdf']);
    expect(open('/w/Makefile'), ['/w/Makefile']);
    for (final path in ['/w/Tool.app', '/w/go.command', '/w/x.terminal', '/w/setup.PKG', '/w/a.inetloc', '/w/run.sh']) {
      expect(open(path), ['-R', path]);
    }
    expect(open('/w/built', isExecutable: true), ['-R', '/w/built']);

    // The channel looks at the file itself.
    debugFilesOperatingSystem = 'macos';
    addTearDown(debugResetFilesChannel);
    final asked = <List<String>>[];
    debugProcessRunner = (executable, arguments) async {
      asked.add([executable, ...arguments]);
      return ProcessResult(0, 0, '', '');
    };
    final looked = <String>[];
    debugFileStat = (path) async {
      looked.add(path);
      return FileStat.stat(path);
    };
    await handleFilesChannel('open', {'path': '/w/built'});
    expect(looked, ['/w/built']);
    expect(asked, [
      ['open', '/w/built'],
    ]);
  });
}
