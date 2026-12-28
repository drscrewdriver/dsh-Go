import 'dart:async';

import 'package:dsh_client/dsh_client.dart';

import '../../l10n/l10n.dart';
import '../link_status.dart';
import 'byo_host_config.dart';

/// Logs in to the DSH Web at [baseUri] with its launch [token].
typedef ByoClientConnector = Future<DshClient> Function({
  required Uri baseUri,
  required String token,
  String? hostHeader,
});

Future<DshClient> _defaultByoConnector({required Uri baseUri, required String token, String? hostHeader}) =>
    DshClient.connect(baseUri: baseUri, token: token, hostHeader: hostHeader);

/// A LAN host: the app reaches the DSH Web the person exposed over HTTP(S)
/// (LAN, VPN, reverse proxy or tunnel) and logs in with its launch token.
/// Reachability is the user's job - no discovery, ICE or fallback.
///
/// The deployment's Host fence only accepts loopback, its bind address or
/// declared trusted hosts, so the client presents a loopback Host header (as
/// the SSH forward does) while connecting to the user-given address; that is
/// what lets a plain LAN forward or reverse proxy work.
class ByoHostLink implements HostLink {
  ByoHostLink({
    required ByoHostConfig config,
    required Future<String?> Function() loadToken,
    ByoClientConnector? connectClient,
    Stream<void>? kicks,
    Backoff? backoff,
  }) : _config = config,
       _loadToken = loadToken,
       _connectClient = connectClient ?? _defaultByoConnector,
       _backoff = backoff ?? Backoff() {
    _kickSub = kicks?.listen((_) => kick());
  }

  ByoHostConfig _config;
  final Future<String?> Function() _loadToken;
  final ByoClientConnector _connectClient;
  final Backoff _backoff;

  final _statuses = StreamController<HostLinkStatus>.broadcast(sync: true);
  final _clients = StreamController<DshClient>.broadcast();
  final _delay = InterruptibleDelay();
  StreamSubscription<void>? _kickSub;
  StreamSubscription<DshConnectionState>? _muxSub;
  HostLinkStatus _status = HostLinkStatus.idle;
  DshClient? _client;
  Future<DshClient>? _opening;
  bool _closed = false;
  String? _token;
  int _muxReconnects = 0;

  ByoHostConfig get config => _config;

  /// The token this link logged in with (in memory only), once read.
  String? get token => _token;

  /// The DSH Web address with the launch token, for the WebView / islands.
  /// Null until the token has been read from the secret store.
  Uri? get webUri {
    final token = _token;
    if (token == null || token.isEmpty) return null;
    final base = Uri.tryParse(_config.baseUrl);
    if (base == null) return null;
    return base.replace(path: '/', queryParameters: {'token': token});
  }

  /// A rename applies in place; a new address makes a new link.
  void updateConfig(ByoHostConfig next) {
    _config = _config.copyWith(name: next.name);
  }

  @override
  HostLinkStatus get status => _status;

  @override
  Stream<HostLinkStatus> get statuses => _statuses.stream;

  @override
  DshClient? get currentClient => _status.isConnected ? _client : null;

  @override
  Stream<DshClient> get clients => _clients.stream;

  void _emit(HostLinkStatus next) {
    if (_closed && next.phase != HostLinkPhase.idle) return;
    _status = next;
    if (!_statuses.isClosed) _statuses.add(next);
  }

  HostLinkStatus _connected() => HostLinkStatus(HostLinkPhase.connected, completed: HostLinkStep.values.toSet());

  @override
  Future<DshClient> open() {
    if (_closed) return Future.error(StateError('link closed'));
    final client = _client;
    if (client != null && _status.isConnected) return Future.value(client);
    return _opening ??= _run().whenComplete(() => _opening = null);
  }

  /// Connects, retrying with backoff while it stays retryable; throws a final
  /// [HostLinkError] otherwise.
  Future<DshClient> _run() async {
    _backoff.reset();
    _emit(const HostLinkStatus(HostLinkPhase.connecting, step: HostLinkStep.connect));
    var last = HostLinkError(HostLinkErrorKind.other, appL10n.commonConnectionFailed, retryable: true);
    while (!_closed) {
      try {
        return await _connectOnce();
      } on HostLinkError catch (e) {
        last = e;
      } catch (e) {
        last = HostLinkError(HostLinkErrorKind.unreachable, appL10n.remoteLanUnreachable, detail: '$e', retryable: true);
      }
      if (_closed || !last.retryable || _backoff.exhausted) break;
      final delay = _backoff.next();
      _emit(
        HostLinkStatus(
          HostLinkPhase.reconnecting,
          attempt: _backoff.attempt,
          error: last,
          nextRetryAt: DateTime.now().add(delay),
        ),
      );
      await _delay.wait(delay);
      if (!_closed) _emit(const HostLinkStatus(HostLinkPhase.connecting, step: HostLinkStep.connect));
    }
    if (_closed) throw StateError('link closed');
    _emit(HostLinkStatus(HostLinkPhase.failed, error: last));
    throw last;
  }

