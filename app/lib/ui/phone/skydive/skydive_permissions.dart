part of 'skydive_lab_page.dart';

class _PermissionsCard extends ConsumerWidget {
  const _PermissionsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(skydiveStateProvider.select((s) => (grants: s.liveGrants, settings: s.allowSettings)));
    final l10n = context.l10n;
    final count = s.grants.length + (s.settings ? 1 : 0);
    return ListPageCard(
      children: [
        ListPageRow(
          key: const ValueKey('skydive-permissions'),
          icon: AppIcons.unlockOwnApp,
          title: l10n.skydivePermissions,
          subtitle: l10n.skydivePermissionsHint,
          subtitleMaxLines: 2,
          meta: count == 0 ? null : l10n.phoneUnlockCount(count),
          onTap: () => unawaited(
            showAppSheet<void>(context, isScrollControlled: true, builder: (_) => const _PermissionsSheet()),
          ),
        ),
      ],
    );
  }
}

class _PermissionsSheet extends ConsumerWidget {
  const _PermissionsSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(skydiveStateProvider.select((s) => (grants: s.liveGrants, settings: s.allowSettings)));
    final ctrl = ref.read(skydiveStateProvider.notifier);
    final l10n = context.l10n;

    Widget grant(SkydiveGrant grant, String title, String hint) => _SwitchRow(
      switchKey: ValueKey('skydive-grant-${grant.name}'),
      title: title,
      subtitle: hint,
      value: s.grants.contains(grant),
      onChanged: (on) {
        final grants = {...ref.read(skydiveStateProvider).liveGrants};
        on ? grants.add(grant) : grants.remove(grant);
        unawaited(ctrl.setLiveGrants(grants));
      },
    );

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(l10n.skydivePermissions),
            Flexible(
              child: ScrollEdgeFade(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    SheetGroup(
                      title: l10n.skydiveLiveGrants,
                      children: [
                        grant(SkydiveGrant.ownApp, l10n.phoneUnlockOwnApp, l10n.skydiveOwnAppHint),
                        grant(SkydiveGrant.systemUi, l10n.skydiveSystemUi, l10n.phoneUnlockSystemHint),
                        grant(SkydiveGrant.protectedApps, l10n.phoneUnlockBanks, l10n.skydiveProtectedHint),
                        grant(SkydiveGrant.secretFields, l10n.phoneUnlockSecrets, l10n.skydiveSecretsHint),
                        _SwitchRow(
                          switchKey: const ValueKey('skydive-allow-settings-switch'),
                          title: l10n.skydiveSettings,
                          subtitle: l10n.skydiveSettingsHint,
                          value: s.settings,
                          onChanged: ctrl.setAllowSettings,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
