import 'package:flutter/material.dart';

import 'companion_chrome.dart' show companionEdge;

/// A picture or file of hers over the room: the chat's own [page] for it in a card, whose closing
/// closes the card, and she stays in sight around it.
class CompanionPreviewCard extends StatelessWidget {
  const CompanionPreviewCard({super.key, required this.page, required this.onClose});

  final Widget page;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onClose,
          child: const ColoredBox(color: Color(0x73040C16)),
        ),
        Positioned(
          left: companionEdge + 4,
          right: companionEdge + 4,
          top: padding.top + 56,
          bottom: padding.bottom + 96,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 48, offset: Offset(0, 20))],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                removeBottom: true,
                child: HeroControllerScope.none(
                  child: Navigator(
                    // Not the first page, so its own back or close pops it
                    // (a first page's would bubble up and do nothing)…
                    pages: [
                      const MaterialPage<void>(key: ValueKey('under'), child: SizedBox.shrink()),
                      MaterialPage<void>(key: ObjectKey(page), child: page),
                    ],
                    // …and then the card goes.
                    onDidRemovePage: (_) => onClose(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
