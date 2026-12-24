// Linux desktop Dart adaptation unit & widget tests:
// - Tray icon asset selection and Linux tray_manager lifecycle (without unsupported setToolTip)
// - GTK3 brightness sync deduplication, Linux-only guard, and error resilience
// - XDG autostart desktop-entry path, escaping, read/write/delete, and failure honesty
// - Linux `dsh/files` open command selection (`xdg-open`, folder fallback for runnables &
//   extensionless executables) and `saveToDownloads` separator + null Downloads fallback
// - Frameless Linux window 1px hairline, 5px edge resize handles, maximize toggle, and state preservation
// - First-run Step 2/4 auto-update gating when appUpdateProvider.checkable is false
// - Linux font fallback chain (CJK + distro Latin sans + Noto Color Emoji) and InterfacePage sounds gating
// - Graceful Linux degradation for Windows-only desktop capabilities

import 'dart:io';

import 'package:dsh_app/desktop/channels.dart';
import 'package:dsh_app/desktop/clipboard_attachments.dart';
import 'package:dsh_app/desktop/local_computer.dart';
import 'package:dsh_app/desktop/native/files_channel.dart';
import 'package:dsh_app/desktop/platform.dart';
import 'package:dsh_app/desktop/ui/desktop_frame.dart';
import 'package:dsh_app/desktop/ui/first_run_steps.dart';
import 'package:dsh_app/desktop/ui/window_controls.dart';
import 'package:dsh_app/desktop/window.dart';
import 'package:dsh_app/desktop/windows_firewall.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/android_features.dart' show operatingSystemProvider;
import 'package:dsh_app/state/update_state.dart';
import 'package:dsh_app/ui/settings/interface_page.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/update/version.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart' show DragToResizeArea;

