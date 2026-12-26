import 'package:dsh_client/dsh_client.dart' show SyncDisplayItem;

/// One local optimistic prompt that an authoritative user row can settle.
class RemotePendingEcho {
  const RemotePendingEcho({required this.requestId, required this.text, this.failed = false});
  final String requestId;
  final String text;
  final bool failed;
}

/// Returns request ids whose authoritative echo appeared in [rows].
///
/// A row carrying the adapter's requestId settles exactly that prompt. Rows
/// from an older adapter have no id: only a human row that is new since the
/// previous applied cursor can settle one non-failed prompt with the exact
/// same text. Duplicate texts therefore settle one prompt per new row, never
/// every matching prompt at once; user rows from another device cannot clear
/// prompts that have no new row of their own.
Set<String> settleRemotePendingEchoes({
  required Iterable<RemotePendingEcho> pending,
  required Iterable<SyncDisplayItem> rows,
  required int previousCursor,
  required int newCursor,
}) {
  final pendingList = pending.toList(growable: false);
  final byId = {for (final p in pendingList) p.requestId: p};
  final matched = <String>{};
  final newTexts = <String>[];
  for (final row in rows) {
    if (row.kind != 'message' || row.raw['role'] != 'user') continue;
    final requestId = row.raw['requestId'];
    if (requestId is String && requestId.isNotEmpty) {
      if (byId.containsKey(requestId)) matched.add(requestId);
      continue;
    }
    if (row.seq <= previousCursor || row.seq > newCursor) continue;
    final text = row.raw['text'];
    if (text is String) newTexts.add(text);
  }
  for (final text in newTexts) {
    for (final prompt in pendingList) {
      if (prompt.failed || matched.contains(prompt.requestId)) continue;
      if (prompt.text == text) {
        matched.add(prompt.requestId);
        break;
      }
    }
  }
  return matched;
}
