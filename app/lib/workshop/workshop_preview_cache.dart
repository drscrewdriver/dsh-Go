import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'workshop_http.dart';
import 'workshop_models.dart';

/// A file is never an authorization. Only descriptors from the current
/// freshly validated catalog can be displayed, including after a 304.
class WorkshopPreviewCache {
  WorkshopPreviewCache(this.origin, this.http, Directory root, this.current)
    : directory = Directory('${root.path}/previews/${sha256.convert(utf8.encode(origin.toString()))}');

  final Uri origin;
  final WorkshopHttp http;
  final Directory directory;
  final _pending = <String, Future<Uint8List>>{};
  final WorkshopCatalog? Function() current;
  bool _available(WorkshopPreview image) =>
      _current.contains(image.path) &&
      (current()?.entries.any((row) => row.preview?.path == image.path && row.preview?.size == image.size) ?? false);
  final _current = <String>{};
  final _files = <String>{};

  void accept(WorkshopCatalog catalog) {
    _current.clear();
    _files.clear();
    var remaining = 32 * 1024 * 1024;
    for (final entry in catalog.entries) {
      final image = entry.preview;
      if (image == null) continue;
      _current.add(image.path);
      if (image.size <= remaining && _files.add('${image.sha256}.png')) remaining -= image.size;
    }
  }

  Future<void> prune() async {
    try {
      if (!await directory.exists()) return;
      await for (final file in directory.list(followLinks: false)) {
        final name = file.uri.pathSegments.last;
        if (file is File && name.endsWith('.png') && !_files.contains(name)) await file.delete();
      }
    } on FileSystemException {
      // Cache storage is optional. A failed cleanup cannot block browsing.
    }
  }

  Future<Uint8List?> load(WorkshopPreview image) async {
    if (!_available(image)) return null;
    final bytes = await _pending.putIfAbsent(
      image.path,
      () => _read(image).whenComplete(() {
        _pending.remove(image.path);
      }),
    );
    return _available(image) ? bytes : null;
  }

  Future<Uint8List> _read(WorkshopPreview image) async {
    final name = '${image.sha256}.png';
    final file = File('${directory.path}/$name');
    bool valid(Uint8List data) => data.length == image.size && sha256.convert(data).toString() == image.sha256;
    try {
      if (await file.exists() && await file.length() == image.size) {
        final bytes = await file.readAsBytes();
        if (valid(bytes)) return bytes;
      }
    } on FileSystemException {
      // A missing, evicted or unreadable file is a cache miss.
    }
    final response = await http.get(origin.resolve(image.path));
    if (response.status != 200) {
      await response.discard();
      workshopInvalid('workshop_preview_unavailable');
    }
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response.body.timeout(const Duration(seconds: 15))) {
      if (buffer.length + chunk.length > image.size) workshopInvalid('workshop_preview_size');
      buffer.add(chunk);
    }
    final bytes = buffer.takeBytes();
    if (!valid(bytes)) workshopInvalid('workshop_preview_invalid');
    if (_files.contains(name) && _available(image)) {
      try {
        await directory.create(recursive: true);
        await file.writeAsBytes(bytes);
        if (!_files.contains(name) || !_available(image)) await file.delete();
      } on FileSystemException {
        // Still display verified bytes when the disk is full.
      }
    }
    return bytes;
  }
}