import '../chat/support/harness.dart' show testTheme;
import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('DesktopWindow Linux tray', () {
    const trayChannel = MethodChannel('tray_manager');
    const wmChannel = MethodChannel('window_manager');

    late List<MethodCall> trayCalls;
    late List<MethodCall> wmCalls;
    late List<int> exitCodes;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AppLocale.use(AppLocale.zhCN);
      DesktopWindow.instance.debugReset();
      DesktopWindow.instance.debugIsWindows = false;
      DesktopWindow.instance.debugIsLinux = true;
      DesktopWindow.instance.debugIsMacOS = false;
      DesktopWindow.instance.debugLinuxTrayHostAvailable = () async => true;
      DesktopWindow.instance.debugQuitGrace = Duration.zero;
      trayCalls = [];
      wmCalls = [];
      exitCodes = [];
      DesktopWindow.instance.debugExit = exitCodes.add;

      messenger.setMockMethodCallHandler(trayChannel, (call) async {
        trayCalls.add(call);
        // Mirrors tray_manager 0.5.3 on Linux where setToolTip is not implemented.
        if (call.method == 'setToolTip') {
          throw MissingPluginException('No implementation found for method setToolTip');
        }
        return true;
      });
      messenger.setMockMethodCallHandler(wmChannel, (call) async {
        wmCalls.add(call);
        if (call.method == 'isMinimized' || call.method == 'isMaximized') return false;
        return null;
      });
    });

    tearDown(() {
      DesktopWindow.instance.debugReset();
      AppLocale.use(AppLocale.zhCN);
      messenger.setMockMethodCallHandler(trayChannel, null);
      messenger.setMockMethodCallHandler(wmChannel, null);
    });

    test('trayIconAsset uses PNG on Linux and ICO on Windows', () {
      expect(DesktopWindow.trayIconAsset(isLinux: true), 'desktop/app_icon.png');
      expect(DesktopWindow.trayIconAsset(isLinux: false), 'desktop/app_icon.ico');
    });

    test('initializes Linux tray with PNG icon, skips setToolTip, refreshes locale, and tears down cleanly', () async {
      await DesktopWindow.instance.debugInitTray();
      expect(DesktopWindow.instance.isTrayReady, isTrue);

      final iconCall = trayCalls.singleWhere((c) => c.method == 'setIcon');
      final iconPath = (iconCall.arguments! as Map)['iconPath'] as String;
      expect(iconPath.replaceAll('\\', '/'), endsWith('/data/flutter_assets/desktop/app_icon.png'));
      expect(trayCalls.where((c) => c.method == 'setToolTip'), isEmpty);

      final menuCalls = trayCalls.where((c) => c.method == 'setContextMenu').toList();
      expect(menuCalls, hasLength(1));
      final zhItems = (((menuCalls.single.arguments! as Map)['menu'] as Map)['items'] as List).cast<Map>();
      expect(
        zhItems.map((e) => e['label']).whereType<String>().where((s) => s.isNotEmpty).toList(),
        ['打开', '配对手机', '退出'],
      );
      expect(zhItems.where((e) => e['key'] == 'check_update'), isEmpty);

      await DesktopChannels.handlers['dsh/notify']!('updateChannels', const {'locale': 'en'});
      expect(trayCalls.where((c) => c.method == 'setToolTip'), isEmpty);
      final updatedItems = (((trayCalls.last.arguments! as Map)['menu'] as Map)['items'] as List).cast<Map>();
      expect(
        updatedItems.map((e) => e['label']).whereType<String>().where((s) => s.isNotEmpty).toList(),
        ['Open', 'Pair a phone', 'Quit'],
      );
      expect(updatedItems.where((e) => e['key'] == 'check_update'), isEmpty);

      await DesktopWindow.instance.quit();
      expect(trayCalls.where((c) => c.method == 'destroy'), hasLength(1));
      expect(wmCalls.map((c) => c.method), containsAll(['hide', 'setPreventClose', 'destroy']));
      expect(exitCodes, [0]);
      expect(DesktopWindow.instance.isTrayReady, isFalse);
    });

    test('leaves tray unready and quits on close when no Linux StatusNotifier host is active', () async {
      DesktopWindow.instance.debugLinuxTrayHostAvailable = () async => false;
      await DesktopWindow.instance.debugInitTray();
      expect(DesktopWindow.instance.isTrayReady, isFalse);
      expect(trayCalls, isEmpty);

      // Closing must quit instead of hiding the window with no tray to reopen it.
      DesktopWindow.instance.close();
      await pumpEventQueue();
      expect(wmCalls.map((c) => c.method), containsAllInOrder(['hide', 'setPreventClose', 'destroy']));
      expect(exitCodes, [0]);
    });
  });

  group('DesktopWindow Linux XDG autostart', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('dsh-linux-autostart-');
      DesktopWindow.instance.debugReset();
      DesktopWindow.instance.debugIsWindows = false;
      DesktopWindow.instance.debugIsLinux = true;
      DesktopWindow.instance.debugIsMacOS = false;
      DesktopWindow.instance.debugEnvironment = {'XDG_CONFIG_HOME': tempDir.path};
      DesktopWindow.instance.debugResolvedExecutable = '/opt/dsh-go/dsh_go';
    });

    tearDown(() {
      DesktopWindow.instance.debugReset();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('linuxAutoStartPath prefers XDG_CONFIG_HOME, falls back to HOME/.config, and returns null if unset', () {
      expect(
        DesktopWindow.linuxAutoStartPath(environment: {'XDG_CONFIG_HOME': '/tmp/xdg/', 'HOME': '/home/alice'}),
        '/tmp/xdg/autostart/dsh-go.desktop',
      );
      expect(
        DesktopWindow.linuxAutoStartPath(environment: {'XDG_CONFIG_HOME': '   ', 'HOME': '/home/alice/'}),
        '/home/alice/.config/autostart/dsh-go.desktop',
      );
      expect(DesktopWindow.linuxAutoStartPath(environment: const {}), isNull);
    });

    test('linuxAutoStartEntry formats Exec with --minimized and escapes reserved characters', () {
      final simple = DesktopWindow.linuxAutoStartEntry('/opt/dsh-go/dsh_go');
      expect(simple, contains('[Desktop Entry]\n'));
      expect(simple, contains('Type=Application\n'));
      expect(simple, contains('Name=DSH Go\n'));
      expect(simple, contains('Exec="/opt/dsh-go/dsh_go" --minimized\n'));
      expect(simple, contains('Terminal=false\n'));
      expect(simple, contains('X-GNOME-Autostart-enabled=true\n'));

      final escaped = DesktopWindow.linuxAutoStartEntry(r'/home/alice/DSH 100% $Go/dsh"go');
      expect(escaped, contains(r'Exec="/home/alice/DSH 100%% \\$Go/dsh\\"go" --minimized'));

      expect(() => DesktopWindow.linuxAutoStartEntry(''), throwsArgumentError);
      expect(() => DesktopWindow.linuxAutoStartEntry('/opt/dsh\nEvil=1'), throwsArgumentError);
    });

    test('setAutoStart writes, syncs, and deletes dsh-go.desktop on Linux', () async {
      final desktopFile = File('${tempDir.path}/autostart/dsh-go.desktop');
      expect(desktopFile.existsSync(), isFalse);

      expect(await DesktopWindow.instance.setAutoStart(true), isTrue);
      expect(DesktopWindow.instance.autoStart.value, isTrue);
      expect(desktopFile.existsSync(), isTrue);
      expect(await desktopFile.readAsString(), contains('Exec="/opt/dsh-go/dsh_go" --minimized\n'));

      DesktopWindow.instance.autoStart.value = false;
      await DesktopWindow.instance.debugSyncAutoStart();
      expect(DesktopWindow.instance.autoStart.value, isTrue);

      expect(await DesktopWindow.instance.setAutoStart(false), isTrue);
      expect(DesktopWindow.instance.autoStart.value, isFalse);
      expect(desktopFile.existsSync(), isFalse);

      // Disabling when already absent stays idempotent.
      expect(await DesktopWindow.instance.setAutoStart(false), isTrue);
      expect(DesktopWindow.instance.autoStart.value, isFalse);
    });

    test('linuxAutoStartExecutable prefers persistent APPIMAGE path over ephemeral mount executable', () async {
      expect(
        DesktopWindow.linuxAutoStartExecutable(
          resolvedExecutable: '/tmp/.mount_dsh_goXYZ/usr/bin/dsh_go',
          environment: const {'APPIMAGE': '/home/alice/Apps/dsh-go-linux-x64-2.2.0.AppImage'},
        ),
        '/home/alice/Apps/dsh-go-linux-x64-2.2.0.AppImage',
      );
      expect(
        DesktopWindow.linuxAutoStartExecutable(
          resolvedExecutable: '/opt/dsh-go/dsh_go',
          environment: const {'APPIMAGE': '   '},
        ),
        '/opt/dsh-go/dsh_go',
      );
      expect(
        DesktopWindow.linuxAutoStartExecutable(
          resolvedExecutable: '/opt/dsh-go/dsh_go',
          environment: const {'APPIMAGE': '/bad\npath'},
        ),
        '/opt/dsh-go/dsh_go',
      );

      final xdg = '${tempDir.path}/appimage-xdg';
      DesktopWindow.instance.debugEnvironment = {
        'XDG_CONFIG_HOME': xdg,
        'APPIMAGE': '/home/alice/My Apps/dsh-go-linux-x64-2.2.0.AppImage',
      };
      DesktopWindow.instance.debugResolvedExecutable = '/tmp/.mount_dsh_goXYZ/usr/bin/dsh_go';
      expect(await DesktopWindow.instance.setAutoStart(true), isTrue);
      final written = File('$xdg/autostart/dsh-go.desktop').readAsStringSync();
      expect(written, contains('Exec="/home/alice/My Apps/dsh-go-linux-x64-2.2.0.AppImage" --minimized'));
    });

    test('an updated AppImage takes the autostart entry over from the old file', () async {
      final entry = File('${tempDir.path}/autostart/dsh-go.desktop');
      Future<void> startAs(String appImage) async {
        DesktopWindow.instance.debugEnvironment = {'XDG_CONFIG_HOME': tempDir.path, 'APPIMAGE': appImage};
        await DesktopWindow.instance.debugSyncAutoStart();
      }

      await startAs('/home/alice/dsh-go-linux-x64-2.2.0.AppImage');
      expect(entry.existsSync(), isFalse);
      expect(await DesktopWindow.instance.setAutoStart(true), isTrue);
      await startAs('/home/alice/dsh-go-linux-x64-2.3.0.AppImage');
      expect(DesktopWindow.instance.autoStart.value, isTrue);
      expect(entry.readAsStringSync(), contains('Exec="/home/alice/dsh-go-linux-x64-2.3.0.AppImage" --minimized'));

      // Switched off in the desktop's own settings: it stays off, and is shown so.
      entry.writeAsStringSync(entry.readAsStringSync().replaceFirst('enabled=true', 'enabled=false'));
      await startAs(r'/home/alice/$new/dsh-go-linux-x64-2.4.0.AppImage');
      expect(DesktopWindow.instance.autoStart.value, isFalse);
      expect(entry.readAsStringSync(), contains('X-GNOME-Autostart-enabled=false'));
      expect(entry.readAsStringSync(), contains('2.4.0.AppImage" --minimized'));
    });

    test('LocalHostPlace.resolveBundledNode prefers existing DSH_BUNDLED_NODE and falls back to bundle Node', () {
      const staged = '/home/alice/.dsh-go/runtime/node-22.24.0/node';
      const inMount = '/tmp/.mount_dsh_goXYZ/usr/bin/data/node/node';
      expect(
        LocalHostPlace.resolveBundledNode(
          executablePath: '/tmp/.mount_dsh_goXYZ/usr/bin/dsh_go',
          environment: const {'DSH_BUNDLED_NODE': staged},
          isWindows: false,
          isMacOS: false,
          fileExists: (p) => p == staged || p == inMount,
        ),
        staged,
      );
      expect(
        LocalHostPlace.resolveBundledNode(
          executablePath: '/tmp/.mount_dsh_goXYZ/usr/bin/dsh_go',
          environment: const {'DSH_BUNDLED_NODE': '/missing/node'},
          isWindows: false,
          isMacOS: false,
          fileExists: (p) => p == inMount,
        ),
        inMount,
      );
      expect(
        LocalHostPlace.resolveBundledNode(
          executablePath: '/opt/dsh-go/dsh_go',
          environment: const {},
          isWindows: false,
          isMacOS: false,
          fileExists: (_) => false,
        ),
        isNull,
      );
    });

    test('setAutoStart reports failure without mutating state when path is missing or I/O fails', () async {
      // Neither XDG_CONFIG_HOME nor HOME is available.
      DesktopWindow.instance.debugEnvironment = const {};
      expect(await DesktopWindow.instance.setAutoStart(true), isFalse);
      expect(DesktopWindow.instance.autoStart.value, isFalse);

      // XDG_CONFIG_HOME points at a regular file so creating `<file>/autostart` fails.
      final blocker = File('${tempDir.path}/not-a-dir')..writeAsStringSync('x');
      DesktopWindow.instance.debugEnvironment = {'XDG_CONFIG_HOME': blocker.path};
      expect(await DesktopWindow.instance.setAutoStart(true), isFalse);
      expect(DesktopWindow.instance.autoStart.value, isFalse);

      // Delete failure: target path is a non-empty directory so File.delete() fails.
      final dirTarget = Directory('${tempDir.path}/bad/autostart/dsh-go.desktop')..createSync(recursive: true);
      File('${dirTarget.path}/keep').writeAsStringSync('x');
      DesktopWindow.instance.debugEnvironment = {'XDG_CONFIG_HOME': '${tempDir.path}/bad'};
      DesktopWindow.instance.autoStart.value = true;
      expect(await DesktopWindow.instance.setAutoStart(false), isFalse);
      expect(DesktopWindow.instance.autoStart.value, isTrue);
    });

    test('unsupported non-Windows/non-Linux platforms do not pretend setAutoStart succeeded', () async {
      DesktopWindow.instance.debugIsWindows = false;
      DesktopWindow.instance.debugIsLinux = false;
      DesktopWindow.instance.debugIsMacOS = false;
      expect(await DesktopWindow.instance.setAutoStart(true), isFalse);
      expect(DesktopWindow.instance.autoStart.value, isFalse);
    });
  });

  group('files_channel Linux behavior', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('dsh-linux-files-');
      debugResetFilesChannel();
    });

    tearDown(() {
      debugResetFilesChannel();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('desktopOpenCommand picks xdg-open on Linux and opens parent folder for runnable files', () {
      final pdf = desktopOpenCommand('/home/alice/docs/report.pdf', operatingSystem: 'linux');
      expect(pdf.executable, 'xdg-open');
      expect(pdf.arguments, ['/home/alice/docs/report.pdf']);

      for (final path in [
        '/home/alice/scripts/install.sh',
        '/home/alice/apps/tool.AppImage',
        '/home/alice/apps/launcher.desktop',
        '/home/alice/bin/setup.run',
        '/home/alice/bin/app.jar',
      ]) {
        final cmd = desktopOpenCommand(path, operatingSystem: 'linux');
        expect(cmd.executable, 'xdg-open');
        expect(cmd.arguments, [path.substring(0, path.lastIndexOf('/'))]);
      }

      final rootScript = desktopOpenCommand('/root-script.sh', operatingSystem: 'linux');
      expect(rootScript.executable, 'xdg-open');
      expect(rootScript.arguments, ['/']);

      // Windows behavior stays intact.
      final winPdf = desktopOpenCommand(r'C:\Users\Alice\report.pdf', operatingSystem: 'windows');
      expect(winPdf.executable, 'explorer.exe');
      expect(winPdf.arguments, [r'C:\Users\Alice\report.pdf']);

      final winExe = desktopOpenCommand(r'C:\Users\Alice\tool.exe', operatingSystem: 'windows');
      expect(winExe.executable, 'explorer.exe');
      expect(winExe.arguments, [r'/select,C:\Users\Alice\tool.exe']);
    });

    test('handleFilesChannel open reports Linux xdg-open errors cleanly and preserves Windows explorer exit 1', () async {
      final calls = <({String exe, List<String> args})>[];
      debugFilesOperatingSystem = 'linux';
      debugProcessRunner = (exe, args) async {
        calls.add((exe: exe, args: args));
        return ProcessResult(0, 0, '', '');
      };

      await handleFilesChannel('open', {'path': '/home/alice/notes.md'});
      await handleFilesChannel('open', {'path': '/home/alice/bin/run.sh'});
      expect(calls, hasLength(2));
      expect(calls[0].exe, 'xdg-open');
      expect(calls[0].args, ['/home/alice/notes.md']);
      expect(calls[1].exe, 'xdg-open');
      expect(calls[1].args, ['/home/alice/bin']);

      debugProcessRunner = (exe, args) async => ProcessResult(0, 4, '', 'xdg-open: no method available');
      await expectLater(
        handleFilesChannel('open', {'path': '/home/alice/notes.md'}),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'open_failed')),
      );

      debugProcessRunner = (exe, args) async => throw ProcessException(exe, args, 'No such file or directory');
      await expectLater(
        handleFilesChannel('open', {'path': '/home/alice/notes.md'}),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'open_failed')),
      );

      // Windows explorer.exe often returns exit code 1 even on success.
      debugFilesOperatingSystem = 'windows';
      debugProcessRunner = (exe, args) async => ProcessResult(0, 1, '', '');
      await expectLater(handleFilesChannel('open', {'path': r'C:\notes.md'}), completes);
    });

    test('desktopOpenCommand opens parent folder for extensionless Linux executables only', () {
      final elf = desktopOpenCommand('/home/alice/bin/mytool', operatingSystem: 'linux', isExecutable: true);
      expect(elf.executable, 'xdg-open');
      expect(elf.arguments, ['/home/alice/bin']);

      final rootElf = desktopOpenCommand('/mytool', operatingSystem: 'linux', isExecutable: true);
      expect(rootElf.executable, 'xdg-open');
      expect(rootElf.arguments, ['/']);

      // Extensionless non-executable opens normally.
      final readme = desktopOpenCommand('/home/alice/README', operatingSystem: 'linux', isExecutable: false);
      expect(readme.executable, 'xdg-open');
      expect(readme.arguments, ['/home/alice/README']);

      // Files with non-runnable extensions (e.g. 0755 on FAT/NTFS mounts) must never be misclassified.
      final ntfsPdf = desktopOpenCommand('/mnt/win/report.pdf', operatingSystem: 'linux', isExecutable: true);
      expect(ntfsPdf.executable, 'xdg-open');
      expect(ntfsPdf.arguments, ['/mnt/win/report.pdf']);
    });

    test('handleFilesChannel open stats extensionless Linux files and ignores directories and files with extensions', () async {
      final calls = <({String exe, List<String> args})>[];
      final statPaths = <String>[];
      final stats = <String, FileStat>{
        '/home/alice/bin/mytool': _FakeFileStat(FileSystemEntityType.file, 0x81ed), // 0100755
        '/home/alice/bin/group-exec': _FakeFileStat(FileSystemEntityType.file, 0x81a8), // 0100650
        '/home/alice/docs/README': _FakeFileStat(FileSystemEntityType.file, 0x81a4), // 0100644
        '/home/alice/projects': _FakeFileStat(FileSystemEntityType.directory, 0x41ed), // 040755
        '/mnt/win/photo.png': _FakeFileStat(FileSystemEntityType.file, 0x81ed), // 0100755 on FAT/NTFS
      };
      debugFilesOperatingSystem = 'linux';
      debugFileStat = (path) async {
        statPaths.add(path);
        return stats[path] ?? _FakeFileStat(FileSystemEntityType.notFound, 0);
      };
      debugProcessRunner = (exe, args) async {
        calls.add((exe: exe, args: args));
        return ProcessResult(0, 0, '', '');
      };

      await handleFilesChannel('open', {'path': '/home/alice/bin/mytool'});
      await handleFilesChannel('open', {'path': '/home/alice/bin/group-exec'});
      await handleFilesChannel('open', {'path': '/home/alice/docs/README'});
      await handleFilesChannel('open', {'path': '/home/alice/projects'});
      await handleFilesChannel('open', {'path': '/mnt/win/photo.png'});

      expect(calls.map((c) => c.args), [
        ['/home/alice/bin'],
        ['/home/alice/bin'],
        ['/home/alice/docs/README'],
        ['/home/alice/projects'],
        ['/mnt/win/photo.png'],
      ]);
      // Files with extensions never need a stat probe.
      expect(statPaths, [
        '/home/alice/bin/mytool',
        '/home/alice/bin/group-exec',
        '/home/alice/docs/README',
        '/home/alice/projects',
      ]);
    });

    test('resolveDesktopDownloadsFolder joins with pathSeparator and handles null Downloads directory', () {
      expect(
        resolveDesktopDownloadsFolder(
          downloadsDir: Directory('/home/alice/Downloads'),
          operatingSystem: 'linux',
          pathSeparator: '/',
        )?.path,
        '/home/alice/Downloads/DSH-Go',
      );
      expect(
        resolveDesktopDownloadsFolder(
          downloadsDir: null,
          environment: {'HOME': '/home/alice/'},
          operatingSystem: 'linux',
          pathSeparator: '/',
        )?.path,
        '/home/alice/Downloads/DSH-Go',
      );
      expect(
        resolveDesktopDownloadsFolder(
          downloadsDir: null,
          environment: const {},
          operatingSystem: 'linux',
          pathSeparator: '/',
        ),
        isNull,
      );
      expect(
        resolveDesktopDownloadsFolder(
          downloadsDir: Directory(r'C:\Users\Alice\Downloads'),
          operatingSystem: 'windows',
          pathSeparator: r'\',
        )?.path,
        r'C:\Users\Alice\Downloads\DSH-Go',
      );
    });

    test('saveToDownloads falls back to HOME/Downloads when getDownloadsDirectory is null and errors cleanly without HOME', () async {
      final source = File('${tempDir.path}/sample.txt')..writeAsStringSync('hello linux');
      debugFilesOperatingSystem = 'linux';
      debugDownloadsDirectory = () async => null;
      debugFilesEnvironment = {'HOME': tempDir.path};

      final saved = await handleFilesChannel('saveToDownloads', {'path': source.path, 'name': 'dir/sample.txt'}) as String;
      expect(saved, '${tempDir.path}${Platform.pathSeparator}Downloads${Platform.pathSeparator}DSH-Go${Platform.pathSeparator}sample.txt');
      expect(await File(saved).readAsString(), 'hello linux');

      debugFilesEnvironment = const {};
      await expectLater(
        handleFilesChannel('saveToDownloads', {'path': source.path, 'name': 'sample.txt'}),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'downloads_unavailable')),
      );
    });
  });

  group('Linux graceful degradation for Windows-only desktop capabilities', () {
    test('firewall and clipboard attachment readers degrade cleanly off Windows', () async {
      const firewall = WindowsFirewallChannel(isWindows: false);
      expect((await firewall.allowHost(program: '/opt/dsh-go/data/node/node')).outcome, WindowsFirewallOutcome.unavailable);

      const clipboard = RunnerClipboardReader(supported: false);
      expect(await clipboard.hasAttachment(), isFalse);
      expect(await clipboard.readAttachment(), isA<DesktopClipboardNone>());
    });
  });

  group('DesktopWindow.syncBrightness', () {
    const wmChannel = MethodChannel('window_manager');
    late List<MethodCall> wmCalls;

    setUp(() {
      DesktopWindow.instance.debugReset();
      wmCalls = [];
      messenger.setMockMethodCallHandler(wmChannel, (call) async {
        wmCalls.add(call);
        if (call.method == 'isFullScreen' || call.method == 'isMaximized' || call.method == 'isMinimized') {
          return false;
        }
        return true;
      });
    });

    tearDown(() {
      DesktopWindow.instance.debugReset();
      messenger.setMockMethodCallHandler(wmChannel, null);
    });

    test('calls setBrightness on Linux, deduplicates unchanged values, and resets on debugReset', () async {
      DesktopWindow.instance.debugIsLinux = true;
      DesktopWindow.instance.debugIsMacOS = false;

      await DesktopWindow.instance.syncBrightness(Brightness.dark);
      await DesktopWindow.instance.syncBrightness(Brightness.dark);
      expect(wmCalls.map((c) => (c.method, (c.arguments! as Map)['brightness'])), [('setBrightness', 'dark')]);

      await DesktopWindow.instance.syncBrightness(Brightness.light);
      await DesktopWindow.instance.syncBrightness(Brightness.light);
      expect(wmCalls.map((c) => (c.method, (c.arguments! as Map)['brightness'])), [
        ('setBrightness', 'dark'),
        ('setBrightness', 'light'),
      ]);

      // Reset clears the cached brightness so the next sync sends again.
      DesktopWindow.instance.debugReset();
      DesktopWindow.instance.debugIsLinux = true;
      DesktopWindow.instance.debugIsMacOS = false;
      await DesktopWindow.instance.syncBrightness(Brightness.light);
      expect(wmCalls, hasLength(3));
    });

    test('does nothing off Linux and swallows channel errors without throwing', () async {
      DesktopWindow.instance.debugIsLinux = false;
      DesktopWindow.instance.debugIsMacOS = false;
      await DesktopWindow.instance.syncBrightness(Brightness.dark);
      expect(wmCalls, isEmpty);

      DesktopWindow.instance.debugIsLinux = true;
      DesktopWindow.instance.debugIsMacOS = false;
      messenger.setMockMethodCallHandler(wmChannel, (call) async {
        wmCalls.add(call);
        throw MissingPluginException('No implementation found for setBrightness');
      });

      await expectLater(DesktopWindow.instance.syncBrightness(Brightness.dark), completes);
      await expectLater(DesktopWindow.instance.syncBrightness(Brightness.dark), completes);
      expect(wmCalls, hasLength(1));
    });
  });

  group('Linux frameless window chrome and brightness wiring', () {
    const wmChannel = MethodChannel('window_manager');
    late List<MethodCall> wmCalls;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AppLocale.use(AppLocale.zhCN);
      DesktopWindow.instance.debugReset();
      wmCalls = [];
      messenger.setMockMethodCallHandler(wmChannel, (call) async {
        wmCalls.add(call);
        if (call.method == 'isFullScreen' || call.method == 'isMaximized' || call.method == 'isMinimized') {
          return false;
        }
        return true;
      });
    });

    tearDown(() {
      DesktopWindow.instance.debugReset();
      AppLocale.use(AppLocale.zhCN);
      messenger.setMockMethodCallHandler(wmChannel, null);
    });

    testWidgets('shows 1px hairline and 5px DragToResizeArea on unmaximized Linux, hides on maximize without remounting', (
      tester,
    ) async {
      useDesktop(tester, const Size(1180, 760));
      DesktopWindow.instance.debugIsLinux = true;
      DesktopWindow.instance.debugIsMacOS = false;
      final window = _FakeWindowControls();
      final themeMode = ValueNotifier<ThemeMode>(ThemeMode.light);
      addTearDown(window.maximized.dispose);
      addTearDown(themeMode.dispose);

      var inits = 0;
      var taps = 0;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...desktopOverrides(),
            windowControlsProvider.overrideWithValue(window),
          ],
          child: ValueListenableBuilder<ThemeMode>(
            valueListenable: themeMode,
            builder: (context, mode, _) => MaterialApp(
              theme: testTheme(Brightness.light),
              darkTheme: testTheme(Brightness.dark),
              themeMode: mode,
              locale: AppLocale.zhCN,
              supportedLocales: AppLocale.supported,
              localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
              home: Scaffold(
                body: DesktopFrame(
                  chat: _StatefulTapProbe(
                    onInit: () => inits++,
                    onTap: () => taps++,
                  ),
                  panel: null,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Brightness synced on initial build.
      expect(
        wmCalls.where((c) => c.method == 'setBrightness').map((c) => (c.arguments! as Map)['brightness']).toList(),
        ['light'],
      );

      // Unmaximized Linux renders DragToResizeArea(resizeEdgeSize: 5) and 1px hairline overlay.
      final resizeFinder = find.byType(DragToResizeArea);
      expect(resizeFinder, findsOneWidget);
      expect(tester.widget<DragToResizeArea>(resizeFinder).resizeEdgeSize, 5.0);

      final hairlineFinder = find.byKey(const ValueKey('linux-window-hairline'));
      expect(hairlineFinder, findsOneWidget);
      final hairlineBox = tester.widget<DecoratedBox>(hairlineFinder);
      final border = (hairlineBox.decoration as BoxDecoration).border! as Border;
      expect(border.top.width, 1.0);
      expect(border.top.color, DshSurfaces.of(tester.element(hairlineFinder)).chrome.hairline);

      // Interior taps pass through DragToResizeArea & IgnorePointer hairline to the frame body.
      await tester.tap(find.byKey(const ValueKey('linux-chrome-probe-button')));
      await tester.pump();
      expect(taps, 1);

      // Dragging within the 5px left edge invokes windowManager.startResizing('left').
      final leftDrag = await tester.startGesture(const Offset(2, 400));
      await leftDrag.moveBy(const Offset(24, 0));
      await leftDrag.up();
      await tester.pump();
      await tester.pump();
      expect(
        wmCalls.where((c) => c.method == 'startResizing').map((c) => (c.arguments! as Map)['resizeEdge']).toList(),
        ['left'],
      );

      // Dragging within the 5px bottom-right corner invokes windowManager.startResizing('bottomRight').
      final cornerDrag = await tester.startGesture(const Offset(1178, 758));
      await cornerDrag.moveBy(const Offset(16, 16));
      await cornerDrag.up();
      await tester.pump();
      await tester.pump();
      expect(
        wmCalls.where((c) => c.method == 'startResizing').map((c) => (c.arguments! as Map)['resizeEdge']).toList(),
        ['left', 'bottomRight'],
      );

      // Maximizing removes both resize area and hairline without unmounting chat state.
      window.maximized.value = true;
      await tester.pump();
      expect(find.byType(DragToResizeArea), findsNothing);
      expect(find.byKey(const ValueKey('linux-window-hairline')), findsNothing);
      expect(inits, 1);

      // Restoring brings both back, still preserving chat state.
      window.maximized.value = false;
      await tester.pump();
      expect(find.byType(DragToResizeArea), findsOneWidget);
      expect(find.byKey(const ValueKey('linux-window-hairline')), findsOneWidget);
      expect(inits, 1);

      // Switching theme mode to dark syncs GTK3 brightness.
      themeMode.value = ThemeMode.dark;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        wmCalls.where((c) => c.method == 'setBrightness').map((c) => (c.arguments! as Map)['brightness']).toList(),
        ['light', 'dark'],
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('omits Linux resize area, hairline, and brightness sync off Linux or off desktop', (tester) async {
      useDesktop(tester, const Size(1180, 760));
      DesktopWindow.instance.debugIsLinux = false;
      DesktopWindow.instance.debugIsMacOS = false;

      Widget buildFrame() => ProviderScope(
        overrides: desktopOverrides(),
        child: MaterialApp(
          theme: testTheme(Brightness.light),
          locale: AppLocale.zhCN,
          supportedLocales: AppLocale.supported,
          localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
          home: const Scaffold(
            body: DesktopFrame(chat: SizedBox.expand(), panel: null),
          ),
        ),
      );

      await tester.pumpWidget(buildFrame());
      await tester.pump();
      expect(find.byType(DragToResizeArea), findsNothing);
      expect(find.byKey(const ValueKey('linux-window-hairline')), findsNothing);
      expect(wmCalls.where((c) => c.method == 'setBrightness'), isEmpty);

      // Even if debugIsLinux is true, phone tests (debugDesktop = false) draw no Linux chrome or sync.
      DesktopWindow.instance.debugIsLinux = true;
      DesktopWindow.instance.debugIsMacOS = false;
      debugDesktop = false;
      await tester.pumpWidget(buildFrame());
      await tester.pump();
      expect(find.byType(DragToResizeArea), findsNothing);
      expect(find.byKey(const ValueKey('linux-window-hairline')), findsNothing);
      expect(wmCalls.where((c) => c.method == 'setBrightness'), isEmpty);
    });
  });

  group('First-run auto-update gating on Linux', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AppLocale.use(AppLocale.zhCN);
      DesktopWindow.instance.debugReset();
    });

    tearDown(() {
      DesktopWindow.instance.debugReset();
      AppLocale.use(AppLocale.zhCN);
    });

    Widget wrapStep(Widget step, AppUpdateState updateState) => ProviderScope(
      overrides: [
        ...desktopOverrides(),
        appUpdateProvider.overrideWith(() => _FixedUpdateController(updateState)),
      ],
      child: MaterialApp(
        theme: testTheme(Brightness.light),
        locale: AppLocale.zhCN,
        supportedLocales: AppLocale.supported,
        localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
        home: Scaffold(body: SingleChildScrollView(child: step)),
      ),
    );

    testWidgets('hides Step 2 auto-update toggle and Step 4 receipt entry before load or when not checkable', (
      tester,
    ) async {
      useDesktop(tester, const Size(1180, 760));
      const unloadedState = AppUpdateState(
        loaded: false,
        installable: true,
        autoCheck: true,
        current: AppVersion(2, 1, 1),
      );
      await tester.pumpWidget(wrapStep(DesktopSetupPrefsStep(onBack: () {}, onNext: () {}), unloadedState));
      await tester.pump();
      expect(find.byKey(const ValueKey('wizard-auto-update')), findsNothing);
      expect(find.byType(Divider), findsOneWidget);

      const linuxUpdateState = AppUpdateState(
        loaded: true,
        installable: false,
        noticeOnly: false,
        autoCheck: true,
        current: AppVersion(2, 1, 1),
      );

      await tester.pumpWidget(wrapStep(DesktopSetupPrefsStep(onBack: () {}, onNext: () {}), linuxUpdateState));
      await tester.pump();
      expect(find.byKey(const ValueKey('wizard-auto-start')), findsOneWidget);
      expect(find.byKey(const ValueKey('wizard-close-to-tray')), findsOneWidget);
      expect(find.byKey(const ValueKey('wizard-auto-update')), findsNothing);
      expect(find.byType(Divider), findsOneWidget);

      await tester.pumpWidget(
        wrapStep(DesktopSetupReadyStep(phone: null, onBack: () {}, onStart: () {}), linuxUpdateState),
      );
      await tester.pump();
      expect(find.textContaining('自动检查桌面端更新'), findsNothing);
    });

    testWidgets('keeps Step 2 auto-update toggle and Step 4 receipt entry when updates are checkable', (tester) async {
      useDesktop(tester, const Size(1180, 760));
      const windowsUpdateState = AppUpdateState(
        loaded: true,
        installable: true,
        desktopInstaller: true,
        autoCheck: true,
        current: AppVersion(2, 1, 1),
      );

      await tester.pumpWidget(wrapStep(DesktopSetupPrefsStep(onBack: () {}, onNext: () {}), windowsUpdateState));
      await tester.pump();
      expect(find.byKey(const ValueKey('wizard-auto-update')), findsOneWidget);
      expect(find.byType(Divider), findsNWidgets(2));

      await tester.pumpWidget(
        wrapStep(DesktopSetupReadyStep(phone: null, onBack: () {}, onStart: () {}), windowsUpdateState),
      );
      await tester.pump();
      expect(find.textContaining('自动检查桌面端更新'), findsOneWidget);
    });
  });

  group('Linux font fallback chain', () {
    test('AppType.desktopFallback includes CJK, distro Latin sans, and Noto Color Emoji across Linux locales', () {
      final zh = AppType.desktopFallback('linux', locale: AppLocale.zhCN)!;
      expect(
        zh,
        containsAllInOrder([
          'Noto Sans CJK SC',
          'Noto Sans SC',
          'Source Han Sans SC',
          'WenQuanYi Micro Hei',
          'Noto Sans',
          'Ubuntu',
          'Adwaita Sans',
          'Cantarell',
          'Noto Color Emoji',
        ]),
      );

      for (final locale in [AppLocale.en, AppLocale.ja, AppLocale.ko, AppLocale.ru, AppLocale.es]) {
        final chain = AppType.desktopFallback('linux', locale: locale)!;
        expect(chain, containsAll(['Noto Sans', 'Ubuntu', 'Adwaita Sans', 'Cantarell', 'Noto Color Emoji']));
      }
      expect(AppType.desktopFallback('linux', locale: AppLocale.ja), contains('Noto Sans CJK JP'));
      expect(AppType.desktopFallback('linux', locale: AppLocale.ko), contains('Noto Sans CJK KR'));
    });
  });

  group('InterfacePage Linux desktop sounds gating', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AppLocale.use(AppLocale.zhCN);
    });

    tearDown(() => AppLocale.use(AppLocale.zhCN));

    Widget wrapInterface(String os) => ProviderScope(
      overrides: [
        ...desktopOverrides(),
        operatingSystemProvider.overrideWithValue(os),
      ],
      child: MaterialApp(
        theme: testTheme(Brightness.light),
        locale: AppLocale.zhCN,
        supportedLocales: AppLocale.supported,
        localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
        home: const InterfacePage(),
      ),
    );

    testWidgets('hides dead Sounds section on Linux desktop while preserving Windows desktop and mobile behavior', (
      tester,
    ) async {
      useDesktop(tester, const Size(1180, 1400));

      await tester.pumpWidget(wrapInterface('linux'));
      await tester.pump();
      expect(find.text('按 Enter 发送'), findsOneWidget);
      expect(find.text('声音'), findsNothing);
      expect(find.text('界面音效'), findsNothing);
      expect(find.text('启动音效'), findsNothing);

      await tester.pumpWidget(wrapInterface('windows'));
      await tester.pump();
      expect(find.text('声音'), findsOneWidget);
      expect(find.text('界面音效'), findsOneWidget);

      // Mobile tests running on Linux CI (debugDesktop = false) keep sounds visible.
      debugDesktop = false;
      await tester.pumpWidget(wrapInterface('linux'));
      await tester.pump();
      expect(find.text('声音与触感'), findsOneWidget);
      expect(find.text('界面音效'), findsOneWidget);
    });
  });
}

