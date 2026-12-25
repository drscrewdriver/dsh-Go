// The public picture of a workshop item (ui/workshop/workshop_widgets.dart):
// where its address comes from, how each kind is drawn, and that a missing
// or failed picture leaves the letter square and nothing else changes.

import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/state/workshop_catalog_state.dart';
import 'package:dsh_app/state/workshop_dependencies.dart';
import 'package:dsh_app/ui/plugins/plugin_widgets.dart' show PluginAvatar;
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/ui/workshop/workshop_widgets.dart';
import 'package:dsh_app/workshop/workshop_client.dart';
import 'package:dsh_app/workshop/workshop_models.dart';
import 'package:dsh_app/workshop/workshop_preview_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/workshop_page_samples.dart';
import '../../workshop/support.dart';

class _Catalog extends WorkshopCatalogController {
  _Catalog(this.entry, this.stale);
  final WorkshopEntry entry;
  final bool stale;
  @override
  Future<void> refresh() async {
    state = state.copyWith(
      snapshot: WorkshopCatalogSnapshot(
        catalog: state.snapshot!.catalog,
        fetchedAt: DateTime.utc(2026, 11, 12),
        stale: false,
      ),
    );
  }

  @override
  WorkshopCatalogState build() => WorkshopCatalogState(
    origin: workshopTestOrigin,
    snapshot: WorkshopCatalogSnapshot(
      catalog: WorkshopCatalog.fromJson(workshopCatalogJson(entries: [entry.toJson()])),
      fetchedAt: DateTime.utc(2026, 11, 11),
      stale: stale,
    ),
  );
}

// Widget tests use in-memory content. The client suite exercises disk, URL,
// digest, coalescing and revalidation with the real preview cache.
class _Pictures extends WorkshopPreviewCache {
  _Pictures(WorkshopClient client, this.fail) : super(client.origin, client.http, client.cacheFile.parent, () => null);
  bool fail;
  final requests = <String>[];
  final bytes = workshopPng();

  @override
  Future<Uint8List?> load(WorkshopPreview image) async {
    requests.add(origin.resolve(image.path).toString());
    if (fail) throw const WorkshopException('workshop_preview_unavailable');
    return bytes;
  }
}

class _Client extends WorkshopClient {
  _Client(bool fail)
    : super(
        origin: workshopTestOrigin,
        cacheFile: File('${Directory.systemTemp.path}/workshop-preview-view-unused.json'),
        http: FakeWorkshopHttp((method, url, headers, body) => throw StateError('no HTTP expected')),
      ) {
    pictures = _Pictures(this, fail);
  }

  late final _Pictures pictures;
  @override
  WorkshopPreviewCache get previews => pictures;
}

Future<_Pictures> _pump(
  WidgetTester tester,
  Widget child, {
  bool ready = true,
  bool fail = false,
  bool stale = false,
}) async {
  final entry = child is WorkshopEntryAvatar ? child.entry : (child as WorkshopPreviewPanel).entry;
  final client = _Client(fail);
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        workshopCatalogProvider.overrideWith(() => _Catalog(entry, stale)),
        workshopClientProvider.overrideWith((ref) async {
          if (!ready) throw const WorkshopException('workshop_unconfigured');
          return client;
        }),
      ],
      child: MaterialApp(
        theme: buildLightTheme(),
        home: Scaffold(body: Center(child: child)),
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  return client.pictures;
}

String _expectedUrl(WorkshopEntry entry) => '$workshopTestOrigin${entry.preview!.path}';

