import 'dart:async';

import 'package:dsh_client/dsh_client.dart' show RoomTask;
import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../common/expand_reveal.dart';
import 'hive_ask.dart';
import 'hive_bits.dart';

/// A decision about a room's task that only the person can make, answered where it is shown:
/// one of its choices, or words of their own.
class HiveQuestionCard extends StatefulWidget {
  const HiveQuestionCard({super.key, required this.room, required this.task, this.where = '', this.onOpen});

  final HiveRoom room;
  final RoomTask task;

  /// The room it is about, where that is not plain from the page.
  final String where;

  /// Into the room.
  final VoidCallback? onOpen;

  @override
  State<HiveQuestionCard> createState() => _HiveQuestionCardState();
}

class _HiveQuestionCardState extends State<HiveQuestionCard> {
  bool _other = false;
  int _sending = -1;

  Future<bool> _answer(String text, [int index = -1]) async {
    final watch = widget.room.source.watch;
    if (watch == null || _sending >= 0) return false;
    Feel.press();
    setState(() => _sending = index);
    final taken = await hiveTry(context, () => watch.answer(widget.room.id, widget.task.id, text));
    if (mounted) setState(() => _sending = -1);
    return taken;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), task = widget.task, seat = widget.room.view.seats[task.who];
    return HivePane(
      solid: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            HiveAskHead(
              agent: seat?.agent ?? '',
              name: seat == null ? '' : hiveSeatName(seat),
              asks: l10n.hiveAskAsksYou,
              where: widget.where,
              onOpen: widget.onOpen,
              open: l10n.hiveKeyRoom(widget.room.view.title),
            ),
            const SizedBox(height: 10),
            Text(
              task.question ?? task.title,
              style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600, height: 1.4),
            ),
            if (task.options.isNotEmpty) ...[
              const SizedBox(height: 12),
              HiveChoices(
                options: task.options,
                sending: _sending,
                onPick: (index) => unawaited(_answer(task.options[index], index)),
                last: HiveKey(label: l10n.roomOther, height: 38, onTap: () => setState(() => _other = !_other)),
              ),
            ],
            ExpandReveal(
              open: _other || task.options.isEmpty,
              child: Padding(
                padding: const EdgeInsets.only(top: 10),
                child: HiveInput(hint: l10n.hiveAskOwnWords, onSend: _answer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
