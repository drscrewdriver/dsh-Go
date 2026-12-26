// The drawer's conversation list once it has loaded:
// DS Bot's row, 置顶, the folders (opening and closing in place), then the
// rest by day; or, under a status filter, just the matches. Loading, error
// and empty-host states stay with the drawer (sessions_drawer.dart).

import 'package:dsh_client/dsh_client.dart' show SessionSummary;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../feel/feel.dart';
import '../../../l10n/l10n.dart';
import '../../../state/drawer_view_state.dart';
import '../../../state/session_attention_state.dart';
import '../../../state/session_created_state.dart';
import '../../../state/sessions_state.dart';
import '../../../state/workspaces_state.dart';
import '../../common/empty_view.dart';
import '../../common/fluid_bits.dart';
import '../../plugins/native/native_drawer_seams.dart' show NativeSessionBadgeSlot;
import '../../theme/app_icons.dart';
import '../../theme/motion.dart';
import '../sessions_drawer.dart' show sessionTitle;
import 'drawer_actions.dart';
import 'folder_header.dart';
import 'session_tile.dart';

class DrawerConversationList extends ConsumerWidget {
  const DrawerConversationList({
    super.key,
    required this.onOpen,
    required this.onLongPress,
    this.onNewChat,
    this.leading,
    this.now,
    this.readOnly = false,
    this.allowReadOnlyLongPress = false,
    this.scopeOverride,
  });

  /// Opens a conversation (and closes the drawer).
  final ValueChanged<String> onOpen;

  /// Closes the drawer after choosing a folder for a new conversation.
  final VoidCallback? onNewChat;

  /// A conversation's actions.
  final void Function(SessionSummary session) onLongPress;

  /// Above everything when nothing is filtered or chosen (DS Bot's row).
  final Widget? leading;

  /// Clock override for the day groups (tests).
  final DateTime? now;
  final bool readOnly;

  /// A cached syncing shadow may open the row action sheet even though its
  /// presentation stays read-only (no selection, unread dots or live badges).
  final bool allowReadOnlyLongPress;
  final DrawerScope? scopeOverride;

  /// The list's padding: rows' edges on the drawer's 10 line.
  static const padding = EdgeInsets.fromLTRB(10, 4, 10, 16);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final blocks = watchDrawerBlocks(ref, now: now, scope: scopeOverride);
    if (blocks == null) return const SizedBox.shrink();
    final selecting = !readOnly && ref.watch(drawerSelectionProvider.select((s) => s != null));
    final filter = ref.watch(drawerFilterProvider);
    final workspaceId = ref.watch(selectedWorkspaceProvider)?.workspaceId ?? '';
    final current = ref.watch(currentSessionProvider);
    final versions = ref.watch(drawerReplyVersionsProvider);
    String rowId(String id) => versions?.drawerGroupId(id) ?? id;
    final currentGroup = current == null || readOnly ? null : rowId(current);
    final pending = ref.watch(pendingInteractionsProvider);
    final unread = ref.watch(unreadSessionIdsProvider);
    final sort = ref.watch(drawerViewProvider.select((v) => v.sort));
    if (!readOnly && sort == DrawerSort.created) {
      final ids = [
        for (final block in blocks)
          for (final s in block.items) s.sessionId,
      ];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) ref.read(sessionCreatedProvider.notifier).ensure(ids);
      });
    }
    final selectionNotifier = ref.read(drawerSelectionProvider.notifier);

    Widget tile(SessionSummary s, {bool inFolder = false, bool pinned = false}) {
      final id = s.sessionId;
      final title = sessionTitle(s);
      return Consumer(
        key: ValueKey('session-${rowId(id)}'),
        builder: (context, ref, _) => SessionTile(
          title: title,
          running: s.running,
          current: id == current || rowId(id) == currentGroup,
          pending: readOnly ? null : pending[id],
          unread: !readOnly && unread.contains(id),
          pinned: pinned,
          indent: inFolder ? SessionTile.folderIndent : 0,
          selecting: selecting,
          selected: ref.watch(drawerSelectionProvider.select((s) => s?.contains(id) ?? false)),
          badge: readOnly ? null : NativeSessionBadgeSlot(sessionId: id),
          onTap: selecting ? () => selectionNotifier.toggle(id) : () => onOpen(id),
          onLongPress: readOnly && !allowReadOnlyLongPress
              ? null
              : selecting
              ? () => selectionNotifier.toggle(id)
              : () => onLongPress(s),
        ),
      );
    }

    // Keep only builders for off-screen rows: preparing a title and a tile for
    // every conversation makes even a selection change scale with the history.
    final rows = <({Key key, WidgetBuilder builder})>[];
    void add(Key key, WidgetBuilder builder) => rows.add((key: key, builder: builder));
    void addSessions(List<SessionSummary> items) {
      for (final s in items) {
        add(ValueKey('session-${rowId(s.sessionId)}'), (_) => tile(s));
      }
    }

    final showLeading = leading != null && filter == DrawerFilter.all && !selecting;
    if (showLeading) {
      const key = ValueKey('leading');
      add(key, (_) => KeyedSubtree(key: key, child: leading!));
    }
    var foldersLabelled = false;
    for (final block in blocks) {
      switch (block) {
        case FilteredBlock(filter: final matching, :final items) when items.isEmpty:
          const key = ValueKey('filter-empty');
          add(key, (_) => _FilterEmpty(matching, key: key));
        case FilteredBlock(:final items):
          addSessions(items);
        case PinnedBlock(:final items):
          const key = ValueKey('pinned-label');
          add(key, (_) => DrawerEyebrow(l10n.commonPin, key: key));
          addSessions(items);
        case FolderBlock(:final folder, :final items, :final pinnedIds):
          if (!foldersLabelled) {
            foldersLabelled = true;
            const key = ValueKey('folders-label');
            add(key, (_) => DrawerEyebrow(l10n.shellFolders, key: key));
          }
          final headerKey = ValueKey('folder-${folder.id}');
          add(
            headerKey,
            (_) => DrawerFolderHeader(
              key: headerKey,
              folder: folder,
              count: items.length,
              onTap: () {
                Feel.tick();
                ref.read(drawerViewProvider.notifier).toggleCollapsed(folder.id);
              },
              onLongPress: () {
                if (readOnly) return;
                Feel.unlessFelt(() => folderActionsFlow(context, ref, folder, onNewChat: onNewChat), Haptic.press);
              },
            ),
          );
          final bodyKey = ValueKey('folder-body-${folder.id}');
          add(
            bodyKey,
            (_) => DrawerFolderBody(
              key: bodyKey,
              open: !folder.collapsed,
              childrenBuilder: () => [
                for (final s in items) tile(s, inFolder: true, pinned: pinnedIds.contains(s.sessionId)),
              ],
            ),
          );
        case DayBlock(:final day, :final items):
          final key = ValueKey('day-${day.name}');
          add(key, (_) => DrawerEyebrow(sessionDayLabels[day]!, key: key));
          addSessions(items);
      }
    }
    // Preserve keyed row/folder state when pinning, sorting or hiding the
    // leading row changes indices. A new filter still starts at the top.
    final indices = {for (var i = 0; i < rows.length; i++) rows[i].key: i};
    return FluidFadeIn(
      key: ValueKey('$filter|$workspaceId|$sort|$readOnly'),
      child: _ProgressiveDrawerRows(
        rows: rows,
        indices: indices,
        padding: padding,
        resetKey: '$workspaceId|${filter.name}|$sort|$readOnly',
      ),
    );
  }
}

