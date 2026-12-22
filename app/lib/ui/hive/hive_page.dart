// The hive: every device and agent on one honeycomb, the last hour to play back, the
// rooms they work in, and what was last said. The map shows it happen, the cards say
// how far things are, the list is for reading.
//
// ```
//   ‹            蜂巢               ＋
//        2 台设备 · 5 个 Agent · 3 个在忙
//        ⬡⬡ ⬡───⬡⬡                      (hive_map.dart)
//   ▁▃▂▅▁▁▂▃▂▁▅▂▁▁▃▂▁  最近 1 小时       (hive_timeline.dart)
//   等你决定                              (hive_ask.dart, hive_question.dart)
//   正在进行                              (room_live.dart)
//   ╭ 登录重构     2/5 ╮ ╭ 发版检查 1/2 ╮ (hive_rooms.dart)
//   动态                                  (hive_news.dart)
// ```

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../../state/hosts_state.dart' show HostRef;
import '../common/expand_reveal.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_ask.dart';
import 'hive_bits.dart';
import 'hive_front.dart';
import 'hive_map.dart';
import 'hive_news.dart';
import 'hive_panel.dart';
import 'hive_question.dart';
import 'hive_rooms.dart';
import 'hive_timeline.dart';
import 'new_room_sheet.dart';
import 'room_live.dart';
import 'room_page.dart';

/// The present; a test sets it.
final hiveClockProvider = Provider<int Function()>(
  (ref) =>
      () => DateTime.now().millisecondsSinceEpoch,
);

class HivePage extends ConsumerStatefulWidget {
  const HivePage({super.key});

  static Route<void> route() => MaterialPageRoute<void>(builder: (_) => const HiveInFront(child: HivePage()));

  /// From here on the rooms, the map and what was said stand side by side.
  static const wideMin = 960.0;

  @override
  ConsumerState<HivePage> createState() => _HivePageState();
}

class _HivePageState extends ConsumerState<HivePage> {
  static const _span = 3600 * 1000;

  /// The moment shown while the past is played; null: now.
  int? _head;
  bool _held = false;
  Timer? _play;
  late final Timer _clock;
  String? _picked;
  HostRef? _device;

  final _map = GlobalKey();

  /// Where on the page the finger last was on the map: the panel grows from there.
  Offset? _from;

  /// How tall the panel is, and how much of the map's foot lies under it.
  double _tall = 0;
  double _cover = 0;

  int get _now => ref.read(hiveClockProvider)();

