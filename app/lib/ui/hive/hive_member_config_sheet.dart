// Reusable configuration sheet for Hive room members:
// - Add a new member to an existing room (explicitly allowing additional instances of
//   a backend already in the room)
// - Configure an existing room seat (name, model, reasoning effort, workspace, mode,
//   reset session, or kick)
// - Add or edit a draft member inside [NewRoomSheet]

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_backend_state.dart' show activeAgentBackendProvider, agentChatProvider;
import '../../state/agent_settings_state.dart';
import '../../state/hive_state.dart';
import '../../state/hosts_state.dart' show activeHostProvider;
import '../../state/models_state.dart';
import '../../state/sessions_state.dart' show currentSessionProvider;
import '../../state/workspaces_state.dart';
import '../chat/agent/agent_mode_sheet.dart' show agentModeSubtitle;
import '../chat/agent/agent_model_sheet.dart' show agentShortModel;
import '../chat/model_sheet.dart' show ModelCardEntry, ModelCardGrid, effortLabel, shortModelName;
import '../common/app_sheet.dart';
import '../common/expand_reveal.dart';
import '../common/fluid_bits.dart';
import '../common/list_page_row.dart';
import '../common/risk_notice.dart';
import '../common/segmented_pill.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import '../workspace/directory_picker.dart';
import 'hive_bits.dart';
import 'hive_mode_badge.dart';
import 'room_actions.dart' show confirmRemoveHiveSeat;

/// Snapshot of a member's per-seat settings used in [NewRoomSheet] drafts and
/// [showDraftHiveMemberSheet].
@immutable
class HiveMemberDraft {
  const HiveMemberDraft({
    required this.device,
    required this.agentId,
    required this.agentLabel,
    this.name,
    this.model,
    this.effort,
    this.cwd,
    this.mode,
    this.session,
  });

  final HiveSource device;
  final String agentId;
  final String agentLabel;
  final String? name;
  final String? model;
  final String? effort;
  final String? cwd;
  final String? mode;
  final String? session;
}

/// Outcome returned by [showConfigureHiveMemberSheet] when a live room seat is edited.
enum HiveMemberEditOutcome { updated, reset, removed }

/// Result returned by [showDraftHiveMemberSheet] for [NewRoomSheet].
sealed class HiveDraftMemberResult {
  const HiveDraftMemberResult();
}

final class HiveDraftMemberSaved extends HiveDraftMemberResult {
  const HiveDraftMemberSaved(this.draft);
  final HiveMemberDraft draft;
}

final class HiveDraftMemberRemoved extends HiveDraftMemberResult {
  const HiveDraftMemberRemoved();
}

/// Short human-readable label for a configured or live seat model id.
String hiveShortModelLabel(String? model) {
  if (model == null || model.trim().isEmpty) return '';
  final trimmed = model.trim();
  if (trimmed.contains('/')) return shortModelName(trimmed);
  return agentShortModel(trimmed) ?? trimmed;
}

/// Last path segment of [path], accepting both POSIX and Windows separators.
String hiveFolderTail(String path) => path.split(RegExp(r'[/\\]')).where((part) => part.isNotEmpty).lastOrNull ?? path;

/// Devices in [model] whose agents can be added into [room].
List<HiveSource> hiveAddableDevices(HiveModel model, HiveRoom room) {
  final hostId = room.source.view.id;
  return [
    for (final device in model.devices)
      if (device.watch != null &&
          device.view.agents.isNotEmpty &&
          ((hostId.isEmpty ? device.host == room.source.host : device.view.id == hostId) || device.view.id.isNotEmpty))
        device,
  ];
}

/// Opens the member sheet to add a new member (including another instance of a backend
/// already in [room]) to an existing room. Returns the added seats or null when dismissed.
Future<List<RoomSeat>?> showAddHiveMemberSheet(
  BuildContext context, {
  required HiveRoom room,
  required HiveModel model,
}) {
  final devices = hiveAddableDevices(model, room);
  if (devices.isEmpty) return Future.value(null);
  final counts = <String, int>{};
  for (final seat in room.view.seats.values) {
    final key = '${seat.node}/${seat.agent}';
    counts[key] = (counts[key] ?? 0) + 1;
  }
  return showAppSheet<List<RoomSeat>>(
    context,
    isScrollControlled: true,
    builder: (_) => _HiveMemberConfigSheet(
      mode: _SheetMode.liveAdd,
      room: room,
      model: model,
      devices: devices,
      defaultCwd: room.view.cwd,
      existingCounts: counts,
    ),
  );
}

