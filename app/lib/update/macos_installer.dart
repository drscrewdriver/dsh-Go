import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../desktop/runner_channel.dart';
import '../desktop/window.dart';
import '../state/app_info.dart';
import 'installer.dart';
import 'release.dart';
import 'version.dart';

typedef MacCommand = Future<ProcessResult> Function(String executable, List<String> arguments);

/// Mac updates: the new version is copied out of the verified `.dmg`, checked, put where this one is
/// (`replaceApp` in macos/Runner/DesktopChannel.swift) and opened once this one has quit. Where macOS
/// won't have that (the app runs from its disk image, or belongs to another account), the `.dmg` opens
/// in Finder to be dragged over by hand ([openWithSystemInstaller]).
class MacUpdateInstaller implements UpdateInstaller {
  MacUpdateInstaller({
    MethodChannel? channel,
    String? currentVersion,
    String? executable,
    MacCommand? run,
    Future<void> Function(int pid, String app)? reopen,
    Future<Directory> Function()? temporary,
    Future<void> Function()? onQuit,
  }) : _channel = channel ?? runnerChannel,
       _currentVersion = currentVersion ?? AppInfo.version,
       _app = appOf(executable ?? Platform.resolvedExecutable),
       _run = run ?? Process.run,
       _reopen = reopen ?? _openAfter,
       _temporary = temporary ?? getTemporaryDirectory,
       _onQuit = onQuit ?? DesktopWindow.instance.quit;

  final MethodChannel _channel;
  final String _currentVersion;

  /// This app's bundle; null when it isn't in one.
  final String? _app;
  final MacCommand _run;
  final Future<void> Function(int pid, String app) _reopen;
  final Future<Directory> Function() _temporary;
  final Future<void> Function() _onQuit;

  /// `/Applications/DSH Go.app` of `/Applications/DSH Go.app/Contents/MacOS/DSH Go`.
  @visibleForTesting
  static String? appOf(String executable) => RegExp(r'^(.+\.app)/Contents/MacOS/[^/]+$').firstMatch(executable)?[1];

  static Future<void> _openAfter(int pid, String app) => Process.start('/bin/sh', [
    '-c',
    r'while kill -0 "$0" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open "$1"',
    '$pid',
    app,
  ], mode: ProcessStartMode.detached);

  @override
  Future<InstalledApp> installedApp() async => InstalledApp(
    // As on Windows: a manifest's build number is Android's.
    versionName: AppVersion.tryParse(_currentVersion)?.name ?? _currentVersion.split('+').first,
    abi: desktopAssetKey,
  );

  @override
  Future<bool> canRequestInstalls() async => true;

  @override
  Future<bool> openInstallPermission() async => false;

  /// A disk image ends in a block that starts with `koly`.
  @override
  Future<ApkInspection> inspect(String path) async {
    try {
      final file = await File(path).open();
      try {
        final length = await file.length();
        if (length < 512) return const ApkInspection(valid: false);
        await file.setPosition(length - 512);
        final valid = String.fromCharCodes(await file.read(4)) == 'koly';
        return ApkInspection(valid: valid, signatureMatches: valid ? true : null);
      } finally {
        await file.close();
      }
    } on FileSystemException {
      return const ApkInspection(valid: false);
    }
  }

  @override
  Future<InstallResult> install(String path) async {
    final app = _app;
    if (app == null) return const InstallResult(InstallStatus.failure);
    final work = await (await _temporary()).createTemp('dsh-go-update-');
    final volume = '${work.path}/volume', next = '${work.path}/${app.split('/').last}';
    try {
      if (!await _ok('/usr/bin/hdiutil', ['attach', path, '-nobrowse', '-readonly', '-noautoopen', '-mountpoint', volume])) {
        return const InstallResult(InstallStatus.invalid);
      }
      final bool copied;
      try {
        final apps = await Directory(volume).list().where((e) => e is Directory && e.path.endsWith('.app')).toList();
        copied = apps.length == 1 && await _ok('/usr/bin/ditto', [apps.single.path, next]);
      } finally {
        await _run('/usr/bin/hdiutil', ['detach', volume, '-force']);
      }
      if (!copied || !await _ok('/usr/bin/codesign', ['--verify', '--deep', '--strict', next])) {
        return const InstallResult(InstallStatus.invalid);
      }
      if (await _info(next, 'CFBundleIdentifier') != await _info(app, 'CFBundleIdentifier')) {
        return const InstallResult(InstallStatus.invalid);
      }
      final version = AppVersion.tryParse(await _info(next, 'CFBundleShortVersionString'));
      if (AppVersion.tryParse(_currentVersion)?.withBuild(null) case final current? when version == null || current.isNewerThan(version)) {
        return const InstallResult(InstallStatus.downgrade);
      }
      final team = await _team(app);
      if (team != null && team != await _team(next)) return const InstallResult(InstallStatus.signature);
      if (await _channel.invokeMethod<bool>('replaceApp', {'path': next}) != true) {
        return const InstallResult(InstallStatus.failure);
      }
    } on PlatformException catch (error) {
      return InstallResult(InstallStatus.failure, error.message);
    } finally {
      await work.delete(recursive: true).catchError((_) => work);
    }
    try {
      await _reopen(pid, app);
    } on ProcessException {
      // The new version is in place either way: it is opened by hand then.
    }
    // After the controller has settled, as on Windows.
    unawaited(Future<void>.delayed(const Duration(milliseconds: 120), _onQuit));
    return const InstallResult(InstallStatus.success);
  }

  @override
  Future<bool> openWithSystemInstaller(String path) => _ok('/usr/bin/open', [path]);

  Future<bool> _ok(String executable, List<String> arguments) async =>
      (await _run(executable, arguments)).exitCode == 0;

  Future<String?> _info(String app, String key) async {
    final read = await _run('/usr/bin/plutil', ['-extract', key, 'raw', '-o', '-', '$app/Contents/Info.plist']);
    return read.exitCode == 0 ? '${read.stdout}'.trim() : null;
  }

  /// Who signed [app]; null for a build without a developer's certificate.
  Future<String?> _team(String app) async {
    final described = await _run('/usr/bin/codesign', ['-dv', app]);
    final team = RegExp(r'^TeamIdentifier=(\w+)$', multiLine: true).firstMatch('${described.stderr}')?[1];
    return team;
  }
}
