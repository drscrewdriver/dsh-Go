// `dsh/files` on desktop: what the engine made, opened or saved. The phone's guest file system,
// its output scan and its PDF renderer have no desktop version.

import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show PlatformException;
import 'package:path_provider/path_provider.dart';

import '../channels.dart';

/// What the Windows shell would run rather than show. Opening these would let a file an agent wrote
/// start itself, so they are shown in their folder instead.
const _windowsRunnable = {
  '.exe',
  '.com',
  '.bat',
  '.cmd',
  '.scr',
  '.msi',
  '.lnk',
  '.ps1',
  '.vbs',
  '.vbe',
  '.js',
  '.jse',
  '.wsf',
  '.hta',
  '.cpl',
  '.reg',
  '.jar',
  '.url',
};

/// Executables and desktop launchers on Linux: open their containing folder instead of executing.
const _linuxRunnable = {
  '.sh',
  '.bash',
  '.zsh',
  '.ksh',
  '.csh',
  '.fish',
  '.desktop',
  '.appimage',
  '.run',
  '.bin',
  '.jar',
};

/// What macOS would run, install or let change its settings: shown in Finder instead.
const _macosRunnable = {
  ..._linuxRunnable,
  '.app',
  '.command',
  '.tool',
  '.terminal',
  '.workflow',
  '.action',
  '.shortcut',
  '.pkg',
  '.mpkg',
  '.prefpane',
  '.saver',
  '.mobileconfig',
  '.inetloc',
  '.fileloc',
  '.webloc',
};

typedef DesktopOpenCommand = ({String executable, List<String> arguments});
typedef DesktopProcessRunner = Future<ProcessResult> Function(String executable, List<String> arguments);
typedef DesktopFileStat = Future<FileStat> Function(String path);

@visibleForTesting
String? debugFilesOperatingSystem;

@visibleForTesting
Map<String, String>? debugFilesEnvironment;

@visibleForTesting
Future<Directory?> Function()? debugDownloadsDirectory;

@visibleForTesting
DesktopProcessRunner? debugProcessRunner;

@visibleForTesting
DesktopFileStat? debugFileStat;

@visibleForTesting
void debugResetFilesChannel() {
  debugFilesOperatingSystem = null;
  debugFilesEnvironment = null;
  debugDownloadsDirectory = null;
  debugProcessRunner = null;
  debugFileStat = null;
}

String _extension(String path) {
  final dot = path.lastIndexOf('.');
  return dot < 0 || path.lastIndexOf(RegExp(r'[\\/]')) > dot ? '' : path.substring(dot).toLowerCase();
}

String _parentDirectory(String path) {
  final trimmed = path.replaceFirst(RegExp(r'[\\/]+$'), '');
  final sep = trimmed.lastIndexOf(RegExp(r'[\\/]'));
  if (sep < 0) return '.';
  if (sep == 0) return trimmed[0];
  return trimmed.substring(0, sep);
}

@visibleForTesting
DesktopOpenCommand desktopOpenCommand(String path, {String? operatingSystem, bool isExecutable = false}) {
  final os = operatingSystem ?? Platform.operatingSystem;
  final ext = _extension(path);
  if (os == 'windows') {
    if (_windowsRunnable.contains(ext)) {
      return (executable: 'explorer.exe', arguments: ['/select,$path']);
    }
    return (executable: 'explorer.exe', arguments: [path]);
  }
  if (os == 'macos') {
    // An executable without an extension would open in Terminal, running.
    if (_macosRunnable.contains(ext) || (ext.isEmpty && isExecutable)) {
      return (executable: 'open', arguments: ['-R', path]);
    }
    return (executable: 'open', arguments: [path]);
  }
  // Only treat executable-bit files as runnable when extensionless so NTFS/FAT mounts (0755) never hijack documents.
  if (_linuxRunnable.contains(ext) || (ext.isEmpty && isExecutable)) {
    return (executable: 'xdg-open', arguments: [_parentDirectory(path)]);
  }
  return (executable: 'xdg-open', arguments: [path]);
}

@visibleForTesting
Directory? resolveDesktopDownloadsFolder({
  required Directory? downloadsDir,
  Map<String, String>? environment,
  String? operatingSystem,
  String? pathSeparator,
}) {
  final os = operatingSystem ?? Platform.operatingSystem;
  final sep = pathSeparator ?? Platform.pathSeparator;
  final Directory base;
  if (downloadsDir != null && downloadsDir.path.trim().isNotEmpty) {
    base = downloadsDir;
  } else {
    final env = environment ?? Platform.environment;
    final home = (os == 'windows' ? env['USERPROFILE'] ?? env['HOME'] : env['HOME'])?.trim();
    if (home == null || home.isEmpty) return null;
    final trimmedHome = home.replaceFirst(RegExp(r'[\\/]+$'), '');
    base = Directory('$trimmedHome${sep}Downloads');
  }
  final trimmedBase = base.path.replaceFirst(RegExp(r'[\\/]+$'), '');
  return Directory('$trimmedBase${sep}DSH-Go');
}

Future<Object?> handleFilesChannel(String method, Object? arguments) async {
  final args = arguments is Map ? arguments : const {};
  switch (method) {
    case 'open':
      final path = args['path'] as String;
      final os = debugFilesOperatingSystem ?? Platform.operatingSystem;
      var isExecutable = false;
      if (os != 'windows' && _extension(path).isEmpty) {
        final stat = await (debugFileStat ?? FileStat.stat)(path);
        isExecutable = stat.type == FileSystemEntityType.file && (stat.mode & 0x49) != 0;
      }
      final cmd = desktopOpenCommand(path, operatingSystem: os, isExecutable: isExecutable);
      final run = debugProcessRunner ?? Process.run;
      try {
        final result = await run(cmd.executable, cmd.arguments);
        // explorer answers 1 even when it worked; non-Windows openers report failures via exit code.
        if (os != 'windows' && result.exitCode != 0) {
          final stderr = result.stderr is String ? (result.stderr as String).trim() : '';
          throw PlatformException(
            code: 'open_failed',
            message: stderr.isNotEmpty ? stderr : '${cmd.executable} exited with ${result.exitCode}',
          );
        }
      } on ProcessException catch (error) {
        throw PlatformException(code: 'open_failed', message: error.message);
      }
      return null;
    case 'saveToDownloads':
      final os = debugFilesOperatingSystem ?? Platform.operatingSystem;
      final downloads = await (debugDownloadsDirectory ?? getDownloadsDirectory)();
      final folder = resolveDesktopDownloadsFolder(
        downloadsDir: downloads,
        environment: debugFilesEnvironment,
        operatingSystem: os,
      );
      if (folder == null) {
        throw PlatformException(code: 'downloads_unavailable', message: 'Downloads directory is unavailable');
      }
      await folder.create(recursive: true);
      final name = (args['name'] as String).split(RegExp(r'[\\/]')).last;
      return saveDownload(File(args['path'] as String), folder, name);
    case 'resolveGuest':
      return null;
    case 'listOutputs':
      return const <Object?>[];
  }
  return DesktopChannels.notAvailable;
}

Future<String> saveDownload(File source, Directory folder, String name) async {
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final extension = name.substring(stem.length);
  for (var i = 0; ; i++) {
    final candidate = i == 0 ? name : '$stem ($i)$extension';
    final target = File('${folder.path}${Platform.pathSeparator}$candidate');
    try {
      await target.create(exclusive: true);
    } on PathExistsException {
      continue;
    }
    try {
      return (await source.copy(target.path)).path;
    } on FileSystemException {
      await target.delete();
      rethrow;
    }
  }
}
