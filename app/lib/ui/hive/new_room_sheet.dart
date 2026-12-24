// 「拉一个群」: what should come of it, how they go about it, who joins (including multiple
// instances of the same backend, from any device), per-member config, and where.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart' show RoomMemberSpec;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_backend_state.dart' show agentNewChatCwdProvider;
import '../../state/hive_state.dart';
import '../../state/hosts_state.dart' show activeHostProvider;
import '../../state/settings_state.dart';
import '../chat/model_sheet.dart' show effortLabel;
import '../common/app_sheet.dart';
import '../common/expand_reveal.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import '../workspace/workspace_switcher.dart' show showWorkspaceSheet;
import '../workspace/workspaces_page.dart' show WorkspacesPage;
import 'hive_bits.dart';
import 'hive_how.dart';
import 'hive_member_config_sheet.dart';
import 'hive_mode_badge.dart';
import 'new_room_who.dart';

/// The room opened, once it is there; null when the person left it.
Future<String?> showNewRoomSheet(BuildContext context) =>
    showAppSheet<String>(context, isScrollControlled: true, builder: (_) => const _NewRoomSheet());

class _NewRoomSheet extends ConsumerStatefulWidget {
  const _NewRoomSheet();

  @override
  ConsumerState<_NewRoomSheet> createState() => _NewRoomSheetState();
}

class _NewRoomSheetState extends ConsumerState<_NewRoomSheet> {
  final _text = TextEditingController();
  int _nextId = 1;

  /// Draft members in the order they were added; null before the first user edit
  /// (defaults to up to 3 agents on the preferred device).
  List<RoomDraftMember>? _drafts;

  /// Draft member ids that start on the opening prompt at once.
  Set<int> _firstIds = const {};

  bool _each = false, _opening = false;

  String _modeOf(RoomDraftMember member) {
    if (member.mode case final chosen? when chosen.isNotEmpty) return chosen;
    final saved = member.device.defaultModes[member.agent.id];
    if (saved != null && saved.isNotEmpty) return saved;
    return hiveDefaultModeFor(member.agent.id);
  }

  String _displayName(List<RoomDraftMember> picked, RoomDraftMember member) {
    if (member.name case final custom? when custom.trim().isNotEmpty) return custom.trim();
    final base = hiveAgentName(member.agent.id, member.agent.label);
    final sameGroup = [
      for (final each in picked)
        if (_sameBackend(each, member)) each,
    ];
    if (sameGroup.length <= 1) return base;
    final ordinal = sameGroup.indexWhere((each) => each.id == member.id) + 1;
    return '$base #$ordinal';
  }

  String _configSummary(RoomDraftMember member) {
    if (member.session != null) return context.l10n.hiveUseCurrentDsh;
    final parts = <String>[
      if (member.name != null && member.name!.trim().isNotEmpty) hiveAgentName(member.agent.id, member.agent.label),
      if (member.model != null && member.model!.trim().isNotEmpty) hiveShortModelLabel(member.model),
      if (member.effort != null && member.effort!.trim().isNotEmpty) effortLabel(member.effort!),
      if (member.cwd != null && member.cwd!.trim().isNotEmpty) hiveFolderTail(member.cwd!),
    ];
    return parts.join(' · ');
  }

  bool _sameBackend(RoomDraftMember a, RoomDraftMember b) => a.device.host == b.device.host && a.agent.id == b.agent.id;

  List<RoomDraftMember> _materialize(List<RoomDraftMember> current) {
    if (_drafts != null) return List.of(current);
    final seeded = <RoomDraftMember>[];
    final remappedFirst = <int>{};
    for (final member in current) {
      final id = _nextId++;
      if (_firstIds.contains(member.id)) remappedFirst.add(id);
      seeded.add(member.copyWith(id: id));
    }
    _firstIds = remappedFirst;
    return seeded;
  }

  /// Where [member] is in [list], also right after everybody there got an id of their own.
  int _indexOf(List<RoomDraftMember> list, RoomDraftMember member) =>
      list.indexWhere((each) => each.id == member.id || (member.id < 0 && _sameBackend(each, member)));

  Future<void> _pickMode(List<RoomDraftMember> current, RoomDraftMember member) async {
    final chosen = await showHiveSeatModeSheet(
      context,
      agentId: member.agent.id,
      name: _displayName(current, member),
      currentMode: _modeOf(member),
    );
    if (chosen == null || !mounted) return;
    setState(() {
      final list = _materialize(current);
      final idx = _indexOf(list, member);
      if (idx >= 0) list[idx] = list[idx].copyWith(mode: chosen);
      _drafts = list;
    });
  }