/// Opens the member sheet to configure an existing [seat] in [room] (name, model,
/// reasoning effort, workspace, permission mode, reset session, or remove seat).
Future<HiveMemberEditOutcome?> showConfigureHiveMemberSheet(
  BuildContext context, {
  required HiveRoom room,
  required HiveModel model,
  required RoomSeat seat,
  required HiveCell cell,
}) {
  final device =
      (cell.device >= 0 && cell.device < model.devices.length ? model.devices[cell.device] : null) ?? room.source;
  return showAppSheet<HiveMemberEditOutcome>(
    context,
    isScrollControlled: true,
    builder: (_) => _HiveMemberConfigSheet(
      mode: _SheetMode.liveEdit,
      room: room,
      model: model,
      seat: seat,
      cell: cell,
      devices: [device],
      defaultCwd: room.view.cwd,
    ),
  );
}

/// Opens the member sheet in draft mode for [NewRoomSheet] (either adding another
/// instance or configuring an existing draft row).
Future<HiveDraftMemberResult?> showDraftHiveMemberSheet(
  BuildContext context, {
  required List<HiveSource> devices,
  required bool across,
  HiveSource? lockedDevice,
  HiveMemberDraft? initial,
  String? defaultCwd,
  Map<String, int> existingCounts = const {},
  bool canRemove = false,
  bool allowCurrentDsh = false,
}) {
  final available = !across && lockedDevice != null
      ? [
          for (final device in devices)
            if (device.host == lockedDevice.host) device,
        ]
      : devices;
  if (initial == null && available.isEmpty) return Future.value(null);
  return showAppSheet<HiveDraftMemberResult>(
    context,
    isScrollControlled: true,
    builder: (_) => _HiveMemberConfigSheet(
      mode: initial == null ? _SheetMode.draftAdd : _SheetMode.draftEdit,
      devices: initial == null ? available : [initial.device],
      initialDraft: initial,
      defaultCwd: defaultCwd,
      existingCounts: existingCounts,
      canRemoveDraft: canRemove,
      allowCurrentDsh: allowCurrentDsh,
    ),
  );
}

enum _SheetMode { liveAdd, liveEdit, draftAdd, draftEdit }

typedef _KnownModel = ({String id, String label, String? description, List<AgentOption> efforts});

class _HiveMemberConfigSheet extends ConsumerStatefulWidget {
  const _HiveMemberConfigSheet({
    required this.mode,
    required this.devices,
    this.room,
    this.model,
    this.seat,
    this.cell,
    this.initialDraft,
    this.defaultCwd,
    this.existingCounts = const {},
    this.canRemoveDraft = false,
    this.allowCurrentDsh = false,
  });

  final _SheetMode mode;
  final List<HiveSource> devices;
  final HiveRoom? room;
  final HiveModel? model;
  final RoomSeat? seat;
  final HiveCell? cell;
  final HiveMemberDraft? initialDraft;
  final String? defaultCwd;
  final Map<String, int> existingCounts;
  final bool canRemoveDraft;
  final bool allowCurrentDsh;

  @override
  ConsumerState<_HiveMemberConfigSheet> createState() => _HiveMemberConfigSheetState();
}

class _HiveMemberConfigSheetState extends ConsumerState<_HiveMemberConfigSheet> {
  late HiveSource _device;
  late String _agentId;
  late String _agentLabel;
  late final TextEditingController _nameController;
  late final TextEditingController _modelController;
  late final TextEditingController _cwdController;

  String? _model;
  String? _effort;
  String? _mode;
  String? _session;
  bool _modeTouched = false;
  bool _customModelOpen = false;
  String? _busy;
  String? _error;

  late final String _initialName;
  late final String? _initialModel;
  late final String? _initialEffort;
  late final String? _initialCwd;
  late final String? _initialMode;

  bool get _isAdd => widget.mode == _SheetMode.liveAdd || widget.mode == _SheetMode.draftAdd;
  bool get _isLiveEdit => widget.mode == _SheetMode.liveEdit;
  bool get _isDraft => widget.mode == _SheetMode.draftAdd || widget.mode == _SheetMode.draftEdit;
  bool get _seatOnline =>
      !_isLiveEdit || ((widget.cell?.device ?? -1) >= 0 && (widget.cell!.device < (widget.model?.devices.length ?? 0)));

