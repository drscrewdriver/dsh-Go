import 'package:dsh_client/dsh_client.dart' show SessionSummary;

/// Read-only drawer scopes that live only on this phone. Their ids are stored
/// in [WorkspacePrefs.selected] under the active host; they never enter the
/// host's workspace registry or the new-conversation workspace selector.
enum PseudoWorkspace {
  active('@active'),
  recentUnanswered('@recent-unanswered');

  const PseudoWorkspace(this.id);
  final String id;

  bool matches(
    SessionSummary session, {
    required DateTime now,
    Set<String> unread = const {},
    Set<String> pendingIds = const {},
  }) => switch (this) {
    PseudoWorkspace.active => session.running,
    // Approval/question waits count even while a turn is still running; a
    // finished-but-unseen conversation stands in for assistant-last waiting
    // until the host exposes a last-speaker watermark.
    PseudoWorkspace.recentUnanswered =>
      !session.updatedAt.isBefore(now.subtract(const Duration(hours: 1))) &&
          (unread.contains(session.sessionId) || pendingIds.contains(session.sessionId)),
  };
}

const Duration pseudoRecentWindow = Duration(hours: 1);

PseudoWorkspace? pseudoWorkspaceFromId(String? id) {
  if (id == null) return null;
  for (final view in PseudoWorkspace.values) {
    if (view.id == id) return view;
  }
  return null;
}

bool isPseudoWorkspaceId(String? id) => pseudoWorkspaceFromId(id) != null;
