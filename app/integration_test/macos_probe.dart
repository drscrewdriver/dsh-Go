// What only a real Mac answers, from inside the app: the login keychain without a provisioning
// profile, a WebView's page and what shows behind it, the login item, and an update replacing the
// running app. tooling/desktop/macos/probe.sh builds this entry, runs it and checks what it left.
//
//   DSH_PROBE_OUT   folder for probe.json
//   DSH_PROBE_DMG   the disk image to update to, last: the app then quits and the new one opens

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/desktop/channels.dart';
import 'package:dsh_app/desktop/runner_channel.dart';
import 'package:dsh_app/desktop/window.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_app/ui/plugins/islands/island_platform.dart';
import 'package:dsh_app/ui/web/web_view_background.dart';
import 'package:dsh_app/ui/web/web_view_guard.dart';
import 'package:dsh_app/update/macos_installer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

class _Binding extends WidgetsFlutterBinding {
  @override
  BinaryMessenger createBinaryMessenger() => withDesktopChannels(super.createBinaryMessenger());
}

final _found = <String, Object?>{};

Future<void> _look(String what, Future<Object?> Function() look) async {
  try {
    _found[what] = await look().timeout(const Duration(seconds: 30));
  } on Object catch (error) {
    _found[what] = 'failed: $error';
  }
}

Future<void> main() async {
  _Binding();
  final out = Directory(Platform.environment['DSH_PROBE_OUT']!);
  await DesktopWindow.instance.init();

  await _look('keychain', () async {
    const storage = AppSecureStorage();
    await storage.write(key: 'probe', value: '钥匙');
    final read = await storage.read(key: 'probe');
    await storage.delete(key: 'probe');
    return read == '钥匙' && await storage.read(key: 'probe') == null;
  });

  final page = WebViewController(), said = Completer<String>();
  runApp(ColoredBox(color: const Color(0xFF00C853), child: WebViewWidget(controller: page)));
  await _look('webView', () async {
    await Future.wait([
      page.setJavaScriptMode(JavaScriptMode.unrestricted),
      page.setBackdrop(Colors.transparent),
      page.addJavaScriptChannel('Probe', onMessageReceived: (m) => said.complete(m.message)),
    ]);
    final attached = await IslandPlatform.instance.attach(WebViewGuard.identifierOf(page)!, dark: true, textZoom: 100);
    await page.loadHtmlString(
      '<body style="margin:0"><script>Probe.postMessage(String(matchMedia("(prefers-color-scheme: dark)").matches))</script>',
    );
    return [attached, await said.future];
  });
  // Green all over is a page the app shows through (probe.sh looks at a picture of it).
  await Future<void>.delayed(const Duration(seconds: 2));
  File('${out.path}/webview').writeAsStringSync('');
  await Future<void>.delayed(const Duration(seconds: 4));

  await _look('loginItem', () async {
    final on = await DesktopWindow.instance.setAutoStart(true);
    final seen = await runnerChannel.invokeMethod<bool>('getAutoStart');
    return [on, seen, await DesktopWindow.instance.setAutoStart(false)];
  });

  final dmg = Platform.environment['DSH_PROBE_DMG'];
  if (dmg != null) {
    final updater = MacUpdateInstaller();
    await _look('dmg', () async => (await updater.inspect(dmg)).valid);
    await _look('update', () async {
      final result = await updater.install(dmg);
      return [result.status.name, result.message];
    });
  }
  File('${out.path}/probe.json').writeAsStringSync(jsonEncode(_found));
  if (_found['update'] case [final Object status, _] when status == 'success') return;
  exit(0);
}