class _FakeFileStat implements FileStat {
  _FakeFileStat(this.type, this.mode);

  @override
  final FileSystemEntityType type;

  @override
  final int mode;

  @override
  DateTime get accessed => DateTime.fromMillisecondsSinceEpoch(0);

  @override
  DateTime get changed => DateTime.fromMillisecondsSinceEpoch(0);

  @override
  DateTime get modified => DateTime.fromMillisecondsSinceEpoch(0);

  @override
  int get size => 0;

  @override
  String modeString() => '';
}

class _FakeWindowControls implements WindowControls {
  @override
  final ValueNotifier<bool> fullScreen = ValueNotifier(false);

  @override
  final ValueNotifier<bool> maximized = ValueNotifier(false);

  @override
  bool get drawsKeys => true;

  @override
  void minimize() {}

  @override
  void toggleMaximize() => maximized.value = !maximized.value;

  @override
  void close() {}

  @override
  void startDragging() {}
}

class _FixedUpdateController extends AppUpdateController {
  _FixedUpdateController(this._state);
  final AppUpdateState _state;

  @override
  AppUpdateState build() => _state;
}

class _StatefulTapProbe extends StatefulWidget {
  const _StatefulTapProbe({required this.onInit, required this.onTap});

  final VoidCallback onInit;
  final VoidCallback onTap;

  @override
  State<_StatefulTapProbe> createState() => _StatefulTapProbeState();
}

class _StatefulTapProbeState extends State<_StatefulTapProbe> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) => Center(
    child: TextButton(
      key: const ValueKey('linux-chrome-probe-button'),
      onPressed: widget.onTap,
      child: const Text('probe'),
    ),
  );
}
