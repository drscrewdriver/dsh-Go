part of 'skydive_lab_page.dart';

/// Which screen it works on, and by what way in.
class _ModeSheet extends ConsumerWidget {
  const _ModeSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(skydiveStateProvider.select((s) => (mode: s.captureMode, native: s.nativeStatus)));
    final phone = ref.watch(phoneProvider.select((s) => s.status));
    final l10n = context.l10n;
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(l10n.skydivePickScreen),
          SheetGroup(
            children: [
              for (final mode in SkydiveCaptureMode.values)
                ListPageRow(
                  key: ValueKey('skydive-mode-${mode.wire}'),
                  title: _modeName(l10n, mode),
                  subtitle: switch (mode) {
                    SkydiveCaptureMode.mainA11y when !_modeReady(mode, s.native, phone) =>
                      phone.a11y.enabled ? l10n.skydiveAccessDisconnected : l10n.skydiveNeedsAccess,
                    _ when !_modeReady(mode, s.native, phone) => l10n.skydiveNeedsChannel,
                    SkydiveCaptureMode.backgroundVirtual => l10n.skydiveBackgroundHint,
                    SkydiveCaptureMode.mainPrivileged => l10n.skydiveMainHint,
                    SkydiveCaptureMode.mainA11y => l10n.skydiveAccessHint,
                  },
                  subtitleMaxLines: 2,
                  chevron: false,
                  trailing: s.mode == mode
                      ? Icon(AppIcons.selected, size: 20, color: Theme.of(context).colorScheme.primary)
                      : null,
                  onTap: () => Navigator.pop(context, mode),
                ),
            ],
          ),
          SheetGroup(
            children: [
              ListPageRow(
                key: const ValueKey('skydive-dnd-row'),
                icon: AppIcons.dndMode,
                title: l10n.phoneDndTitle,
                onTap: () {
                  final navigator = Navigator.of(context)..pop();
                  unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const PhoneDndPage())));
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}

enum _AccountAction { signIn, paste, copy, signOut }

class _AccountSheet extends ConsumerWidget {
  const _AccountSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(skydiveStateProvider.select((s) => s.credentials));
    final l10n = context.l10n;
    void pick(_AccountAction action) => Navigator.pop(context, action);
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(l10n.skydiveAccount),
          if (account?.expiresAtDateTime case final until?)
            Padding(
              padding: const EdgeInsets.fromLTRB(kSheetGutter + 4, 0, kSheetGutter + 4, 8),
              child: Text(
                '${account!.email ?? account.accountId} · ${l10n.skydiveExpires(_stamp(until))}',
                style: AppType.tabular(
                  Theme.of(context).textTheme.bodySmall!.copyWith(color: DshColors.of(context).textTertiary),
                ),
              ),
            ),
          SheetGroup(
            children: [
              ListPageRow(
                icon: AppIcons.browser,
                title: l10n.skydiveLoginAgain,
                chevron: false,
                onTap: () => pick(_AccountAction.signIn),
              ),
              ListPageRow(
                icon: AppIcons.paste,
                title: l10n.skydivePasteCallback,
                subtitle: l10n.skydivePasteCallbackHint,
                chevron: false,
                onTap: () => pick(_AccountAction.paste),
              ),
              ListPageRow(
                icon: AppIcons.copy,
                title: l10n.skydiveCopyAuth,
                subtitle: l10n.skydiveCopyAuthHint,
                chevron: false,
                onTap: () => pick(_AccountAction.copy),
              ),
              ListPageRow(
                icon: AppIcons.logout,
                title: l10n.commonSignOut,
                danger: true,
                chevron: false,
                onTap: () => pick(_AccountAction.signOut),
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  static String _stamp(DateTime at) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(at.month)}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}';
  }
}

/// For a browser that signed in but never came back: the address it stopped at.
class _PasteCallbackSheet extends StatefulWidget {
  const _PasteCallbackSheet({required this.authorizeUrl});

  final String authorizeUrl;

  @override
  State<_PasteCallbackSheet> createState() => _PasteCallbackSheetState();
}

class _PasteCallbackSheetState extends State<_PasteCallbackSheet> {
  final _link = TextEditingController();
  bool _empty = false;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final clip = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    if (!mounted || clip.isEmpty) return;
    _link.text = clip;
    setState(() => _empty = false);
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.authorizeUrl));
    if (mounted) showBriefNotice(context, context.l10n.skydiveCopySuccess);
  }

  void _submit() {
    final link = _link.text.trim();
    if (link.isEmpty) return setState(() => _empty = true);
    Navigator.pop(context, link);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    final colors = DshColors.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(l10n.skydivePasteCallback),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: kSheetGutter),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(l10n.skydivePasteHelp, style: text.bodySmall?.copyWith(color: colors.textTertiary)),
                  const SizedBox(height: 12),
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: _keyFill(context),
                      shape: const RoundedSuperellipseBorder(borderRadius: AppShape.radiusLg),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _link,
                            minLines: 2,
                            maxLines: 4,
                            style: text.bodyMedium,
                            onChanged: (_) {
                              if (_empty) setState(() => _empty = false);
                            },
                            decoration: _bareInput(
                              context,
                              'http://localhost:1455/auth/callback?…',
                              const EdgeInsets.fromLTRB(16, 13, 8, 13),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(8),
                          child: FixButton(label: l10n.skydivePaste, onPressed: () => unawaited(_paste())),
                        ),
                      ],
                    ),
                  ),
                  ExpandReveal(
                    open: _empty,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(l10n.skydivePasteEmpty, style: text.bodySmall?.copyWith(color: colors.danger)),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        flex: 10,
                        child: _WideKey(label: l10n.skydiveCopyAuth, onTap: () => unawaited(_copy())),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 13,
                        child: _WideKey(label: l10n.skydiveLoginFinish, filled: true, onTap: _submit),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
