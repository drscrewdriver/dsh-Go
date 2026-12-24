// `dsh/desktop`: what the desktop runners do for the window that no plugin does (clipboard
// attachments, files dropped in, starting at sign-in; the tray on Windows, the menu bar on a Mac).
// Windows answers in windows/runner/flutter_window.cpp, macOS in macos/Runner/DesktopChannel.swift;
// Linux has no such runner side.
//
// Several parts of the app get calls back over it (`onTrayAction`, `onDropHover`, `onDropFiles`,
// `onMenu`): one handler table keeps them from replacing each other.

import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// Whether this system's runner answers the calls every runner with a native side has.
bool get hasRunnerChannel => Platform.isWindows || Platform.isMacOS;

const runnerChannel = MethodChannel('dsh/desktop');

typedef RunnerCallHandler = Future<Object?> Function(Object? arguments);

final _handlers = <String, RunnerCallHandler>{};
bool _attached = false;

Future<Object?> _dispatch(MethodCall call) async {
  final handler = _handlers[call.method];
  if (handler == null) return null;
  return handler(call.arguments);
}

void addRunnerCallHandler(String method, RunnerCallHandler handler) {
  _handlers[method] = handler;
  if (!_attached) {
    runnerChannel.setMethodCallHandler(_dispatch);
    _attached = true;
  }
}

void removeRunnerCallHandler(String method) {
  _handlers.remove(method);
  if (_handlers.isEmpty && _attached) {
    runnerChannel.setMethodCallHandler(null);
    _attached = false;
  }
}