  @override
  void initState() {
    super.initState();
    switch (widget.mode) {
      case _SheetMode.liveEdit:
        final seat = widget.seat!, room = widget.room!, cell = widget.cell;
        _device = widget.devices.first;
        _agentId = seat.agent;
        _agentLabel = hiveAgentName(seat.agent, seat.label);
        _initialName = seat.name;
        _initialModel = seat.model;
        _initialEffort = seat.effort;
        _initialCwd = seat.cwd;
        _initialMode = hiveSeatEffectiveMode(room, seat, cell);
        _model = _initialModel;
        _effort = _initialEffort;
        _mode = _initialMode;
      case _SheetMode.draftEdit:
        final draft = widget.initialDraft!;
        _session = draft.session;
        _device = draft.device;
        _agentId = draft.agentId;
        _agentLabel = draft.agentLabel;
        _initialName = draft.name ?? '';
        _initialModel = draft.model;
        _initialEffort = draft.effort;
        _initialCwd = draft.cwd;
        _initialMode = draft.mode ?? _defaultModeFor(_device, _agentId);
        _model = _initialModel;
        _effort = _initialEffort;
        _mode = _initialMode;
      case _SheetMode.liveAdd || _SheetMode.draftAdd:
        _device = widget.devices.first;
        final firstAgent = _device.view.agents.first;
        _agentId = firstAgent.id;
        _agentLabel = hiveAgentName(firstAgent.id, firstAgent.label);
        _initialName = '';
        _initialModel = null;
        _initialEffort = null;
        _initialCwd = null;
        _initialMode = _defaultModeFor(_device, _agentId);
        _mode = _initialMode;
    }
    _nameController = TextEditingController(text: _initialName);
    _modelController = TextEditingController(text: _model ?? '');
    _cwdController = TextEditingController(text: _initialCwd ?? '');
  }

  @override
  void dispose() {
    _nameController.dispose();
    _modelController.dispose();
    _cwdController.dispose();
    super.dispose();
  }

  String _defaultModeFor(HiveSource device, String agentId) {
    final saved = device.defaultModes[agentId];
    if (saved != null && saved.isNotEmpty) return saved;
    return hiveDefaultModeFor(agentId);
  }

  String _agentSpec(HiveSource device, String agentId) {
    final room = widget.room;
    if (room == null) return agentId;
    final hostId = room.source.direct ? room.source.view.id : (room.source.watch?.view.id ?? room.source.view.id);
    final sameHost = hostId.isEmpty ? device.host == room.source.host : device.view.id == hostId;
    return sameHost ? agentId : '$agentId@${device.view.id}';
  }

  void _selectBackend(HiveSource device, ({String id, String label}) agent) {
    if (_busy != null) return;
    final changed = device.host != _device.host || agent.id != _agentId;
    setState(() {
      _device = device;
      _agentId = agent.id;
      _agentLabel = hiveAgentName(agent.id, agent.label);
      if (changed) {
        _session = null;
        _model = null;
        _effort = null;
        _customModelOpen = false;
        _modelController.clear();
        if (!_modeTouched) _mode = _defaultModeFor(device, agent.id);
      }
      _error = null;
    });
  }

  Future<void> _selectMode(String nextMode) async {
    if (_busy != null || nextMode == _mode) return;
    if (agentModeIsBypass(nextMode) && !await confirmRisk(context, RiskNotices.fullAccess)) return;
    if (!mounted) return;
    Feel.tick();
    setState(() {
      _mode = nextMode;
      _modeTouched = true;
      _error = null;
    });
  }

  Future<void> _browseDirectory() async {
    if (_busy != null) return;
    final picked = await showDirectoryPicker(
      context,
      title: context.l10n.roomSideFolder,
      confirmLabel: context.l10n.remoteDirectoryChoose,
    );
    if (picked == null || !mounted) return;
    Feel.tick();
    setState(() {
      _cwdController.text = picked;
      _error = null;
    });
  }

  List<_KnownModel> _knownModels(WidgetRef ref) {
    if (!_seatOnline) return const [];
    final activeHost = ref.watch(activeHostProvider);
    final isDsh = _agentId == 'dsh' || _agentId == 'acp:dsh';
    if (isDsh && _device.host == activeHost) {
      final catalog = ref.watch(modelListViewProvider).value ?? ref.watch(modelCatalogProvider).value;
      if (catalog != null && catalog.models.isNotEmpty) {
        final multiProvider = catalog.groups.where((g) => g.models.isNotEmpty).length > 1;
        return [
          for (final group in catalog.groups)
            for (final m in group.models)
              (
                id: '${m.provider}/${m.id}',
                label: shortModelName(m.name),
                description: multiProvider
                    ? group.name
                    : switch (m.description?.trim()) {
                        final text? when text.isNotEmpty => text,
                        _ => null,
                      },
                efforts: [for (final e in m.efforts) AgentOption(id: e.id, label: effortLabel(e.id, e.name))],
              ),
        ];
      }
    }

    if (_device.host == activeHost) {
      final chat = ref.watch(agentChatProvider);
      if (chat.started && chat.backendId == _agentId && chat.capabilities.models.isNotEmpty) {
        return [
          for (final o in chat.capabilities.models)
            (
              id: o.id,
              label: o.label,
              description: switch (o.description?.trim()) {
                final text? when text.isNotEmpty => text,
                _ => null,
              },
              efforts: chat.capabilities.efforts,
            ),
        ];
      }
    }

    final defaults = ref.watch(agentHostDefaultsProvider((host: _device.host, backend: _agentId)));
    return [
      for (final o in defaults.models)
        (
          id: o.id,
          label: o.label,
          description: switch (o.description?.trim()) {
            final text? when text.isNotEmpty => text,
            _ => null,
          },
          efforts: defaults.efforts,
        ),
    ];
  }

