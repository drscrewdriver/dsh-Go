// Under her words on her stage: the room of the hive she speaks of, for as long as it is at
// work. A swipe puts it away; where there are more, dots go between them and the count opens
// all of them.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../companion/companion_hive.dart';
import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../common/pressable.dart';
import '../common/smooth_size.dart';
import '../theme/theme.dart';
import 'companion_hive_card.dart';
import 'companion_keys.dart' show companionFade;

class CompanionHiveDock extends ConsumerStatefulWidget {
  const CompanionHiveDock({
    super.key,
    required this.room,
    required this.speaking,
    required this.onDismissed,
    this.onDismissRoom,
    this.allActiveRooms = const [],
    this.onOpenHub,
  });

  /// The room her last words were about.
  final String? room;
  final bool speaking;
  final VoidCallback onDismissed;

  /// Told each room put away, so it stays away when the dock is made again.
  final ValueChanged<String>? onDismissRoom;

  /// The rest that are at work or wait for the person.
  final List<CompanionHiveRoom> allActiveRooms;

  /// All of them, on their own sheet.
  final VoidCallback? onOpenHub;

  @override
  ConsumerState<CompanionHiveDock> createState() => _CompanionHiveDockState();
}

class _CompanionHiveDockState extends ConsumerState<CompanionHiveDock> {
  int _at = 0;
  final _away = <String>{};

  @override
  void didUpdateWidget(CompanionHiveDock old) {
    super.didUpdateWidget(old);
    if (widget.room != old.room) {
      _at = 0;
      _away.remove(widget.room);
    }
    _away.retainAll({
      ?widget.room,
      for (final room in widget.allActiveRooms)
        if (!room.finished) room.id,
    });
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.room;
    final kept = ref.watch(companionHiveProvider.select((hive) => hive.room(id ?? '')));
    // It stays while the room is at work, and leaves with what she says once that is over.
    final spoken = id != null && (widget.speaking || (kept != null && !kept.finished)) ? id : null;
    final rooms = [
      for (final room in {
        ?spoken,
        for (final room in widget.allActiveRooms)
          if (!room.finished) room.id,
      })
        if (!_away.contains(room)) room,
    ];
    final at = rooms.isEmpty ? 0 : _at.clamp(0, rooms.length - 1);
    final shown = rooms.elementAtOrNull(at);
    final duration = AppMotion.of(context, AppMotion.emphasized);
    return SmoothSize(
      duration: duration,
      curve: AppMotion.glide,
      alignment: Alignment.bottomCenter,
      child: AnimatedSwitcher(
        duration: duration,
        switchInCurve: AppMotion.enter,
        switchOutCurve: AppMotion.exit,
        transitionBuilder: companionFade,
        layoutBuilder: (current, previous) =>
            Stack(alignment: Alignment.bottomCenter, children: [...previous, ?current]),
        child: shown == null
            ? const SizedBox(width: double.infinity)
            : Column(
                key: ValueKey('dock-$shown'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  Dismissible(
                    key: ValueKey('hive-$shown'),
                    onDismissed: (_) {
                      setState(() {
                        _away.add(shown);
                        // The next one takes its place.
                        if (at == rooms.length - 1) _at = 0;
                      });
                      widget.onDismissRoom?.call(shown);
                      if (shown == spoken || rooms.length == 1) widget.onDismissed();
                    },
                    child: CompanionHiveCard(room: shown, onStage: true),
                  ),
                  if (rooms.length > 1) _more(context, rooms.length, at),
                ],
              ),
      ),
    );
  }

  Widget _more(BuildContext context, int count, int at) {
    final theme = Theme.of(context);
    final quiet = DshColors.of(context).textTertiary;
    return SizedBox(
      height: 26,
      child: Row(
        children: [
          const SizedBox(width: 12),
          for (var i = 0; i < count; i++)
            GestureDetector(
              key: ValueKey('companion-hive-dock-dot-$i'),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (i == at) return;
                Feel.tick();
                setState(() => _at = i);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 3),
                child: AnimatedContainer(
                  duration: AppMotion.of(context, AppMotion.quick),
                  width: i == at ? 14 : 4,
                  height: 4,
                  decoration: ShapeDecoration(
                    color: i == at ? theme.colorScheme.onSurfaceVariant : quiet.withValues(alpha: 0.5),
                    shape: const StadiumBorder(),
                  ),
                ),
              ),
            ),
          const Spacer(),
          if (widget.onOpenHub case final open?)
            Pressable(
              key: const ValueKey('companion-hive-dock-more'),
              onTap: open,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                child: Text(
                  context.l10n.companionHiveMoreRooms(count - 1),
                  style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: quiet)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
