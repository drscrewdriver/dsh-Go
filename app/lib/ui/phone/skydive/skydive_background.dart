part of 'skydive_lab_page.dart';

class _BackgroundAppSheet extends ConsumerStatefulWidget {
  const _BackgroundAppSheet();

  @override
  ConsumerState<_BackgroundAppSheet> createState() => _BackgroundAppSheetState();
}

class _BackgroundAppSheetState extends ConsumerState<_BackgroundAppSheet> {
  late final _apps = ref.read(skydiveChannelProvider).launchableApps();
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.72),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetHeader(l10n.skydiveInitialApp),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: kSheetGutter, vertical: 8),
                child: TextField(
                  key: const ValueKey('skydive-app-search'),
                  decoration: InputDecoration(hintText: l10n.skydiveInitialAppHint),
                  autocorrect: false,
                  onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
                  onSubmitted: (value) {
                    final name = value.trim();
                    // A partial search must never launch the first fuzzy match.
                    if (RegExp(r'^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+$').hasMatch(name)) {
                      Navigator.pop(context, MapEntry(name, name));
                    }
                  },
                ),
              ),
              Expanded(
                child: FutureBuilder<Map<String, String>>(
                  future: _apps,
                  builder: (context, result) {
                    if (result.connectionState != ConnectionState.done) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    final apps = [
                      for (final app in result.data?.entries ?? const <MapEntry<String, String>>[])
                        if (app.key.toLowerCase().contains(_query) || app.value.toLowerCase().contains(_query)) app,
                    ]..sort((a, b) => a.value.compareTo(b.value));
                    if (apps.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.all(kSheetGutter),
                        child: Text(result.hasError ? l10n.skydiveAppListFailed : l10n.skydiveAppNoResults),
                      );
                    }
                    return ListView.builder(
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: apps.length,
                      itemBuilder: (context, i) => ListPageRow(
                        title: apps[i].value,
                        subtitle: apps[i].key,
                        chevron: false,
                        onTap: () => Navigator.pop(context, apps[i]),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BackgroundPreview extends ConsumerStatefulWidget {
  const _BackgroundPreview();

  @override
  ConsumerState<_BackgroundPreview> createState() => _BackgroundPreviewState();
}

class _BackgroundPreviewState extends ConsumerState<_BackgroundPreview> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final t = ref.watch(skydiveStateProvider.select((s) => s.phase == 'streaming' ? s.telemetry : null));
    if (t == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final id = t.previewTextureId;
    final text = Theme.of(context).textTheme;
    if (t.previewFloating) {
      return _Remark('${l10n.skydiveFloatingPreview} · ${l10n.skydiveFrames(t.framesSent)}');
    }
    if (id == null || t.width <= 0 || t.height <= 0) {
      return _Remark(t.previewFailed ? l10n.skydivePreviewFailed : l10n.skydivePreviewWaiting);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Semantics(
        button: true,
        label: l10n.skydivePreview,
        expanded: _expanded,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _expanded = !_expanded),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                  child: Row(
                    children: [
                      Expanded(child: Text(l10n.skydivePreview, style: text.labelLarge)),
                      Text(l10n.skydiveFrames(t.framesSent), style: text.labelSmall),
                      const SizedBox(width: 8),
                      Icon(_expanded ? AppIcons.collapse : AppIcons.fullscreen, size: 18),
                    ],
                  ),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * (_expanded ? 0.66 : 0.34)),
                  child: AspectRatio(
                    aspectRatio: t.width / t.height,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Texture(textureId: id),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    [?t.topPackage, '${t.fps.toStringAsFixed(1)} fps'].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.labelSmall,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
