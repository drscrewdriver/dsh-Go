// Read-only first-screen summary shown when the drawer is still syncing.
import 'package:dsh_client/dsh_client.dart' show SessionSummary;
import 'package:flutter/material.dart';

import '../../../state/drawer_view_state.dart';
import '../../../state/read_list_cache.dart';
import '../../common/read_list_status.dart';
import 'drawer_list.dart';

class ShortSyncingSessionList extends StatelessWidget {
  const ShortSyncingSessionList({
    super.key,
    required this.scope,
    required this.onOpen,
    required this.onLongPress,
    this.now,
    this.status = ReadListStatus.updating,
  });

  final DrawerScope scope;
  final ValueChanged<String> onOpen;
  final ValueChanged<SessionSummary> onLongPress;
  final DateTime? now;

  /// Updating while a refresh is in flight; failed/offline when the cached
  /// shadow is all a weak network can still show.
  final ReadListStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              readListStatusText(status),
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        ),
        Expanded(
          child: DrawerConversationList(
            now: now,
            readOnly: true,
            allowReadOnlyLongPress: true,
            scopeOverride: scope,
            onOpen: onOpen,
            onLongPress: onLongPress,
          ),
        ),
      ],
    );
  }
}
