// SPDX-FileCopyrightText: 2026 DSH Go contributors
// SPDX-License-Identifier: MIT
// Remote mobile-sync transport. Uses the Host's allowlisted
// `plugin.route.call` bridge instead of DshHttpCarrier.
library;

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';

import '../util/bytes.dart';
import 'tunnel_carrier.dart';

/// [MobileSyncTransport] over [RemoteTunnelCarrier] and the mobile adapter's
/// read-only private `/api/dsh-go-mobile-sync/v1/session/messages` route.
///
/// The current host bridge is unary only, so [openStream] is a cursor-based
/// long poll over the same snapshot/increment endpoint. The interface is
/// identical to the local HTTP transport: reconnect with `lastEventId`
/// resumes with `afterSeq=cursor`, and a Host `resyncRequired` is surfaced
/// as `session/resync-required` so [SessionSyncSession] takes a new snapshot.
final class RemoteMobileSyncTransport implements MobileSyncTransport {
  RemoteMobileSyncTransport(this.carrier, {this.pollInterval = const Duration(seconds: 2), this.streamLimit = 50});

  static const messagesRoute = 'api/dsh-go-mobile-sync/v1/session/messages';

  final RemoteTunnelCarrier carrier;
  final Duration pollInterval;
  final int streamLimit;

  @override
  Future<MobileMessagesResponse> fetchMessages(
    SessionSyncEpoch epoch, {
    int? afterSeq,
    int? beforeSeq,
    int? limit,
    bool thin = false,
  }) async {
    final body = <String, Object?>{
      'sessionId': epoch.sessionId,
      'afterSeq': ?afterSeq,
      'beforeSeq': ?beforeSeq,
      'limit': ?limit,
      if (thin) 'thin': '1',
    };
    final result = await carrier.callPluginRoute(messagesRoute, body);
    if (result.status != 200) {
      final error = asMap(asMap(result.json)?['error']);
      throw DshRemoteException(
        asString(error?['code']) ?? 'mobile_http_${result.status}',
        asString(error?['message']) ?? 'Mobile sync request failed (HTTP ${result.status}).',
      );
    }
    final json = asMap(result.json);
    if (json == null) {
      throw const DshProtocolException('$messagesRoute: invalid response');
    }
    return MobileMessagesResponse.fromJson(json);
  }

  @override
  Stream<Map<String, Object?>> openStream(SessionSyncEpoch epoch, {String? lastEventId}) async* {
    int? cursor = _resumeCursor(lastEventId, epoch.sessionId);
    while (true) {
      final response = await fetchMessages(epoch, afterSeq: cursor, limit: streamLimit);
      if (response.resyncRequired) {
        yield const <String, Object?>{'type': 'session/resync-required'};
        cursor = null;
      } else if (cursor == null || response.lastSeq > cursor) {
        yield <String, Object?>{'type': 'mobile/messages', 'response': response};
        cursor = response.lastSeq;
      } else {
        // An idle successful poll is also proof that the unary bridge is live.
        // The sync runner needs it to clear its syncing state after a drop.
        yield const <String, Object?>{'type': 'mobile/connected'};
      }
      await Future<void>.delayed(pollInterval);
    }
  }

  static int? _resumeCursor(String? lastEventId, String sessionId) {
    if (lastEventId == null || lastEventId.isEmpty) return null;
    final split = lastEventId.lastIndexOf(':');
    final id = split > 0 ? lastEventId.substring(0, split) : '';
    final seq = split > 0 ? int.tryParse(lastEventId.substring(split + 1)) : null;
    if (id != sessionId || seq == null || seq < 0) {
      throw const DshProtocolException('Invalid Last-Event-ID for this session');
    }
    return seq;
  }
}