  @override
  void initState() {
    super.initState();
    // 「刚刚」 does not stay so.
    _clock = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_head == null) setState(() {});
    });
  }

  @override
  void dispose() {
    _play?.cancel();
    _clock.cancel();
    super.dispose();
  }

  void _seek(double part) {
    _held = true;
    final now = _now;
    setState(() => _head = part > 0.985 ? null : now - ((1 - part) * _span).round());
  }

  /// Let go: from there it plays on, a hundred times as fast, up to now.
  void _release() {
    _held = false;
    _play?.cancel();
    if (_head == null) return;
    const beat = Duration(milliseconds: 100);
    _play = Timer.periodic(beat, (timer) {
      if (_held) return;
      final next = _head! + beat.inMilliseconds * 100;
      if (next >= _now) timer.cancel();
      setState(() => _head = next >= _now ? null : next);
    });
  }

  void _live() {
    _play?.cancel();
    setState(() => _head = null);
  }

  void _open(String room) => unawaited(Navigator.of(context).push(RoomPage.route(room)));

  /// Into the conversation of the one that asks.
  void _enter(HiveAskView ask) {
    final model = ref.read(hiveProvider), cell = model.cells[ask.cell];
    if (cell != null) unawaited(openHiveSession(ref, Navigator.of(context), model, cell, from: context.l10n.hiveTitle));
  }

  Future<void> _newRoom() async {
    final room = await showNewRoomSheet(context);
    if (room != null && mounted) _open(room);
  }

  void _pick({String? cell, HostRef? device}) {
    // The cell in hand, tapped again: into its conversation.
    if (cell != null && cell == _picked) {
      final model = ref.read(hiveProvider), picked = model.cells[cell];
      if (picked != null &&
          !picked.isYou &&
          model.devices[picked.device].direct &&
          model.devices[picked.device].watch != null) {
        unawaited(openHiveSession(ref, Navigator.of(context), model, picked, from: context.l10n.hiveTitle));
        return;
      }
      // Nothing to enter (the person, a device out of reach): put down again.
      cell = null;
    }
    if (cell != null || device != null) {
      Feel.tick();
      _lookUp();
    }
    setState(() {
      _picked = cell;
      _device = device;
    });
  }

  /// Shown from the foot of the page: how much of the map lies under that.
  void _covered(double tall) {
    final box = _map.currentContext?.findRenderObject();
    var cover = 0.0;
    if (tall > 0 && box is RenderBox && box.attached) {
      final media = MediaQuery.of(context), scrolled = Scrollable.maybeOf(_map.currentContext!)?.position.pixels ?? 0;
      final foot = box.localToGlobal(Offset(0, box.size.height)).dy + max(0, scrolled);
      cover = (foot - (media.size.height - media.padding.bottom - 8 - tall)).clamp(0.0, box.size.height * 0.55);
    }
    if (mounted && ((cover - _cover).abs() > 1 || (tall - _tall).abs() > 1)) {
      setState(() {
        _cover = cover;
        _tall = tall;
      });
    }
  }

  /// The map comes back into view for the one in hand.
  void _lookUp() {
    final at = _map.currentContext == null ? null : Scrollable.maybeOf(_map.currentContext!)?.position;
    if (at == null || at.pixels < 1) return;
    final time = AppMotion.of(context, AppMotion.slow);
    time == Duration.zero ? at.jumpTo(0) : unawaited(at.animateTo(0, duration: time, curve: AppMotion.glide));
  }

  /// All that waits for the person, to be answered here.
  Widget _waiting(HiveModel live, {required bool shown, required EdgeInsets padding, int most = 2}) => HiveAsks(
    asks: shown ? hiveAsksOf(live) : const [],
    shown: most,
    padding: padding,
    onAnswer: (ask, {option, text}) => answerHiveAsk(live, ask, option: option, text: text),
    onAllowForRoom: (ask) => allowHiveAskForRoom(live, ask),
    onApproveAllOnce: (asks) => approveAllHiveAskViewsOnce(live, asks),
    onOpen: _enter,
    also: [
      if (shown)
        for (final room in live.rooms)
          if (room.question case final task? when room.source.watch != null)
            (
              id: '${room.id} ${task.rev}',
              child: HiveQuestionCard(room: room, task: task, where: room.view.title, onOpen: () => _open(room.id)),
            ),
    ],
  );

  /// The map, and its last hour right under it: dragging along that shows the map as it was.
  Widget _mapped(HiveModel live, HiveModel model, String? picked, int? device, {double? height, bool roomy = false}) {
    HiveMap map(double height) => HiveMap(
      key: _map,
      model: model,
      height: height,
      roomy: roomy,
      picked: picked,
      device: device,
      cover: _cover,
      onPick: (cell) => _pick(cell: cell),
      onPickDevice: (index) => _pick(device: device == index ? null : model.devices[index].host),
    );
    return Listener(
      onPointerDown: (event) => _from = event.position,
      child: Column(
        mainAxisSize: height == null ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (height != null)
            map(height)
          else
            Expanded(child: LayoutBuilder(builder: (context, box) => map(box.maxHeight))),
          if (live.events.isNotEmpty)
            Padding(
              padding: roomy ? const EdgeInsets.only(bottom: 18) : const EdgeInsets.symmetric(horizontal: 20),
              // After the hive itself has begun to open.
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: AppMotion.reduced(context) ? 1 : 0, end: 1),
                duration: AppMotion.of(context, const Duration(milliseconds: 620)),
                curve: const Interval(0.35, 1, curve: Curves.easeOut),
                builder: (context, here, child) => Opacity(opacity: here, child: child),
                child: HiveTimeline(
                  times: [for (final event in live.events) event.time],
                  now: _now,
                  head: _head,
                  span: _span,
                  onSeek: _seek,
                  onRelease: _release,
                  onLive: _live,
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _counts(BuildContext context, HiveModel model) => model.busy > 0
      ? context.l10n.hiveCounts(model.devices.length, model.agents, model.busy)
      : context.l10n.hiveCountsQuiet(model.devices.length, model.agents);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), now = _now, head = _head;
    final live = ref.watch(hiveProvider), model = head == null ? live : HiveModel.of(live.devices, until: head);
    final height = (MediaQuery.sizeOf(context).height * 0.38).clamp(270.0, 360.0);
    final news = hiveNews(model);
    final picked = model.cells.containsKey(_picked) ? _picked : null;
    final index = model.devices.indexWhere((source) => source.host == _device);
    final device = index < 0 ? null : index;
    if (device == null) _device = null;
    if (MediaQuery.sizeOf(context).width >= HivePage.wideMin) {
      return _wide(context, live, model, news, picked, device, now, head);
    }

    // Whoever is at work or held up, but for those whose question stands above already. Which
    // device is said where it is not all on one.
    final asked = head != null
        ? const <String>{}
        : {
            for (final ask in hiveAsksOf(live)) ask.cell,
            for (final room in live.rooms)
              if (room.source.watch != null) ?room.cells[room.question?.who],
          };
    final busy = [
      for (final cell in model.cells.values)
        if (!cell.isYou && (cell.busy || cell.waiting) && !asked.contains(cell.id)) cell,
    ]..sort((a, b) => (a.waiting ? 0 : 1) - (b.waiting ? 0 : 1));
    final apart = {for (final cell in busy) cell.device}.length > 1;
    final atWork = <HiveLiveOf>[
      for (final cell in busy) (cell: cell, task: cell.task, where: apart ? model.devices[cell.device].name : null),
    ];

    return Stack(
      children: [
        AppPage(
          title: l10n.hiveTitle,
          showLargeTitle: false,
          actions: [
            if (live.agents > 0)
              GlassIconButton(icon: AppIcons.add, tooltip: l10n.hiveNewRoom, onPressed: () => unawaited(_newRoom())),
          ],
          slivers: [
            SliverToBoxAdapter(
              child: AnimatedOpacity(
                // The map may need the room while one is in hand.
                opacity: picked == null && device == null ? 1 : 0,
                duration: AppMotion.of(context, AppMotion.quick),
                child: Text(
                  _counts(context, model),
                  textAlign: TextAlign.center,
                  style: AppType.tabular(
                    theme.textTheme.bodySmall!.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(child: _mapped(live, model, picked, device, height: height)),
            // What stands still until the person decides comes before everything else.
            SliverToBoxAdapter(
              child: _waiting(live, shown: head == null, padding: const EdgeInsets.fromLTRB(16, 18, 16, 0)),
            ),
            SliverToBoxAdapter(
              child: ExpandReveal(
                open: atWork.isNotEmpty,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Label(l10n.hiveNowTitle, atWork.length),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: HiveLive(
                        who: atWork,
                        now: now,
                        onOpen: (cell) => _pick(cell: cell.id),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (model.rooms.isNotEmpty) ...[
              SliverToBoxAdapter(child: _Label(l10n.desktopHiveRooms, model.rooms.length)),
              SliverToBoxAdapter(
                child: HiveRoomRow(model: model, now: now, onOpen: _open),
              ),
            ],
            if (news.isEmpty && model.rooms.isEmpty)
              SliverToBoxAdapter(
                child: HiveFirstRoom(
                  nobody: live.agents == 0,
                  onNew: live.agents == 0 ? null : () => unawaited(_newRoom()),
                ),
              )
            else if (news.isNotEmpty) ...[
              SliverToBoxAdapter(child: _Label(l10n.desktopHiveActivity)),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                sliver: HiveNewsList(
                  model: model,
                  events: news,
                  now: now,
                  onOpen: _open,
                  onPick: (cell) => _pick(cell: cell),
                ),
              ),
            ],
            // What is under the panel can still be brought out from under it.
            if (picked != null || device != null) SliverToBoxAdapter(child: SizedBox(height: max(0, _tall - 24))),
          ],
        ),
        _panel(model, picked, device, now),
      ],
    );
  }

  Widget _panel(HiveModel model, String? picked, int? device, int now) => HivePanel(
    model: model,
    cell: picked,
    device: device,
    now: now,
    onClose: _pick,
    onPick: (cell) => _pick(cell: cell),
    from: _from,
    onHeight: _covered,
  );

  /// A wide window: the rooms on the left, the map and the hour under it in the middle,
  /// what was said on the right, all at once.
  Widget _wide(
    BuildContext context,
    HiveModel live,
    HiveModel model,
    List<HiveEvent> news,
    String? picked,
    int? device,
    int now,
    int? head,
  ) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context);
    final width = MediaQuery.sizeOf(context).width;
    Widget label(String text, [int? count]) => SizedBox(
      height: 28,
      child: Row(
        spacing: 7,
        children: [
          Text(text, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
          if (count != null && count > 0)
            Text('$count', style: AppType.tabular(theme.textTheme.labelMedium!.copyWith(color: colors.textTertiary))),
        ],
      ),
    );
    final newRoom = live.agents == 0 ? null : HiveNewRoomRow(onTap: () => unawaited(_newRoom()));
    final rooms = ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        for (final room in model.rooms)
          Padding(
            key: ValueKey(room.id),
            padding: const EdgeInsets.only(bottom: 10),
            child: HiveRoomCard(room: room, model: model, now: now, onTap: () => _open(room.id)),
          ),
        if (model.rooms.isEmpty) HiveFirstRoom(nobody: live.agents == 0),
        ?newRoom,
      ],
    );
    return HiveBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        // Past this the three columns stop growing apart and stand together in the middle.
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1760),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 18, 28, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 28,
                children: [
                  SizedBox(
                    width: (width * 0.22).clamp(256.0, 340.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            l10n.hiveTitle,
                            style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        Text(
                          _counts(context, model),
                          style: AppType.tabular(
                            theme.textTheme.bodySmall!.copyWith(color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ),
                        const SizedBox(height: 22),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 360),
                          child: SingleChildScrollView(
                            child: _waiting(
                              live,
                              shown: head == null,
                              most: 1,
                              padding: const EdgeInsets.only(bottom: 18),
                            ),
                          ),
                        ),
                        // In line with what waits, over cards as those are.
                        Padding(
                          padding: const EdgeInsetsDirectional.only(start: 4),
                          child: label(l10n.desktopHiveRooms, model.rooms.length),
                        ),
                        const SizedBox(height: 8),
                        Expanded(child: rooms),
                      ],
                    ),
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) => MediaQuery(
                        // The panel over the map keeps to this column.
                        data: MediaQuery.of(context).copyWith(size: box.biggest),
                        child: Stack(
                          children: [
                            _mapped(live, model, picked, device, roomy: true),
                            _panel(model, picked, device, now),
                          ],
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: (width * 0.24).clamp(280.0, 400.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // On the rooms' line, under the page's title.
                        SizedBox(height: theme.textTheme.titleLarge!.fontSize! * 1.4 + 18 + 22),
                        label(l10n.desktopHiveActivity),
                        const SizedBox(height: 8),
                        Expanded(
                          child: CustomScrollView(
                            slivers: [
                              SliverPadding(
                                padding: const EdgeInsets.only(bottom: 16),
                                sliver: HiveNewsList(
                                  model: model,
                                  events: news,
                                  now: now,
                                  onOpen: _open,
                                  onPick: (cell) => _pick(cell: cell),
                                ),
                              ),
                            ],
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
    );
  }
}

/// A head line over a part of the page, and how many there are of what it heads.
class _Label extends StatelessWidget {
  const _Label(this.text, [this.count]);

  final String text;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
      child: Row(
        spacing: 7,
        children: [
          Text(text, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
          if (count case final count? when count > 0)
            Text(
              '$count',
              style: AppType.tabular(theme.textTheme.labelMedium!.copyWith(color: DshColors.of(context).textTertiary)),
            ),
        ],
      ),
    );
  }
}