void main() {
  testWidgets('a pet with a picture: its address is the data layer\'s, drawn with hard edges', (tester) async {
    final entry = workshopSamplePreviewEntry();
    final cache = await _pump(tester, WorkshopEntryAvatar(entry, size: 64));
    expect(cache.requests, [_expectedUrl(entry)]);

    final image = tester.widget<Image>(find.byType(Image));
    expect((image.image as MemoryImage).bytes, cache.bytes);
    expect(image.filterQuality, FilterQuality.none);
    expect(image.fit, BoxFit.contain);
    expect(tester.getSize(find.byType(WorkshopEntryAvatar)), const Size(64, 64));
  });

  testWidgets('a companion with a cover: smoothed, filling the square, decoded no larger than shown', (tester) async {
    final entry = workshopSamplePreviewEntry(kind: 'companion');
    final cache = await _pump(tester, WorkshopEntryAvatar(entry));
    expect(cache.requests, [_expectedUrl(entry)]);

    final image = tester.widget<Image>(find.byType(Image));
    final provider = image.image;
    expect(provider, isA<ResizeImage>());
    expect(((provider as ResizeImage).imageProvider as MemoryImage).bytes, cache.bytes);
    expect(image.filterQuality, FilterQuality.medium);
    expect(image.fit, BoxFit.cover);
  });

  testWidgets('a picture that cannot be had leaves the letter square, and raises nothing', (tester) async {
    final cache = await _pump(tester, WorkshopEntryAvatar(workshopSamplePreviewEntry()), fail: true);
    expect(cache.requests, hasLength(1));

    expect(find.byType(PluginAvatar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a 304 refresh retries a failed preview without closing the grid', (tester) async {
    final cache = await _pump(tester, WorkshopEntryAvatar(workshopSamplePreviewEntry()), fail: true);
    expect(cache.requests, hasLength(1));
    cache.fail = false;
    final container = ProviderScope.containerOf(tester.element(find.byType(WorkshopEntryAvatar)), listen: false);
    await container.read(workshopCatalogProvider.notifier).refresh();
    await tester.pump();
    await tester.pump();
    expect(cache.requests, hasLength(2));
    expect(tester.widget<Image>(find.byType(Image)).image, isA<MemoryImage>());
  });

  testWidgets('a stale catalog cannot display a cached preview', (tester) async {
    final cache = await _pump(tester, WorkshopEntryAvatar(workshopSamplePreviewEntry()), stale: true);
    expect(cache.requests, isEmpty);
    expect(find.byType(Image), findsNothing);
    expect(find.byType(PluginAvatar), findsOneWidget);
  });

  testWidgets('no picture for this release: the letter square, and no image is asked for', (tester) async {
    await _pump(tester, WorkshopEntryAvatar(workshopSampleEntry()));

    expect(find.byType(Image), findsNothing);
    expect(find.byType(PluginAvatar), findsOneWidget);
  });

  testWidgets('the workshop is not ready to say where pictures are: the letter square', (tester) async {
    await _pump(tester, WorkshopEntryAvatar(workshopSamplePreviewEntry()), ready: false);

    expect(find.byType(Image), findsNothing);
    expect(find.byType(PluginAvatar), findsOneWidget);
  });

  testWidgets('a detail picture that cannot be had shows the letter square, not an empty frame', (tester) async {
    final cache = await _pump(tester, WorkshopPreviewPanel(workshopSamplePreviewEntry()), fail: true);
    expect(cache.requests, hasLength(1));

    expect(find.byType(PluginAvatar), findsOneWidget);
    expect(tester.getSize(find.byType(PluginAvatar)), const Size(72, 72));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the detail panel shows the picture at a size to judge it by, or is not there at all', (tester) async {
    final entry = workshopSamplePreviewEntry();
    final cache = await _pump(tester, WorkshopPreviewPanel(entry));
    expect(cache.requests, [_expectedUrl(entry)]);
    expect((tester.widget<Image>(find.byType(Image)).image as MemoryImage).bytes, cache.bytes);
    expect(tester.getSize(find.byType(WorkshopPreviewPanel)).height, greaterThan(100));

    await _pump(tester, WorkshopPreviewPanel(workshopSampleEntry()));
    expect(find.byType(Image), findsNothing);
    expect(tester.getSize(find.byType(WorkshopPreviewPanel)), Size.zero);
  });
}
