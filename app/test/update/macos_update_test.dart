// Mac updates: which file of a release is this Mac's, and what happens to the disk image.

import 'dart:io';

import 'package:dsh_app/update/installer.dart';
import 'package:dsh_app/update/macos_installer.dart';
import 'package:dsh_app/update/release.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('dsh/desktop');
  const app = '/Applications/DSH Go.app';
  late Directory temporary;
  late List<String> commands;
  late List<MethodCall> calls;
  late Map<String, ProcessResult> answers;
  late List<String> reopened;
  late int quits;

  ProcessResult result(int code, [String err = '', String out = '']) => ProcessResult(0, code, out, err);

  setUp(() {
    debugDesktopAssetKey = 'macos-arm64';
    temporary = Directory.systemTemp.createTempSync('dsh-mac-update-');
    commands = [];
    calls = [];
    answers = {};
    reopened = [];
    quits = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
  });

  tearDown(() {
    debugDesktopAssetKey = null;
    messenger.setMockMethodCallHandler(channel, null);
    temporary.deleteSync(recursive: true);
  });

  MacUpdateInstaller installer({String executable = '$app/Contents/MacOS/DSH Go'}) => MacUpdateInstaller(
    currentVersion: '2.3.0+12222116',
    executable: executable,
    temporary: () async => temporary,
    reopen: (_, app) async => reopened.add(app),
    onQuit: () async => quits++,
    run: (command, arguments) async {
      final name = command.split('/').last;
      final said = name == 'ditto' ? name : '$name ${arguments.first}';
      commands.add(said);
      // hdiutil's mount: one app in it.
      if (said == 'hdiutil attach') Directory('${arguments.last}/DSH Go.app').createSync(recursive: true);
      if (name == 'plutil') {
        final which = '${arguments[1]} ${arguments.last.startsWith(app) ? 'this' : 'next'}';
        return answers[which] ?? result(0, '', arguments[1] == 'CFBundleIdentifier' ? 'ours\n' : '2.4.0\n');
      }
      final signed = said == 'codesign -dv' ? '$said ${arguments.last == app ? 'this' : 'next'}' : said;
      return answers[signed] ?? result(0);
    },
  );

  test("a release's own file for this Mac, by name and in update.json", () {
    Map<String, Object?> asset(String name) => {'name': name, 'browser_download_url': 'https://example.test/$name'};
    final release = parseGithubRelease({
      'tag_name': 'v2.4.0',
      'assets': [
        for (final name in ['dsh-go-windows-x64-2.4.0-setup.exe', 'dsh-go-macos-x64-2.4.0.dmg', 'dsh-go-macos-arm64-2.4.0.dmg'])
          asset(name),
      ],
    });
    expect(release.desktopAsset?.name, 'dsh-go-macos-arm64-2.4.0.dmg');

    final manifest = parseUpdateManifest({
      'version': '2.4.0',
      'assets': {
        for (final key in ['windows-x64', 'macos-x64', 'macos-arm64']) key: {'name': 'dsh-go-$key-2.4.0.dmg'},
      },
    });
    expect(manifest.desktopAsset?.name, 'dsh-go-macos-arm64-2.4.0.dmg');
    expect((manifest.toManifestJson()['assets']! as Map).keys, ['macos-arm64']);
  });

  test('installs in place: copies, checks, replaces, then quits and opens the new one', () async {
    expect((await installer().installedApp()).versionName, '2.3.0');
    final done = await installer().install('/tmp/new.dmg');
    expect(done.status, InstallStatus.success);
    expect(commands, [
      'hdiutil attach',
      'ditto',
      'hdiutil detach',
      'codesign --verify',
      'plutil -extract',
      'plutil -extract',
      'plutil -extract',
      'codesign -dv',
    ]);
    expect((calls.single.arguments as Map)['path'], endsWith('/DSH Go.app'));
    expect(calls.single.method, 'replaceApp');
    expect(reopened, [app]);
    expect(temporary.listSync(), isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(quits, 1);
  });

  test('nothing is replaced by a broken or foreign app', () async {
    answers['codesign --verify'] = result(1);
    expect((await installer().install('/tmp/new.dmg')).status, InstallStatus.invalid);

    answers = {
      'codesign -dv this': result(0, 'Identifier=x\nTeamIdentifier=ABCDE12345\n'),
      'codesign -dv next': result(0, 'Identifier=x\nTeamIdentifier=not set\n'),
    };
    expect((await installer().install('/tmp/new.dmg')).status, InstallStatus.signature);

    answers = {'CFBundleIdentifier next': result(0, '', 'someone.else\n')};
    expect((await installer().install('/tmp/new.dmg')).status, InstallStatus.invalid);

    answers = {'CFBundleShortVersionString next': result(0, '', '2.2.0\n')};
    expect((await installer().install('/tmp/new.dmg')).status, InstallStatus.downgrade);

    answers = {'hdiutil attach': result(1)};
    expect((await installer().install('/tmp/new.dmg')).status, InstallStatus.invalid);
    expect(calls, isEmpty);
    expect(reopened, isEmpty);
    expect(quits, 0);
  });

  test('macOS refusing the replacement leaves the disk image to open by hand', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => throw PlatformException(code: 'replace_failed', message: 'no'));
    final refused = await installer().install('/tmp/new.dmg');
    expect((refused.status, refused.message), (InstallStatus.failure, 'no'));
    expect(quits, 0);
    expect(await installer().openWithSystemInstaller('/tmp/new.dmg'), isTrue);
    expect(commands.last, 'open /tmp/new.dmg');
    // Not in a bundle at all (flutter run from a terminal).
    expect((await installer(executable: '/x/dsh').install('/tmp/new.dmg')).status, InstallStatus.failure);
  });

  test('only a disk image counts as one', () async {
    final file = File('${temporary.path}/a.dmg');
    file.writeAsBytesSync([...List.filled(600, 1), ...'koly'.codeUnits, ...List.filled(508, 0)]);
    expect((await installer().inspect(file.path)).valid, isTrue);
    file.writeAsStringSync('<html>' * 200);
    expect((await installer().inspect(file.path)).valid, isFalse);
    expect((await installer().inspect('${temporary.path}/none.dmg')).valid, isFalse);
  });
}
