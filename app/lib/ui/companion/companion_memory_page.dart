// Both room modes edit the same phone-owned memory store. A dialog keeps its
// card/source revision; a stale save refreshes instead of overwriting a change.
import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../companion/companion_memory.dart';
import '../../companion/companion_memory_id.dart';
import '../../companion/companion_memory_worker.dart' show CompanionMemoryWork;
import '../../companion/companion_widget.dart';
import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/brief_notice.dart';
import '../common/fade_in.dart';
import '../common/pressable.dart';
import '../settings/settings_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/semantic_colors.dart';
import '../theme/shapes.dart';
import 'companion_empty.dart';
import 'companion_under_bar.dart';
import 'companion_water.dart' show CompanionSceneKind;

const _maxLength = 512;

class CompanionMemoryPage extends ConsumerStatefulWidget {
  const CompanionMemoryPage({super.key, required this.memory, this.characterId});

  final CompanionMemoryOwner memory;
  // A captured character, not a selector for all roles. Null means shared only.
  final String? characterId;

  @override
  ConsumerState<CompanionMemoryPage> createState() => _CompanionMemoryPageState();
}

class _CompanionMemoryPageState extends ConsumerState<CompanionMemoryPage> with WidgetsBindingObserver {
  bool _busy = false;

  /// 从通知看到的: only her notes from notifications, with where each came from.
  bool _fromNotices = false;

  /// Why she can't save new memories on her own right now; null while she can.
  String? _paused;

  /// While she can't, the probe runs again now and then: a key or model fixed
  /// elsewhere (settings, the host) has no signal here. It reads live state only.
  Timer? _recheck;
  bool _resumed = true;
  bool _tickerEnabled = true;
  bool _initializedReadiness = false;

  (CompanionMemoryStore, int, int, String?, bool)? _cardsCacheKey;
  bool _cachedHasNotices = false;
  List<MemoryRow> _cachedCards = const [];

  bool get _active => mounted && _resumed && _tickerEnabled;

