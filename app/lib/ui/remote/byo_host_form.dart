import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/hosts_state.dart';
import '../common/app_dialog.dart';
import '../providers/provider_widgets.dart' show FormFieldBlock, FormFieldGroup;
import '../settings/settings_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// Add or edit a LAN host: the HTTP(S) address of a DSH Web this phone can
/// reach (LAN, VPN, reverse proxy or tunnel, set up by the person) and the
/// launch token it shows. No SSH, no discovery, no fallback.
class ByoHostFormPage extends ConsumerStatefulWidget {
  const ByoHostFormPage({super.key, this.existing});

  final ByoHostConfig? existing;

  @override
  ConsumerState<ByoHostFormPage> createState() => _ByoHostFormPageState();
}

class _ByoHostFormPageState extends ConsumerState<ByoHostFormPage> {
  late final TextEditingController _name;
  late final TextEditingController _address;
  late final TextEditingController _token;
  bool _saving = false;
  String? _addressError;
  String? _tokenError;
  String? _formError;

  bool get _editing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _name = TextEditingController(text: existing?.name ?? '');
    _address = TextEditingController(text: existing?.baseUrl ?? '');
    _token = TextEditingController();
    if (existing != null) _loadSavedToken(existing);
  }

  Future<void> _loadSavedToken(ByoHostConfig existing) async {
    final saved = await ref.read(hostsProvider.notifier).loadByoToken(existing.id);
    if (!mounted) return;
    if (saved != null && saved.isNotEmpty) {
      setState(() => _token.text = saved);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final l10n = appL10n;
    // A pasted launch URL (http://host:port/?token=…) carries its own token.
    final entry = parseByoEntry(_address.text);
    var token = _token.text.trim();
    if (token.isEmpty) token = (entry.token ?? '').trim();
    final address = entry.baseUrl;
    setState(() {
      _addressError = address == null ? l10n.remoteLanAddressInvalid : null;
      _tokenError = token.isEmpty ? l10n.remoteLanTokenRequired : null;
      _formError = null;
    });
    if (address == null || token.isEmpty) return;
    final base = Uri.parse(address);
    final typed = _name.text.trim();
    final name = typed.isEmpty ? (base.host.isEmpty ? address : base.host) : typed;
    final config = ByoHostConfig(id: widget.existing?.id ?? newByoHostId(), name: name, baseUrl: address);
    setState(() => _saving = true);
    try {
      final saved = await ref.read(hostsProvider.notifier).saveByo(config, token: token);
      if (!mounted) return;
      if (!saved) {
        setState(() => _formError = l10n.commonSaveFailed);
        return;
      }
      Navigator.of(context).pop(config);
    } catch (_) {
      if (mounted) setState(() => _formError = l10n.commonSaveFailed);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final l10n = appL10n;
    final existing = widget.existing;
    if (existing == null) return;
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.commonDelete),
        content: Text(existing.name),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(l10n.commonCancel)),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: DshColors.of(dialog).danger,
              foregroundColor: DshColors.of(dialog).onDanger,
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l10n.commonDelete),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final removed = await ref.read(hostsProvider.notifier).removeByo(existing.id);
    if (!mounted) return;
    if (!removed) {
      setState(() => _formError = appL10n.commonSaveFailed);
      return;
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final mono = AppType.mono(size: 15, color: theme.colorScheme.onSurface, height: 1.4);
    return AppPage.list(
      title: _editing ? l10n.remoteEditHost : l10n.remoteAddLanHost,
      subtitle: _editing ? null : Text(l10n.remoteLanHostIntro),
      children: [
        SettingsSection(
          children: [
            FormFieldGroup(
              children: [
                FormFieldBlock(
                  label: l10n.commonName,
                  child: TextField(
                    controller: _name,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(hintText: l10n.remoteHostNameHint),
                  ),
                ),
                FormFieldBlock(
                  label: l10n.remoteLanAddress,
                  helper: l10n.remoteLanAddressHelp,
                  error: _addressError,
                  child: TextField(
                    controller: _address,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.next,
                    style: mono,
                    onChanged: (_) {
                      if (_addressError != null) setState(() => _addressError = null);
                    },
                    decoration: InputDecoration(hintText: l10n.remoteLanAddressHint),
                  ),
                ),
                FormFieldBlock(
                  label: l10n.remoteDshToken,
                  helper: l10n.remoteLanTokenHelp,
                  error: _tokenError,
                  child: TextField(
                    controller: _token,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    textInputAction: TextInputAction.done,
                    style: mono,
                    onChanged: (_) {
                      if (_tokenError != null) setState(() => _tokenError = null);
                    },
                    decoration: const InputDecoration(),
                  ),
                ),
              ],
            ),
          ],
        ),
        if (_formError case final error?)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
            child: Text(error, style: theme.textTheme.bodySmall?.copyWith(color: colors.danger)),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(l10n.commonSave),
          ),
        ),
        if (_editing)
          Center(
            child: TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: colors.danger),
              onPressed: _saving ? null : _delete,
              icon: const Icon(AppIcons.delete, size: 19),
              label: Text(l10n.remoteDeleteHost),
            ),
          ),
      ],
    );
  }
}