  Future<void> _editMember(
    List<RoomDraftMember> current,
    List<HiveSource> devices,
    bool across,
    RoomDraftMember member,
  ) async {
    final result = await showDraftHiveMemberSheet(
      context,
      devices: devices,
      across: across,
      allowCurrentDsh:
          current.first.device.host == ref.read(activeHostProvider) &&
          !current.any((other) => other.id != member.id && other.session != null),
      initial: HiveMemberDraft(
        session: member.session,
        device: member.device,
        agentId: member.agent.id,
        agentLabel: hiveAgentName(member.agent.id, member.agent.label),
        name: member.name,
        model: member.model,
        effort: member.effort,
        cwd: member.cwd,
        mode: _modeOf(member),
      ),
      defaultCwd: ref.read(agentNewChatCwdProvider),
      canRemove: current.length > 1,
    );
    if (result == null || !mounted) return;
    setState(() {
      final updated = _materialize(current);
      final pos = _indexOf(updated, member);
      if (pos < 0) return;
      final targetId = updated[pos].id;
      switch (result) {
        case HiveDraftMemberSaved(:final draft):
          updated[pos] = updated[pos].copyWith(
            session: draft.session,
            clearSession: draft.session == null,
            name: draft.name,
            clearName: draft.name == null,
            model: draft.model,
            clearModel: draft.model == null,
            effort: draft.effort,
            clearEffort: draft.effort == null,
            cwd: draft.cwd,
            clearCwd: draft.cwd == null,
            mode: draft.mode,
          );
        case HiveDraftMemberRemoved():
          updated.removeAt(pos);
          _firstIds = {
            for (final id in _firstIds)
              if (id != targetId) id,
          };
      }
      _drafts = updated;
    });
  }

  Future<void> _addMemberViaSheet(List<RoomDraftMember> current, List<HiveSource> devices, bool across) async {
    if (current.length >= hiveMaxRoomSeats) return;
    final counts = <String, int>{};
    for (final member in current) {
      final key = '${member.device.view.id}/${member.agent.id}';
      counts[key] = (counts[key] ?? 0) + 1;
    }
    final result = await showDraftHiveMemberSheet(
      context,
      devices: devices,
      across: across,
      lockedDevice: !across && current.isNotEmpty ? current.first.device : null,
      defaultCwd: ref.read(agentNewChatCwdProvider),
      existingCounts: counts,
      allowCurrentDsh:
          (current.isEmpty || current.first.device.host == ref.read(activeHostProvider)) &&
          !current.any((member) => member.session != null),
    );
    if (result is! HiveDraftMemberSaved || !mounted) return;
    final draft = result.draft;
    final agent =
        draft.device.view.agents.where((a) => a.id == draft.agentId).firstOrNull ??
        (id: draft.agentId, label: draft.agentLabel);
    setState(() {
      final list = _materialize(current);
      if (!across) {
        list.removeWhere((each) => each.device.host != draft.device.host);
      }
      list.add(
        RoomDraftMember(
          id: _nextId++,
          device: draft.device,
          agent: agent,
          session: draft.session,
          name: draft.name,
          model: draft.model,
          effort: draft.effort,
          cwd: draft.cwd,
          mode: draft.mode,
        ),
      );
      _drafts = list;
    });
  }