  @override
  void initState() {
    super.initState();
    final phase = WidgetsBinding.instance.lifecycleState;
    _resumed = phase == null || phase == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    widget.memory.addListener(_changed);
    widget.memory.maintenanceWork.addListener(_checkAgain);
    unawaited(_clearWidget());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    if (!_initializedReadiness || _tickerEnabled != enabled) {
      _initializedReadiness = true;
      _tickerEnabled = enabled;
      _syncRecheck();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final next = state == AppLifecycleState.resumed;
    if (_resumed == next) return;
    _resumed = next;
    _syncRecheck();
  }

  void _syncRecheck() {
    if (!_active) {
      _recheck?.cancel();
      _recheck = null;
      return;
    }
    unawaited(_checkReadiness());
  }

  // A finished or stopped attempt may come from a route that changed meanwhile.
  void _checkAgain() {
    if (_active) unawaited(_checkReadiness());
  }

  Future<void> _checkReadiness() async {
    if (!_active) return;
    final readiness = await widget.memory.maintenanceReadiness();
    if (!mounted) return;
    final nextPaused = readiness.available ? null : readiness.reason;
    if (nextPaused != _paused) setState(() => _paused = nextPaused);
    if (_paused == null || !_active) {
      _recheck?.cancel();
      _recheck = null;
    } else {
      _recheck ??= Timer.periodic(const Duration(seconds: 3), (_) => _checkAgain());
    }
  }

  @override
  void didUpdateWidget(CompanionMemoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.memory, widget.memory)) {
      oldWidget.memory.removeListener(_changed);
      oldWidget.memory.maintenanceWork.removeListener(_checkAgain);
      widget.memory.addListener(_changed);
      widget.memory.maintenanceWork.addListener(_checkAgain);
      _cardsCacheKey = null;
      _syncRecheck();
    } else if (oldWidget.characterId != widget.characterId) {
      _cardsCacheKey = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.memory.removeListener(_changed);
    widget.memory.maintenanceWork.removeListener(_checkAgain);
    _recheck?.cancel();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _clearWidget() async {
    final done = await widget.memory.clearWidget(ref.read(companionWidgetProvider));
    if (!done && mounted) showBriefNotice(context, context.l10n.companionMemoryWidgetPending);
  }

  Future<void> _write(void Function(CompanionMemoryStore) change) async {
    if (!mounted || _busy) return;
    setState(() => _busy = true);
    try {
      change(widget.memory.store);
      widget.memory.changed();
      await _clearWidget();
    } on Object catch (error) {
      if (!mounted) return;
      final conflict = error is DshRemoteException && error.code.endsWith('conflict');
      showBriefNotice(
        context,
        conflict ? context.l10n.companionMemoryConflict : context.l10n.companionMemorySaveFailed,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _editor(String title, String initial, {required int maxLength}) async {
    var input = initial;
    String? tooLong;
    return showAppDialog<String>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, setDialog) => AlertDialog(
          title: Text(title),
          content: TextFormField(
            initialValue: input,
            onChanged: (value) {
              input = value;
              if (tooLong != null) setDialog(() => tooLong = null);
            },
            autofocus: true,
            minLines: 2,
            maxLines: 6,
            maxLength: maxLength,
            maxLengthEnforcement: MaxLengthEnforcement.none,
            decoration: InputDecoration(hintText: context.l10n.companionMemoryHint, errorText: tooLong),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: Text(dialog.l10n.commonCancel)),
            FilledButton(
              onPressed: () {
                if (input.runes.length > maxLength) {
                  setDialog(() => tooLong = dialog.l10n.engineFieldMaxCharacters(maxLength));
                } else if (input.trim().isNotEmpty) {
                  Navigator.pop(dialog, input);
                }
              },
              child: Text(dialog.l10n.companionMemorySave),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _edit([MemoryRow? row]) async {
    final memory = widget.memory;
    final initial = row?['text'] as String? ?? '';
    final text = await _editor(context.l10n.companionMemoryEdit, initial, maxLength: _maxLength);
    if (!mounted || !identical(memory, widget.memory) || text == null || text == initial) return;
    final changedValue = normalizeMemoryText(text) != normalizeMemoryText(initial);
    await _write(
      (store) => store.saveManual(
        CompanionMemory(
          id: row?['id'] as String? ?? companionMemoryId(),
          text: text,
          kind: row?['kind'] as String? ?? 'fact',
          keywords: (row?['keywords'] as List<String>?) ?? const [],
          pinned: row?['pinned'] == true,
          expiresAt: row?['expires_at_ms'] == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(row!['expires_at_ms']! as int, isUtc: true),
        ),
        expectedRowRev: row?['row_rev'] as int?,
        currentValueChange: changedValue,
        realityKnown: changedValue || row?['eligible'] == true,
      ),
    );
  }

  Future<void> _delete(MemoryRow row) async {
    final memory = widget.memory;
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(dialog.l10n.companionMemoryForgetTitle),
        content: Text(row['text']! as String),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(dialog.l10n.commonCancel)),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: DshColors.of(dialog).danger,
              foregroundColor: DshColors.of(dialog).onDanger,
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(dialog.l10n.companionMemoryForget),
          ),
        ],
      ),
    );
    if (!mounted || !identical(memory, widget.memory) || ok != true) return;
    Feel.thud();
    await _write((store) => store.deleteCard(id: row['id']! as String, expectedRowRev: row['row_rev']! as int));
  }

  Future<void> _clearNotices() async {
    final memory = widget.memory;
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(dialog.l10n.companionMemoryNoticesClearTitle),
        content: Text(dialog.l10n.companionMemoryNoticesClearBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(dialog.l10n.commonCancel)),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: DshColors.of(dialog).danger,
              foregroundColor: DshColors.of(dialog).onDanger,
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(dialog.l10n.companionMemoryNoticesClear),
          ),
        ],
      ),
    );
    if (!mounted || !identical(memory, widget.memory) || ok != true) return;
    Feel.thud();
    await _write((store) => store.clearNoticeMemories());
  }

  /// 微信 · 11月23日 14:05 for a note from a notification; null for any other card.
  String? _noticeSource(MemoryRow row) {
    if (row['source'] case {'kind': 'notice', 'app': final String app, 'observed_at_ms': final int at}) {
      final local = DateTime.fromMillisecondsSinceEpoch(at).toLocal();
      final material = MaterialLocalizations.of(context);
      final time = material.formatTimeOfDay(
        TimeOfDay.fromDateTime(local),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      );
      return '$app · ${material.formatShortMonthDay(local)} $time';
    }
    return null;
  }

  /// What kind of memory it is, where that says something.
  String? _kind(L10n l10n, MemoryRow row) => switch (row['layer']) {
    'diary' => '${l10n.companionMemoryDiary} · ${row['local_day']}',
    'impression' => l10n.companionMemoryImpression,
    _ when row['collection'] == 'person' => l10n.companionMemoryPerson,
    _ => null,
  };

  /// The day she last touched it.
  String _day(L10n l10n, MemoryRow row) {
    final at = DateTime.fromMillisecondsSinceEpoch(row['updated_at_ms']! as int), now = DateTime.now();
    if (DateUtils.isSameDay(at, now)) return l10n.stateDrawerToday;
    if (DateUtils.isSameDay(at, DateUtils.addDaysToDate(now, -1))) return l10n.commonYesterday;
    return MaterialLocalizations.of(context).formatShortMonthDay(at);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final store = widget.memory.store;
    final archive = store.archive;
    final cacheKey = (
      store,
      archive['memory_revision']! as int,
      archive['control_revision']! as int,
      widget.characterId,
      _fromNotices,
    );
    if (_cardsCacheKey != cacheKey) {
      final notices = store.noticeMemories();
      // The filter goes with the last note: clearing them returns to all of her memory.
      final fromNotices = _fromNotices && notices.isNotEmpty;
      _cachedHasNotices = notices.isNotEmpty;
      // What is pinned, then down the days: the thread they hang on is time.
      int pinned(MemoryRow row) => row['pinned'] == true ? 0 : 1;
      _cachedCards = [...fromNotices ? notices : store.memoryPageCards(characterId: widget.characterId)]
        ..sort(
          (a, b) => pinned(a) != pinned(b)
              ? pinned(a) - pinned(b)
              : (b['updated_at_ms']! as int).compareTo(a['updated_at_ms']! as int),
        );
      _cardsCacheKey = cacheKey;
    }
    final hasNotices = _cachedHasNotices;
    final fromNotices = _fromNotices && hasNotices;
    final cards = _cachedCards;
    final status = switch (_paused) {
      'phone_key_required' => l10n.companionMemoryPausedKey,
      'model_unconfigured' => l10n.companionMemoryPausedModel,
      'memory_tools_unavailable' || 'agent_unsupported' => l10n.companionMemoryPausedTools,
      final String reason when reason.startsWith('host/') => l10n.companionMemoryPausedHost,
      _ => null,
    };
    final Widget? banner = status != null
        ? SheetGroup(
            margin: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            children: [
              SettingsTile(icon: AppIcons.info, tinted: false, title: l10n.companionMemoryPaused, subtitle: status),
            ],
          )
        : const {
            CompanionMemoryWork.waiting,
            CompanionMemoryWork.configuration,
          }.contains(widget.memory.lastMaintenanceWork)
        ? Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
            child: Text(
              l10n.companionMemoryWaiting,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
            ),
          )
        : null;
    return AppPage(
      title: l10n.companionMemoryTitle,
      subtitle: Text(
        l10n.companionMemoryScope(l10n.commonThisPhone),
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
      ),
      actions: [
        IconButton(tooltip: l10n.companionMemoryAdd, icon: const Icon(AppIcons.add), onPressed: _busy ? null : _edit),
      ],
      slivers: [
        CompanionUnderBar(
          sliver: SliverMainAxisGroup(
            slivers: [
              if (banner != null) SliverToBoxAdapter(child: banner),
              if (hasNotices)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                    child: SegmentedPill<bool>(
                      key: const ValueKey('memory-filter'),
                      segments: [
                        PillSegment(false, l10n.companionMemoryAll),
                        PillSegment(true, l10n.companionMemoryFromNotices),
                      ],
                      selected: fromNotices,
                      onChanged: (value) => setState(() => _fromNotices = value),
                      expand: true,
                    ),
                  ),
                ),
              if (cards.isEmpty)
                SliverToBoxAdapter(
                  child: CompanionNothing(
                    key: const ValueKey('empty'),
                    scene: CompanionSceneKind.pearl,
                    title: l10n.companionMemoryEmpty,
                    message: l10n.companionMemoryEmptyHint,
                    onAction: _busy ? null : _edit,
                    actionLabel: l10n.companionMemoryAdd,
                  ),
                )
              else
                SliverPadding(
                  key: ValueKey('cards-$fromNotices'),
                  padding: const EdgeInsets.fromLTRB(20, 2, 8, 12),
                  sliver: SliverList.builder(
                    itemCount: cards.length,
                    itemBuilder: (context, index) {
                      final row = cards[index];
                      final source = _noticeSource(row);
                      final day = _day(l10n, row);
                      return FadeSlideIn(
                        index: index,
                        child: _Memory(
                          text: row['text']! as String,
                          // The day stands once, at the first of its memories.
                          about: [
                            ?source ?? _kind(l10n, row),
                            if (index == 0 || day != _day(l10n, cards[index - 1])) day,
                          ].join(' · '),
                          pinned: row['pinned'] == true,
                          first: index == 0,
                          last: index == cards.length - 1,
                          enabled: !_busy,
                          onEdit: source == null ? () => unawaited(_edit(row)) : null,
                          onForget: () => unawaited(_delete(row)),
                        ),
                      );
                    },
                  ),
                ),
              if (fromNotices)
                SliverToBoxAdapter(
                  child: SheetGroup(
                    margin: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                    children: [
                      SettingsTile(
                        icon: AppIcons.delete,
                        danger: true,
                        title: l10n.companionMemoryNoticesClear,
                        onTap: _busy ? null : () => unawaited(_clearNotices()),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One thing she remembers: a pearl on the thread they all hang on, full if it is to stay.
class _Memory extends StatelessWidget {
  const _Memory({
    required this.text,
    required this.about,
    required this.pinned,
    required this.first,
    required this.last,
    required this.enabled,
    required this.onEdit,
    required this.onForget,
  });

  final String text;
  final String about;
  final bool pinned;
  final bool first;
  final bool last;
  final bool enabled;

  /// Null for what came from a notification: it is kept as it was seen.
  final VoidCallback? onEdit;
  final VoidCallback onForget;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return CustomPaint(
      painter: _ThreadPainter(
        first: first,
        last: last,
        full: pinned,
        thread: colors.textTertiary.withValues(alpha: 0.26),
        pearl: theme.colorScheme.primary,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(width: 26),
          Expanded(
            child: Pressable(
              scale: 0.985,
              onTap: enabled ? onEdit : null,
              enabled: enabled && onEdit != null,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 9, 0, 13),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 2,
                  children: [
                    Text(text, style: theme.textTheme.bodyLarge?.copyWith(fontSize: 15.5, height: 1.5)),
                    if (about.isNotEmpty)
                      Text(about, style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
                  ],
                ),
              ),
            ),
          ),
          PopupMenuButton<String>(
            enabled: enabled,
            tooltip: l10n.companionMemoryActions,
            shape: const RoundedRectangleBorder(borderRadius: AppShape.radiusMd),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 132),
            icon: Icon(AppIcons.more, size: 18, color: colors.textTertiary),
            onSelected: (action) => action == 'edit' ? onEdit!() : onForget(),
            itemBuilder: (context) => [
              if (onEdit != null) PopupMenuItem(value: 'edit', child: Text(l10n.companionMemoryEdit)),
              PopupMenuItem(
                value: 'forget',
                child: Text(l10n.companionMemoryForget, style: TextStyle(color: colors.danger)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ThreadPainter extends CustomPainter {
  const _ThreadPainter({
    required this.first,
    required this.last,
    required this.full,
    required this.thread,
    required this.pearl,
  });

  final bool first;
  final bool last;
  final bool full;
  final Color thread;
  final Color pearl;

  @override
  void paint(Canvas canvas, Size size) {
    const at = Offset(5, 21), radius = 3.5, clear = radius + 5;
    final line = Paint()
      ..color = thread
      ..strokeWidth = 1;
    if (!first) canvas.drawLine(Offset(at.dx, 0), Offset(at.dx, at.dy - clear), line);
    if (!last) canvas.drawLine(Offset(at.dx, at.dy + clear), Offset(at.dx, size.height), line);
    canvas.drawCircle(
      at,
      radius,
      full
          ? (Paint()..color = pearl)
          : (Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.4
              ..color = pearl.withValues(alpha: 0.6)),
    );
  }

  @override
  bool shouldRepaint(_ThreadPainter old) =>
      old.first != first || old.last != last || old.full != full || old.thread != thread || old.pearl != pearl;
}
