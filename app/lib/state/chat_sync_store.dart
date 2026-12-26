import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

/// Remote mobile-sync transcript store (one SQLite connection per app process).
Future<SyncTranscriptStore> _openSyncStore() async {
  final directory = await getApplicationSupportDirectory();
  return SyncTranscriptStore(sqlite3.open('${directory.path}/sync-transcripts.sqlite'));
}

final syncTranscriptStoreProvider = FutureProvider<SyncTranscriptStore>((ref) async {
  final store = await _openSyncStore();
  ref.onDispose(store.close);
  return store;
});