/// Rows that fit the first phone screen; the drawer renders only this page
/// until a scroll reaches its end, then appends the next page.
int firstScreenDrawerRows(double viewportHeight) => ((viewportHeight - 180) / 56).ceil().clamp(12, 24);

int nextDrawerVisibleRows(int visible, int total, int page) =>
    visible >= total ? total : (visible + page).clamp(0, total);

class _ProgressiveDrawerRows extends StatefulWidget {
  const _ProgressiveDrawerRows({
    required this.rows,
    required this.indices,
    required this.padding,
    required this.resetKey,
  });

  final List<({Key key, WidgetBuilder builder})> rows;
  final Map<Key, int> indices;
  final EdgeInsets padding;
  final Object resetKey;

  @override
  State<_ProgressiveDrawerRows> createState() => _ProgressiveDrawerRowsState();
}

class _ProgressiveDrawerRowsState extends State<_ProgressiveDrawerRows> {
  final _controller = ScrollController();
  Object? _generation;
  int _visible = 0;
  int _page = 8;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_loadMoreAtEnd);
  }

  @override
  void didUpdateWidget(covariant _ProgressiveDrawerRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetKey != widget.resetKey) {
      _generation = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_controller.hasClients) _controller.jumpTo(0);
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _loadMoreAtEnd() {
    if (!_controller.hasClients) return;
    final position = _controller.position;
    if (position.pixels < position.maxScrollExtent - 200) return;
    final total = widget.rows.length;
    if (_visible >= total) return;
    final next = nextDrawerVisibleRows(_visible, total, _page);
    if (next != _visible) setState(() => _visible = next);
  }

  @override
  Widget build(BuildContext context) {
    final page = firstScreenDrawerRows(MediaQuery.sizeOf(context).height);
    if (_generation != widget.resetKey) {
      _generation = widget.resetKey;
      _visible = page;
    }
    _page = page;
    final total = widget.rows.length;
    if (_visible < page) _visible = page;
    final visible = _visible > total ? total : _visible;
    return ListView.builder(
      controller: _controller,
      physics: AppMotion.scrollPhysics(context),
      padding: widget.padding,
      itemCount: visible,
      itemBuilder: (context, index) => widget.rows[index].builder(context),
      findChildIndexCallback: (key) => widget.indices[key],
    );
  }
}

/// A status filter with no matches.
class _FilterEmpty extends StatelessWidget {
  const _FilterEmpty(this.filter, {super.key});

  final DrawerFilter filter;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (icon, title) = switch (filter) {
      DrawerFilter.running => (AppIcons.running, l10n.shellNoRunningChats),
      DrawerFilter.pending => (AppIcons.toConfirm, l10n.shellNoPendingChats),
      DrawerFilter.unread => (AppIcons.allRead, l10n.shellNoUnreadChats),
      DrawerFilter.all => (AppIcons.chat, l10n.shellNoChatsYet),
    };
    return Padding(
      padding: const EdgeInsets.only(top: 56),
      child: EmptyView(compact: true, icon: icon, title: title),
    );
  }
}