  List<AgentOption> _effortOptions(WidgetRef ref, List<_KnownModel> knownModels) {
    final activeHost = ref.watch(activeHostProvider);
    if (_model case final selected?) {
      final matched = knownModels.where((m) => m.id == selected).firstOrNull;
      if (matched != null && matched.efforts.isNotEmpty) return matched.efforts;
    }
    if (_seatOnline) {
      if (_device.host == activeHost) {
        final chat = ref.watch(agentChatProvider);
        if (chat.started && chat.backendId == _agentId && chat.capabilities.efforts.isNotEmpty) {
          return chat.capabilities.efforts;
        }
      }
      final defaults = ref.watch(agentHostDefaultsProvider((host: _device.host, backend: _agentId)));
      if (defaults.efforts.isNotEmpty) return defaults.efforts;
    }
    return [
      AgentOption(id: 'low', label: effortLabel('low')),
      AgentOption(id: 'medium', label: effortLabel('medium')),
      AgentOption(id: 'high', label: effortLabel('high')),
      AgentOption(id: 'max', label: effortLabel('max')),
    ];
  }

  String? _validateName(L10n l10n, String trimmed) {
    if (trimmed.contains('@')) return l10n.roomMemberNameInvalidAt;
    return null;
  }

  String? _trimmedOrNull(String raw) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  bool get _cwdChanged => _trimmedOrNull(_cwdController.text) != _trimmedOrNull(_initialCwd ?? '');

  Future<void> _submit() async {
    if (_busy != null) return;
    final l10n = context.l10n;
    final name = _nameController.text.trim();
    if (_validateName(l10n, name) case final problem?) {
      setState(() => _error = problem);
      return;
    }
    final modelValue = _session == null ? _trimmedOrNull(_modelController.text) ?? _model : null;
    final cwdValue = _session == null ? _trimmedOrNull(_cwdController.text) : null;
    final effortValue = _session == null ? _effort : null;
    final modeValue = _session == null ? _mode : null;

    if (_isDraft) {
      Feel.tick();
      Navigator.of(context).pop(
        HiveDraftMemberSaved(
          HiveMemberDraft(
            device: _device,
            agentId: _agentId,
            session: _session,
            agentLabel: _agentLabel,
            name: name.isEmpty ? null : name,
            model: modelValue,
            effort: effortValue,
            cwd: cwdValue,
            mode: modeValue,
          ),
        ),
      );
      return;
    }

    final room = widget.room!;
    if (widget.mode == _SheetMode.liveAdd) {
      await _run('add', () async {
        final spec = RoomMemberSpec(
          agent: _agentSpec(_device, _agentId),
          session: _session,
          name: name.isEmpty ? null : name,
          cwd: cwdValue,
          mode: modeValue,
          model: modelValue,
          effort: effortValue,
        );
        final added = await addHiveSeat(room, [spec]);
        if (!mounted) return;
        Navigator.of(context).pop(added);
      });
      return;
    }

    // Live edit: compute minimal diff so omitted fields stay untouched and cleared overrides pass clear* flags.
    final seat = widget.seat!;
    final nameChanged = name != _initialName;
    final clearName = nameChanged && name.isEmpty;
    final modelChanged = modelValue != _initialModel;
    final clearModel = modelChanged && modelValue == null;
    final effortChanged = effortValue != _initialEffort;
    final clearEffort = effortChanged && effortValue == null;
    final cwdChanged = cwdValue != _initialCwd;
    final clearCwd = cwdChanged && cwdValue == null;
    final modeChanged = _modeTouched && modeValue != _initialMode;

    if (!nameChanged && !modelChanged && !effortChanged && !cwdChanged && !modeChanged) {
      Navigator.of(context).pop();
      return;
    }

    await _run('save', () async {
      final result = await configureHiveSeat(
        room,
        seat.id,
        name: nameChanged && !clearName ? name : null,
        clearName: clearName,
        model: modelChanged && !clearModel ? modelValue : null,
        clearModel: clearModel,
        effort: effortChanged && !clearEffort ? effortValue : null,
        clearEffort: clearEffort,
        cwd: cwdChanged && !clearCwd ? cwdValue : null,
        clearCwd: clearCwd,
        mode: modeChanged ? modeValue : null,
      );
      if (!mounted) return;
      Navigator.of(context).pop(result.reset ? HiveMemberEditOutcome.reset : HiveMemberEditOutcome.updated);
    });
  }

