import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../platform.dart';
import '../window.dart';

/// macOS keeps its three window buttons over whatever page is in front. A page over the whole window
/// clears them as it clears a phone's status bar; the desktop frame has a title bar for them and
/// takes this inset away.
class MacWindowInsets extends StatelessWidget {
  const MacWindowInsets({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final window = DesktopWindow.instance;
    if (!isDesktop || !window.isMacOS) return child;
    return ValueListenableBuilder<bool>(
      valueListenable: window.isFullScreen,
      child: child,
      builder: (context, fullScreen, child) {
        final media = MediaQuery.of(context);
        final top = fullScreen ? 0.0 : desktopTitleBar;
        return MediaQuery(
          data: media.copyWith(
            padding: media.padding.copyWith(top: math.max(media.padding.top, top)),
            viewPadding: media.viewPadding.copyWith(top: math.max(media.viewPadding.top, top)),
          ),
          child: child!,
        );
      },
    );
  }
}
