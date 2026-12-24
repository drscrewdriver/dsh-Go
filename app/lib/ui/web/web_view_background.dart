import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../desktop/runner_channel.dart';
import 'web_view_guard.dart';

extension WebViewBackground on WebViewController {
  /// [setBackgroundColor], on a Mac too: webview_flutter has none there and throws, before it even
  /// returns a future, so the page being set up would never load.
  Future<void> setBackdrop(Color color) async {
    if (defaultTargetPlatform != TargetPlatform.macOS) return setBackgroundColor(color);
    final id = WebViewGuard.identifierOf(this);
    if (id == null) return;
    try {
      await runnerChannel.invokeMethod<void>('setWebViewBackground', {'id': id, 'color': color.toARGB32()});
    } on MissingPluginException {
      // A test has no runner.
    }
  }
}
