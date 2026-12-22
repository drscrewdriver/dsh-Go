// A room: what its members say and settle down the page, and under it what goes on right now,
// what waits for the person, and the line they write on. On a phone the rest of what there is
// to know about it is a pull to the left away; on a wide page its tasks stand beside the talk.
//
// ```
//  (‹) (⬡ 登录重构                 )      (✳◎🐋)     room_header.dart
//        3 个 Agent
//
//   ◎ Codex                                          room_talk.dart, room_rows.dart
//   找到了：连点两次会发出两个请求。
//   看原文 · 197 字 ⌄
//                         ( 好，先发测试版。 )
//
//   ( ⬡ Codex  编辑 login_test.dart  +1 ⌃ ) (■)      room_dock.dart
//   ( +  对大家说…                      ↑ )          room_composer.dart
// ```

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../desktop/ui/file_drop_overlay.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../../state/hive_talk_style.dart';
import '../common/empty_view.dart';
import '../shell/page_frame.dart';
import '../theme/theme.dart';
import 'hive_ask.dart';
import 'hive_bits.dart';
import 'hive_front.dart';
import 'hive_items.dart';
import 'hive_page.dart' show HivePage, hiveClockProvider;
import 'hive_panel.dart' show openHiveSession;
import 'hive_question.dart';
import 'room_board.dart';
import 'room_composer.dart';
import 'room_dock.dart';
import 'room_header.dart';
import 'room_members.dart';
import 'room_side.dart';
import 'room_talk.dart';

class RoomPage extends ConsumerStatefulWidget {
  const RoomPage({super.key, required this.room});

  final String room;

  static Route<void> route(String room) => MaterialPageRoute<void>(
    builder: (_) => HiveInFront(
      room: room,
      child: RoomPage(room: room),
    ),
  );

  @override
  ConsumerState<RoomPage> createState() => _RoomPageState();
}

class _RoomPageState extends ConsumerState<RoomPage> {
  late final Timer _clock;

  // They keep what they hold as the page goes from narrow to wide and back.
  final _composer = GlobalKey<RoomComposerState>(), _talk = GlobalKey();
  final _side = GlobalKey<RoomSideSheetState>(), _dial = GlobalKey();