  void _duplicateMember(List<RoomDraftMember> current, RoomDraftMember member) {
    if (current.length >= hiveMaxRoomSeats) return;
    Feel.tick();
    setState(() {
      final list = _materialize(current);
      list.add(
        RoomDraftMember(
          id: _nextId++,
          device: member.device,
          agent: member.agent,
          model: member.model,
          effort: member.effort,
          cwd: member.cwd,
          mode: member.mode,
        ),
      );
      _drafts = list;
    });
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  /// A bound conversation needs its own host even if the original first member was removed.
  Future<void> _start(List<RoomDraftMember> picked, List<RoomDraftMember> starters) async {
    if (_opening) return;
    Feel.press();
    setState(() => _opening = true);
    final navigator = Navigator.of(context), cwd = ref.read(agentNewChatCwdProvider);
    final home = picked.where((member) => member.session != null).firstOrNull?.device ?? picked.first.device;
    final active = ref.read(activeHostProvider);
    final hostId = home.direct ? home.view.id : home.watch!.view.id;
    final far = [for (final member in picked) member.device].where((device) => device != home && device.host == active);
    final starterIds = {for (final member in starters) member.id};
    String specOf(RoomDraftMember member) => (hostId.isEmpty ? member.device == home : member.device.view.id == hostId)
        ? member.agent.id
        : '${member.agent.id}@${member.device.view.id}';
    final memberSpecs = [
      for (final member in picked)
        RoomMemberSpec(
          agent: specOf(member),
          session: member.session,
          name: member.name,
          cwd: member.cwd,
          mode: member.session == null ? _modeOf(member) : null,
          model: member.model,
          effort: member.effort,
          first: !_each && starterIds.contains(member.id),
        ),
    ];
    String? room;
    await hiveTry(context, () async {
      room = await openHiveRoom(
        home,
        text: _text.text.trim(),
        members: memberSpecs,
        cwd: cwd,
        folders: {if (cwd != null && cwd.isNotEmpty && far.isNotEmpty) far.first.view.id: cwd},
        each: _each,
      );
    });
    if (!mounted) return;
    if (room == null) return setState(() => _opening = false);
    navigator.pop(room);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final devices = [
      for (final device in ref.watch(hiveSourcesProvider))
        if (device.watch != null && device.view.agents.isNotEmpty) device,
    ];
    final across = ref.watch(settingsProvider.select((settings) => settings.hiveAcross));
    final all = [
      for (final device in devices)
        for (final agent in device.view.agents) (device: device, agent: agent),
    ];
    bool samePick(RoomPick a, RoomPick b) => a.device.host == b.device.host && a.agent.id == b.agent.id;
    // Where most can join, unless the person says otherwise.
    final preferred = devices.isEmpty
        ? null
        : devices.reduce((a, b) => b.view.agents.length >= a.view.agents.length ? b : a);
    final rawPicked =
        _drafts ??
        [
          if (preferred != null)
            for (final (i, pick) in all.where((p) => p.device == preferred).take(3).indexed)
              RoomDraftMember(id: -(i + 1), device: pick.device, agent: pick.agent),
        ];
    final picked = <RoomDraftMember>[
      for (final member in rawPicked)
        if (all.where((each) => samePick(each, (device: member.device, agent: member.agent))).firstOrNull
            case final live?)
          member.copyWith(device: live.device, agent: live.agent),
    ];

    void add(RoomPick pick) => setState(() {
      final list = _materialize(picked);
      // Kept to one device, somebody from another starts it over there.
      if (!across) list.removeWhere((each) => each.device.host != pick.device.host);
      final here = {for (final each in list) each.id};
      _firstIds = _firstIds.intersection(here);
      if (list.length < hiveMaxRoomSeats) {
        list.add(RoomDraftMember(id: _nextId++, device: pick.device, agent: pick.agent));
      }
      _drafts = list;
    });
    void drop(RoomDraftMember member) => setState(() {
      final list = _materialize(picked), at = _indexOf(list, member);
      if (at >= 0) _firstIds = _firstIds.difference({list.removeAt(at).id});
      _drafts = list;
    });

    final cwd = ref.watch(agentNewChatCwdProvider),
        spread = {for (final member in picked) member.device.host}.length > 1;
    final head = theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant);
    final quiet = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    Widget part(String title, Widget child) => Padding(
      padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 20, SheetTitleBar.inset, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Text(title, style: head),
          child,
        ],
      ),
    );

    final chosen = [
      for (final member in picked)
        if (_firstIds.contains(member.id)) member,
    ];
    final starters = chosen.isEmpty ? picked.take(1).toList() : chosen;
    final first = picked.isEmpty ? '' : _displayName(picked, _each ? picked.first : starters.first);
    final along = starters
        .skip(1)
        .map((member) => _displayName(picked, member))
        .join(l10n.localeName.startsWith('zh') ? '、' : ', ');

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: 14 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetTitleBar(l10n.hiveNewRoom),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
                child: HivePane(
                  child: TextField(
                    controller: _text,
                    autofocus: true,
                    minLines: 3,
                    maxLines: 8,
                    onChanged: (_) => setState(() {}),
                    style: theme.textTheme.bodyLarge,
                    decoration: InputDecoration(
                      hintText: l10n.hiveNewRoomHint,
                      hintStyle: theme.textTheme.bodyLarge?.copyWith(color: dsh.textTertiary),
                      contentPadding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                ),
              ),
              part(
                l10n.hiveHow,
                Row(
                  spacing: 10,
                  children: [
                    for (final each in [false, true])
                      Expanded(
                        child: HiveHow(each: each, on: _each == each, onTap: () => setState(() => _each = each)),
                      ),
                  ],
                ),
              ),
              // Who could join, and who does: one list, set up where they stand.
              Padding(
                padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 20, SheetTitleBar.inset, 2),
                child: Text(l10n.hiveNewRoomWho, style: head),
              ),
              NewRoomWho(
                key: const ValueKey('new-room-who'),
                devices: devices,
                picked: picked,
                nameOf: (member) => _displayName(picked, member),
                aboutOf: _configSummary,
                modeOf: _modeOf,
                full: picked.length >= hiveMaxRoomSeats,
                onAdd: add,
                onDrop: drop,
                onMode: (member) => unawaited(_pickMode(picked, member)),
                onSetUp: (member) => unawaited(_editMember(picked, devices, across, member)),
                onAnother: (member) => _duplicateMember(picked, member),
              ),
              if (devices.isNotEmpty && picked.isNotEmpty)
                picked.length < hiveMaxRoomSeats
                    ? _More(
                        key: const ValueKey('new-room-add-member'),
                        label: l10n.roomAddMember,
                        onTap: () => unawaited(_addMemberViaSheet(picked, devices, across)),
                      )
                    : Padding(
                        padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 8, SheetTitleBar.inset, 0),
                        child: Text(
                          l10n.hiveRoomSeatLimitReached(hiveMaxRoomSeats),
                          key: const ValueKey('new-room-seat-limit'),
                          style: theme.textTheme.labelMedium?.copyWith(color: dsh.textTertiary),
                        ),
                      ),
              // Who starts on it, when there is somebody to leave out.
              ExpandReveal(
                open: !_each && picked.length > 1,
                child: part(
                  l10n.hiveNewRoomFirst,
                  Wrap(
                    key: const ValueKey('new-room-first'),
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final member in picked)
                        HiveKey(
                          label: _displayName(picked, member),
                          leading: Padding(
                            padding: const EdgeInsetsDirectional.only(start: 4),
                            child: HiveGlyph(member.agent.id, name: member.agent.label, size: 17),
                          ),
                          on: starters.any((each) => each.id == member.id),
                          height: 36,
                          onTap: () => setState(() {
                            final currentIds = {for (final each in starters) each.id};
                            final on = currentIds.contains(member.id);
                            // Somebody has to start.
                            if (on && currentIds.length == 1) return;
                            if (on) {
                              currentIds.remove(member.id);
                            } else {
                              currentIds.add(member.id);
                            }
                            _firstIds = currentIds;
                          }),
                        ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 18, SheetTitleBar.inset, 0),
                child: Row(
                  spacing: 12,
                  children: [
                    Text(l10n.hiveNewRoomWhere, style: head),
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: HiveKey(
                          label: cwd == null || cwd.isEmpty ? l10n.hiveNewRoomHome : hiveFolderTail(cwd),
                          leading: Padding(
                            padding: const EdgeInsetsDirectional.only(start: 4),
                            child: Icon(AppIcons.folder, size: 16, color: scheme.onSurfaceVariant),
                          ),
                          height: 36,
                          onTap: () => showWorkspaceSheet(
                            context,
                            onManage: () =>
                                Navigator.of(context)
                                    .push(MaterialPageRoute<void>(builder: (_) => const WorkspacesPage())),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              ExpandReveal(
                open: spread,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 6, SheetTitleBar.inset, 0),
                  child: Text(l10n.hiveNewRoomElsewhere, textAlign: TextAlign.end, style: quiet),
                ),
              ),
              const SizedBox(height: 22),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
                child: FilledButton(
                  onPressed: _text.text.trim().isEmpty || picked.isEmpty || _opening
                      ? null
                      : () => unawaited(_start(picked, starters)),
                  child: Text(l10n.hiveNewRoomStart),
                ),
              ),
              if (picked.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                  child: AnimatedSwitcher(
                    duration: AppMotion.of(context, AppMotion.quick),
                    child: Text(
                      _each
                          ? l10n.hiveNewRoomEach(first)
                          : along.isEmpty
                          ? l10n.hiveNewRoomSplit(first)
                          : l10n.hiveNewRoomSplitWith(first, along),
                      key: ValueKey((_each, first, along)),
                      textAlign: TextAlign.center,
                      style: quiet,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The last line of the list: one more, set up before it joins.
class _More extends StatelessWidget {
  const _More({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    return Semantics(
      button: true,
      child: InkWell(
        onTap: feelTap(onTap),
        child: SizedBox(
          height: 46,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
            child: Row(
              spacing: 13,
              children: [
                SizedBox(width: 24, child: Icon(AppIcons.add, size: 17, color: scheme.primary)),
                Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.primary)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