  Future<DshClient> _connectOnce() async {
    final base = Uri.tryParse(_config.baseUrl);
    if (base == null || (base.scheme != 'http' && base.scheme != 'https') || base.host.isEmpty) {
      throw HostLinkError(
        HostLinkErrorKind.other,
        appL10n.remoteLanAddressInvalid,
        detail: 'invalid address: ${_config.baseUrl}',
        retryable: false,
      );
    }
    final saved = (await _loadToken())?.trim();
    final token = saved == null || saved.isEmpty ? null : saved;
    _token = token;
    if (token == null) {
      throw HostLinkError(HostLinkErrorKind.authFailed, appL10n.remoteLanTokenRequired, retryable: false);
    }
    final DshClient client;
    try {
      client = await _connectClient(baseUri: base, token: token, hostHeader: _loopbackHostHeader(base));
    } on DshHttpException catch (e) {
      if (e.statusCode == 401 || e.statusCode == 403) {
        throw HostLinkError(
          HostLinkErrorKind.loginFailed,
          appL10n.remoteLanTokenRejected,
          detail: 'HTTP ${e.statusCode}: ${e.message}',
          retryable: false,
        );
      }
      throw HostLinkError(
        HostLinkErrorKind.unreachable,
        appL10n.remoteLanUnreachable,
        detail: 'HTTP ${e.statusCode}: ${e.message}',
        retryable: true,
      );
    } catch (e) {
      throw HostLinkError(HostLinkErrorKind.unreachable, appL10n.remoteLanUnreachable, detail: '$e', retryable: true);
    }
    if (_closed) {
      await client.close().catchError((_) {});
      throw StateError('link closed');
    }
    final previous = _client;
    _client = client;
    _muxReconnects = 0;
    _watchMux(client);
    _emit(_connected());
    if (previous != null) {
      unawaited(previous.close().catchError((_) {}));
      if (!_clients.isClosed) _clients.add(client);
    }
    return client;
  }

  /// The loopback authority the Host fence accepts. The desktop `dsh web`
  /// binds 127.0.0.1 and rejects a non-loopback Host; the client connects to
  /// the user's reachable address but presents this Host (like the SSH
  /// forward's `Host: 127.0.0.1:<remote port>`).
  static String _loopbackHostHeader(Uri base) => base.hasPort ? '127.0.0.1:${base.port}' : '127.0.0.1';

  void _watchMux(DshClient client) {
    unawaited(_muxSub?.cancel());
    _muxSub = client.mux.states.listen((state) {
      if (_closed || !identical(client, _client)) return;
      switch (state) {
        case DshConnectionState.connected:
          _muxReconnects = 0;
          if (!_status.isConnected) _emit(_connected());
        case DshConnectionState.reconnecting || DshConnectionState.connecting:
          if (_status.isConnected || _status.phase == HostLinkPhase.reconnecting) {
            _muxReconnects = _muxReconnects == 0 ? 1 : _muxReconnects;
            _emit(
              HostLinkStatus(
                HostLinkPhase.reconnecting,
                attempt: _muxReconnects,
                error: _status.error ??
                    HostLinkError(HostLinkErrorKind.unreachable, appL10n.remoteLanUnreachable, retryable: true),
              ),
            );
          }
        case DshConnectionState.unauthorized:
          _emit(
            HostLinkStatus(
              HostLinkPhase.failed,
              error: HostLinkError(HostLinkErrorKind.loginFailed, appL10n.remoteLanTokenRejected, retryable: false),
            ),
          );
        case DshConnectionState.closed:
          if (!_closed) {
            _emit(
              HostLinkStatus(
                HostLinkPhase.failed,
                error: HostLinkError(HostLinkErrorKind.unreachable, appL10n.remoteLanUnreachable, retryable: true),
              ),
            );
          }
        case DshConnectionState.idle:
          break;
      }
    });
  }

  @override
  void kick() {
    if (_closed) return;
    switch (_status.phase) {
      case HostLinkPhase.reconnecting:
        _backoff.reset();
        _delay.skip();
        final client = _client;
        if (client != null &&
            (client.mux.state == DshConnectionState.reconnecting ||
                client.mux.state == DshConnectionState.connecting)) {
          client.mux.reconnect();
        }
      case HostLinkPhase.failed:
        if (_status.error?.retryable ?? false) retry();
      case HostLinkPhase.idle:
        unawaited(open().then((_) {}, onError: (_) {}));
      case HostLinkPhase.connected || HostLinkPhase.connecting:
        break;
    }
  }

  @override
  void retry() {
    if (_closed) return;
    if (_status.phase == HostLinkPhase.reconnecting) {
      _backoff.reset();
      _delay.skip();
      final client = _client;
      if (client != null && client.mux.state == DshConnectionState.reconnecting) client.mux.reconnect();
      return;
    }
    if (_status.isBusy || _status.isConnected) return;
    unawaited(open().then((_) {}, onError: (_) {}));
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _emit(HostLinkStatus.idle);
    _closed = true;
    _delay.cancel();
    await _kickSub?.cancel();
    await _muxSub?.cancel();
    final client = _client;
    _client = null;
    if (client != null) await client.close().catchError((_) {});
    await _statuses.close();
    await _clients.close();
  }
}