  /// Whom the next words are for: a seat; null: everybody.
  String? _to;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 10), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _clock.cancel();
    super.dispose();
  }

  void _sayTo(String? seat) {
    setState(() => _to = seat);
    _composer.currentState?.focus();
  }

  void _left(String seat) {
    if (_to == seat && mounted) setState(() => _to = null);
  }

  /// Into [cell]'s own conversation, laid over this room: the room stays as it is to come back to.
  void _enter(HiveModel model, HiveRoom room, HiveCell cell) {
    if (cell.isYou || model.devices.length <= cell.device || cell.device < 0) return;
    unawaited(openHiveSession(ref, Navigator.of(context), model, cell, from: room.view.title));
  }

  Future<void> _members(HiveModel model, HiveRoom room) async {
    final picked = await showRoomMembers(context, room: room, onSeatRemoved: _left);
    if (picked == null || !mounted) return;
    if (picked.deleted) return unawaited(Navigator.of(context).maybePop());
    if (picked.enter case final cell?) return _enter(model, room, cell);
    _sayTo(picked.sayTo);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), size = MediaQuery.sizeOf(context);
    final model = ref.watch(hiveProvider), room = model.room(widget.room), now = ref.read(hiveClockProvider)();
    if (room == null) {
      return AppPage.list(
        title: '',
        children: [EmptyView(title: l10n.agentSettingsUnavailable)],
      );
    }
    final view = room.view, watch = room.source.watch, wide = size.width >= HivePage.wideMin;
    void enter(HiveCell cell) => _enter(model, room, cell);

    final talk = Column(
      children: [
        Expanded(
          child: RoomTalk(
            key: _talk,
            room: room,
            model: model,
            now: now,
            style: ref.watch(hiveTalkStyleProvider),
            onEnter: enter,
          ),
        ),
        // What waits under the talk: work going on, what is held up, the line to write on.
        RoomDock(room: room, model: model, now: now, stuck: model.stuck(room, now), opens: !wide, onOpen: enter),
        HiveAsks(
          asks: hiveAsksOf(model, room: room.id),
          titled: false,
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
          onAnswer: (ask, {option, text}) => answerHiveAsk(model, ask, option: option, text: text),
          onAllowForRoom: (ask) => allowHiveAskForRoom(model, ask, room: room),
          onApproveAllOnce: (asks) => approveAllHiveAskViewsOnce(model, asks),
          onOpen: (ask) {
            if (model.cells[ask.cell] case final cell?) enter(cell);
          },
          also: _waits(room, model, enter),
        ),
        if (!room.over && room.away.isNotEmpty)
          Container(
            alignment: AlignmentDirectional.centerStart,
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 6),
            child: Text(
              l10n.roomAway(room.away.map((seat) => hiveSeatName(seat)).join('、')),
              style: theme.textTheme.labelMedium?.copyWith(color: DshColors.of(context).textTertiary),
            ),
          ),
        if (watch != null)
          Padding(
            padding: EdgeInsets.fromLTRB(
              12,
              4,
              12,
              10 + (MediaQuery.viewInsetsOf(context).bottom > 0 ? 0 : MediaQuery.paddingOf(context).bottom),
            ),
            child: RoomComposer(
              key: _composer,
              room: room,
              watch: watch,
              to: view.seats[_to],
              onEverybody: () => setState(() => _to = null),
            ),
          ),
      ],
    );

    return DesktopDropOverlay(
      enabled: watch != null && room.source.view.attachments != null,
      onDrop: (paths) => unawaited(_composer.currentState?.drop(paths)),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: dshSystemOverlay(theme.brightness),
        child: HiveBackdrop(
          child: RoomSideSheet(
            key: _side,
            keepOut: _dial,
            side: wide ? null : _about(room, model, now),
            child: Scaffold(
              backgroundColor: Colors.transparent,
              body: SafeArea(
                bottom: false,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: wide ? 16 : AppPage.sideFor(size.width)),
                  child: Column(
                    children: [
                      RoomHeader(
                        room: room,
                        dial: _dial,
                        to: _to,
                        onTo: _sayTo,
                        onMembers: () => unawaited(_members(model, room)),
                        onSide: wide ? null : () => _side.currentState?.open(),
                        onManage: wide ? () => unawaited(_members(model, room)) : null,
                      ),
                      Expanded(
                        child: !wide
                            ? talk
                            : Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                spacing: 20,
                                children: [
                                  Expanded(
                                    child: Align(
                                      alignment: Alignment.topCenter,
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(maxWidth: AppSpace.readingWidth + 40),
                                        child: talk,
                                      ),
                                    ),
                                  ),
                                  // The tasks beside the talk, all of them in view.
                                  SizedBox(
                                    width: 360,
                                    child: SingleChildScrollView(
                                      padding: const EdgeInsets.only(bottom: 16),
                                      child: RoomBoard(room: room, model: model, now: now, most: double.infinity),
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _about(HiveRoom room, HiveModel model, int now) => RoomSide(
    room: room,
    model: model,
    now: now,
    onEnter: (cell) {
      _side.currentState?.close();
      _enter(model, room, cell);
    },
    onSayTo: (seat) {
      _side.currentState?.close();
      _sayTo(seat);
    },
    onSeatRemoved: _left,
    onDeleted: () {
      _side.currentState?.close();
      if (mounted) unawaited(Navigator.of(context).maybePop());
    },
  );

  /// What else waits for the person: a choice about a task, and those whose Host does not say
  /// what they ask, which is answered in their own conversation.
  List<HiveItem> _waits(HiveRoom room, HiveModel model, ValueChanged<HiveCell> enter) => [
    for (final cell in model.heldUp(room))
      if (cell.asks.isEmpty) (id: 'held ${cell.id}', child: _HeldUp(cell, onTap: () => enter(cell))),
    if (room.question case final task? when room.source.watch != null)
      (id: 'question ${task.rev}', child: HiveQuestionCard(room: room, task: task, where: task.title)),
  ];
}

class _HeldUp extends StatelessWidget {
  const _HeldUp(this.cell, {required this.onTap});

  final HiveCell cell;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context);
    return HivePane(
      solid: true,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 16, 12),
        child: Row(
          spacing: 10,
          children: [
            HiveGlyph.of(cell, size: 18),
            Expanded(
              child: Text(
                l10n.roomHeldUp(cell.name),
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            Text(
              l10n.roomSee,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