  Future<void> _resetSession() async {
    if (_busy != null || !_isLiveEdit) return;
    await _run('reset', () async {
      await configureHiveSeat(widget.room!, widget.seat!.id, reset: true);
      if (!mounted) return;
      Navigator.of(context).pop(HiveMemberEditOutcome.reset);
    });
  }

  Future<void> _removeSeat() async {
    if (_busy != null || !_isLiveEdit) return;
    final confirmed = await confirmRemoveHiveSeat(context, widget.seat!);
    if (!confirmed || !mounted) return;
    await _run('remove', () async {
      await removeHiveSeat(widget.room!, widget.seat!.id);
      if (!mounted) return;
      Navigator.of(context).pop(HiveMemberEditOutcome.removed);
    });
  }

  Future<void> _run(String key, Future<void> Function() action) async {
    Feel.tick();
    setState(() {
      _busy = key;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      final message = error is DshException ? error.message : '$error';
      setState(() {
        _busy = null;
        _error = message.trim().isEmpty ? context.l10n.hiveAskFailed : message.trim();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final activeHost = ref.watch(activeHostProvider);
    final canBind =
        (widget.allowCurrentDsh || widget.mode == _SheetMode.liveAdd) &&
        _device.direct &&
        _device.host == activeHost &&
        _agentSpec(_device, _agentId) == 'dsh' &&
        ref.watch(activeAgentBackendProvider) == null;
    final current = canBind ? ref.watch(currentSessionProvider) : null;
    final available = current == null ? null : 'dsh/$current';
    final knownModels = _knownModels(ref);
    final effortOptions = _effortOptions(ref, knownModels);
    final modeOptions = hiveModeOptionsFor(l10n, _agentId);
    final defaults = _seatOnline ? ref.watch(agentHostDefaultsProvider((host: _device.host, backend: _agentId))) : null;
    final sameAsActiveHost = _seatOnline && _device.host == activeHost;
    final workspaces = sameAsActiveHost
        ? ref.watch(workspacesProvider.select((s) => s.workspaces))
        : const <Workspace>[];

    final effectiveMode = _mode != null && modeOptions.any((o) => o.id == _mode) ? _mode! : modeOptions.first.id;
    final selectedModeOption = modeOptions.firstWhere((o) => o.id == effectiveMode, orElse: () => modeOptions.first);
    final modeSubtitle = agentModeSubtitle(l10n, _agentId, selectedModeOption);

    final modelInCatalog = _model != null && knownModels.any((m) => m.id == _model);
    final showCustomModelField = knownModels.isEmpty || _customModelOpen || (_model != null && !modelInCatalog);
    final hostDefaultModelLabel = defaults?.model != null ? hiveShortModelLabel(defaults!.model) : null;

    final efforts = [
      ...effortOptions,
      if (_effort != null && !effortOptions.any((e) => e.id == _effort))
        AgentOption(id: _effort!, label: effortLabel(_effort!)),
    ];

    final head = theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant);
    final quiet = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final title = switch (widget.mode) {
      _SheetMode.liveAdd || _SheetMode.draftAdd => l10n.roomAddMember,
      _SheetMode.liveEdit => l10n.roomSeatConfigureTitle(hiveSeatName(widget.seat!)),
      _SheetMode.draftEdit => l10n.roomSeatConfigureTitle(
        widget.initialDraft!.name?.isNotEmpty == true ? widget.initialDraft!.name! : _agentLabel,
      ),
    };
    final primaryLabel = switch (widget.mode) {
      _SheetMode.liveAdd => l10n.roomAddMemberAction,
      _SheetMode.draftAdd => l10n.roomAddMember,
      _SheetMode.liveEdit => l10n.roomMemberSave,
      _SheetMode.draftEdit => l10n.commonSave,
    };

    Widget busyGlyph({Color? color}) => AppMotion.fluid(context)
        ? QuietArc(size: 16, color: color ?? scheme.primary)
        : SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: color ?? scheme.primary),
          );

    Widget section(String sectionTitle, Widget child, {String? caption}) => Padding(
      padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 16, SheetTitleBar.inset, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              Text(sectionTitle, style: head),
              if (caption != null) Text(caption, style: quiet),
            ],
          ),
          child,
        ],
      ),
    );

    final activeLiveSeat = _isLiveEdit && widget.cell?.session != null;
    final roomCwdHint = widget.defaultCwd != null && widget.defaultCwd!.isNotEmpty
        ? '${l10n.roomMemberCwdFollowRoom} (${hiveFolderTail(widget.defaultCwd!)})'
        : l10n.roomMemberCwdPathHint;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetTitleBar(title),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(kSheetGutter, 0, kSheetGutter, 8),
                  child: DecoratedBox(
                    key: const ValueKey('member-config-error'),
                    decoration: BoxDecoration(
                      color: dsh.danger.withValues(alpha: 0.10),
                      borderRadius: AppShape.radiusSm,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(AppIcons.error, size: 15, color: dsh.danger),
                          ),
                          Expanded(
                            child: Text(
                              error,
                              style: theme.textTheme.bodySmall?.copyWith(color: dsh.danger, height: 1.35),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Flexible(
                child: HiveFade(
                  top: 0,
                  bottom: 18,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(bottom: 22),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_isAdd)
                          section(
                            l10n.roomMemberBackend,
                            Column(
                              key: const ValueKey('member-config-backends'),
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 8,
                              children: [
                                for (final device in widget.devices) ...[
                                  if (widget.devices.length > 1)
                                    Row(
                                      spacing: 6,
                                      children: [
                                        Icon(
                                          device.mobile ? AppIcons.thisPhone : AppIcons.computer,
                                          size: 14,
                                          color: quiet?.color,
                                        ),
                                        Flexible(
                                          child: Text(
                                            device.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: quiet,
                                          ),
                                        ),
                                      ],
                                    ),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      for (final agent in device.view.agents)
                                        () {
                                          final selected = device.host == _device.host && agent.id == _agentId;
                                          final countKey = '${device.view.id}/${agent.id}';
                                          final count = widget.existingCounts[countKey] ?? 0;
                                          final baseName = hiveAgentName(agent.id, agent.label);
                                          final chipLabel = count > 0 ? '$baseName ×$count' : baseName;
                                          return HiveKey(
                                            key: ValueKey('member-config-agent-${device.view.id}/${agent.id}'),
                                            label: chipLabel,
                                            leading: Padding(
                                              padding: const EdgeInsetsDirectional.only(start: 4),
                                              child: HiveGlyph(agent.id, name: agent.label, size: 17),
                                            ),
                                            on: selected,
                                            height: 36,
                                            onTap: () => _selectBackend(device, agent),
                                          );
                                        }(),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                            caption: l10n.roomMemberBackendHint,
                          )
                        else
                          Padding(
                            padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 4),
                            child: Row(
                              spacing: 8,
                              children: [
                                HiveGlyph(_agentId, name: _agentLabel, size: 18),
                                Flexible(
                                  child: Text(
                                    _agentLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                ),
                                if ((_seatOnline ? _device.name : l10n.roomMemberAway) case final hostLabel
                                    when hostLabel.isNotEmpty)
                                  Flexible(
                                    child: Text(
                                      hostLabel,
                                      key: const ValueKey('member-config-host-label'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: quiet,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        section(
                          l10n.roomMemberNameLabel,
                          HivePane(
                            child: TextField(
                              key: const ValueKey('member-config-name'),
                              controller: _nameController,
                              enabled: _busy == null,
                              maxLength: 40,
                              buildCounter: (_, {required currentLength, required isFocused, required maxLength}) =>
                                  null,
                              onChanged: (_) => setState(() => _error = null),
                              style: theme.textTheme.bodyMedium,
                              decoration: InputDecoration(
                                hintText: l10n.roomMemberNameHint,
                                hintStyle: theme.textTheme.bodyMedium?.copyWith(color: dsh.textTertiary),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                suffixIcon: _nameController.text.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: l10n.commonClear,
                                        iconSize: 16,
                                        color: dsh.textTertiary,
                                        onPressed: _busy == null
                                            ? () => setState(() {
                                                _nameController.clear();
                                                _error = null;
                                              })
                                            : null,
                                        icon: const Icon(AppIcons.clear),
                                      ),
                              ),
                            ),
                          ),
                        ),
                        if (_session != null || available != null)
                          SwitchListTile.adaptive(
                            key: const ValueKey('hive-use-current-dsh'),
                            contentPadding: EdgeInsets.zero,
                            title: Text(l10n.hiveUseCurrentDsh),
                            subtitle: Text(l10n.hiveUseCurrentDshAbout),
                            value: _session != null,
                            onChanged: _busy != null ? null : (on) => setState(() => _session = on ? available : null),
                          ),
                        if (_session == null) ...[
                          section(
                            l10n.agentControlModel,
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 8,
                              children: [
                                if (knownModels.isNotEmpty) ...[
                                  ModelCardGrid<String?>(
                                    key: const ValueKey('member-config-model-grid'),
                                    entries: <ModelCardEntry<String?>>[
                                      (
                                        value: null,
                                        key: const ValueKey('member-config-model-default'),
                                        name: l10n.commonDefault,
                                        description: hostDefaultModelLabel ?? l10n.agentModelDefault,
                                      ),
                                      for (final item in knownModels)
                                        (
                                          value: item.id,
                                          key: ValueKey('member-config-model-${item.id}'),
                                          name: item.label,
                                          description: item.description,
                                        ),
                                    ],
                                    selected: _model == null && !_customModelOpen
                                        ? const ValueKey('member-config-model-default')
                                        : modelInCatalog && !_customModelOpen
                                        ? ValueKey('member-config-model-$_model')
                                        : null,
                                    onPick: _busy != null
                                        ? null
                                        : (picked) {
                                            Feel.tick();
                                            setState(() {
                                              _model = picked;
                                              _customModelOpen = false;
                                              _modelController.text = picked ?? '';
                                              _error = null;
                                            });
                                          },
                                  ),
                                  Align(
                                    alignment: AlignmentDirectional.centerStart,
                                    child: TextButton.icon(
                                      key: const ValueKey('member-config-custom-model-toggle'),
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        minimumSize: const Size(0, 30),
                                      ),
                                      onPressed: _busy != null
                                          ? null
                                          : () => setState(() => _customModelOpen = !_customModelOpen),
                                      icon: Icon(
                                        showCustomModelField ? AppIcons.collapse : AppIcons.enterPath,
                                        size: 14,
                                      ),
                                      label: Text(l10n.roomMemberModelCustom),
                                    ),
                                  ),
                                ],
                                ExpandReveal(
                                  open: showCustomModelField,
                                  child: HivePane(
                                    child: TextField(
                                      key: const ValueKey('member-config-model-input'),
                                      controller: _modelController,
                                      enabled: _busy == null,
                                      onChanged: (value) => setState(() {
                                        _model = _trimmedOrNull(value);
                                        _error = null;
                                      }),
                                      style: AppType.monoSmall(color: scheme.onSurface),
                                      decoration: InputDecoration(
                                        hintText: l10n.roomMemberModelCustomHint,
                                        hintStyle: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary),
                                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                                        filled: false,
                                        border: InputBorder.none,
                                        enabledBorder: InputBorder.none,
                                        focusedBorder: InputBorder.none,
                                        suffixIcon: _modelController.text.isEmpty
                                            ? null
                                            : IconButton(
                                                tooltip: l10n.commonClear,
                                                iconSize: 16,
                                                color: dsh.textTertiary,
                                                onPressed: _busy == null
                                                    ? () => setState(() {
                                                        _model = null;
                                                        _modelController.clear();
                                                        _error = null;
                                                      })
                                                    : null,
                                                icon: const Icon(AppIcons.clear),
                                              ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (efforts.isNotEmpty)
                            section(
                              l10n.viewModelEffort,
                              SegmentedPill<String?>(
                                key: const ValueKey('member-config-effort-pill'),
                                height: 38,
                                segments: [
                                  PillSegment(null, l10n.commonDefault),
                                  for (final e in efforts) PillSegment(e.id, effortLabel(e.id, e.label)),
                                ],
                                selected: efforts.any((e) => e.id == _effort) ? _effort : null,
                                onChanged: _busy != null
                                    ? null
                                    : (next) => setState(() {
                                        _effort = next;
                                        _error = null;
                                      }),
                              ),
                            ),
                          section(
                            l10n.roomSideFolder,
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 8,
                              children: [
                                HivePane(
                                  child: TextField(
                                    key: const ValueKey('member-config-cwd-input'),
                                    controller: _cwdController,
                                    enabled: _busy == null,
                                    onChanged: (_) => setState(() => _error = null),
                                    style: AppType.monoSmall(color: scheme.onSurface),
                                    decoration: InputDecoration(
                                      prefixIcon: Icon(AppIcons.folder, size: 17, color: scheme.onSurfaceVariant),
                                      prefixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 38),
                                      hintText: roomCwdHint,
                                      hintStyle: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary),
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                                      filled: false,
                                      border: InputBorder.none,
                                      enabledBorder: InputBorder.none,
                                      focusedBorder: InputBorder.none,
                                      suffixIcon: _cwdController.text.isEmpty
                                          ? null
                                          : IconButton(
                                              tooltip: l10n.commonClear,
                                              iconSize: 16,
                                              color: dsh.textTertiary,
                                              onPressed: _busy == null
                                                  ? () => setState(() {
                                                      _cwdController.clear();
                                                      _error = null;
                                                    })
                                                  : null,
                                              icon: const Icon(AppIcons.clear),
                                            ),
                                    ),
                                  ),
                                ),
                                if (sameAsActiveHost || _cwdController.text.trim().isNotEmpty)
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      if (_cwdController.text.trim().isNotEmpty)
                                        HiveKey(
                                          key: const ValueKey('member-config-cwd-default'),
                                          label: l10n.roomMemberCwdFollowRoom,
                                          leading: const Icon(AppIcons.home, size: 15),
                                          height: 32,
                                          onTap: () => setState(() {
                                            _cwdController.clear();
                                            _error = null;
                                          }),
                                        ),
                                      if (sameAsActiveHost)
                                        HiveKey(
                                          key: const ValueKey('member-config-cwd-browse'),
                                          label: l10n.roomMemberCwdBrowse,
                                          leading: const Icon(AppIcons.folderOpen, size: 15),
                                          height: 32,
                                          onTap: () => unawaited(_browseDirectory()),
                                        ),
                                      for (final workspace in workspaces.take(4))
                                        HiveKey(
                                          key: ValueKey('member-config-workspace-${workspace.workspaceId}'),
                                          label: workspaceTitle(workspace),
                                          leading: const Icon(AppIcons.workspace, size: 15),
                                          on: _cwdController.text.trim() == workspace.path,
                                          height: 32,
                                          onTap: () => setState(() {
                                            _cwdController.text = workspace.path;
                                            _error = null;
                                          }),
                                        ),
                                    ],
                                  ),
                                if (activeLiveSeat)
                                  Row(
                                    key: const ValueKey('member-config-cwd-reset-note'),
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    spacing: 6,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.only(top: 1.5),
                                        child: Icon(
                                          AppIcons.info,
                                          size: 14,
                                          color: _cwdChanged ? dsh.info : dsh.textTertiary,
                                        ),
                                      ),
                                      Expanded(
                                        child: Text(
                                          l10n.roomMemberCwdResetNote,
                                          style: theme.textTheme.bodySmall?.copyWith(
                                            color: _cwdChanged ? dsh.info : dsh.textTertiary,
                                            height: 1.35,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                              ],
                            ),
                          ),
                          section(
                            l10n.agentControlMode,
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 6,
                              children: [
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    for (final option in modeOptions)
                                      HiveKey(
                                        key: ValueKey('member-config-mode-${option.id}'),
                                        label: option.label,
                                        leading: agentModeIsBypass(option.id)
                                            ? Icon(AppIcons.permissionRisky, size: 14, color: dsh.warning)
                                            : null,
                                        on: option.id == effectiveMode,
                                        height: 34,
                                        onTap: () => unawaited(_selectMode(option.id)),
                                      ),
                                  ],
                                ),
                                if (modeSubtitle != null && modeSubtitle.isNotEmpty) Text(modeSubtitle, style: quiet),
                              ],
                            ),
                          ),
                        ],
                        if (_isLiveEdit) ...[
                          const SizedBox(height: 18),
                          SheetGroup(
                            children: [
                              ListPageRow(
                                key: const ValueKey('member-config-reset'),
                                leading: Icon(AppIcons.refresh, size: 18, color: scheme.onSurfaceVariant),
                                title: l10n.roomSeatRebind,
                                subtitle: l10n.roomSeatRebindAbout,
                                subtitleMaxLines: 2,
                                onTap: _busy == null ? () => unawaited(_resetSession()) : null,
                                trailing: _busy == 'reset' ? busyGlyph() : null,
                              ),
                              ListPageRow(
                                key: const ValueKey('member-config-remove'),
                                leading: Icon(AppIcons.removeMember, size: 18, color: scheme.error),
                                title: l10n.roomSeatRemove,
                                danger: true,
                                onTap: _busy == null ? () => unawaited(_removeSeat()) : null,
                                trailing: _busy == 'remove' ? busyGlyph(color: scheme.error) : null,
                              ),
                            ],
                          ),
                        ] else if (widget.mode == _SheetMode.draftEdit && widget.canRemoveDraft) ...[
                          const SizedBox(height: 18),
                          SheetGroup(
                            children: [
                              ListPageRow(
                                key: const ValueKey('member-config-draft-remove'),
                                leading: Icon(AppIcons.removeMember, size: 18, color: scheme.error),
                                title: l10n.roomMemberRemoveFromDraft,
                                danger: true,
                                chevron: false,
                                onTap: () {
                                  Feel.tick();
                                  Navigator.of(context).pop(const HiveDraftMemberRemoved());
                                },
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 6, SheetTitleBar.inset, 14),
                child: FilledButton(
                  key: const ValueKey('member-config-submit'),
                  onPressed: _busy != null ? null : () => unawaited(_submit()),
                  child: _busy == 'add' || _busy == 'save' ? busyGlyph(color: scheme.onPrimary) : Text(primaryLabel),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
