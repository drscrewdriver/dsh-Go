import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../secrets/secure_storage.dart';

const skydiveClientId = 'app_EMoamEEZ73f0CkXaXp7hrann';
const skydiveAuthorizeUrl = 'https://auth.openai.com/oauth/authorize';
const skydiveTokenUrl = 'https://auth.openai.com/oauth/token';
const skydiveCallbackPort = 1455;
const skydiveCallbackPath = '/auth/callback';
const skydiveRedirectUri = 'http://localhost:1455/auth/callback';
const skydiveScope = 'openid profile email offline_access';
const skydiveRefreshSkewSecs = 60;
const skydiveAuthStorageKey = 'dsh_skydive_auth_v1';

const _paidPlans = <String>{
  'plus',
  'pro',
  'promax',
  'pro_max',
  'pro-max',
  'team',
  'business',
  'enterprise',
  'edu',
};

const _openaiAuthClaimKey = 'https://api.openai.com/auth';

/// Returns true if [planType] is in the paid ChatGPT plan allowlist for Skydive.
bool isPaidSkydivePlan(String? planType) {
  if (planType == null) return false;
  return _paidPlans.contains(planType.trim().toLowerCase());
}

/// RFC 3986 percent-encoding: unreserved bytes stay literal, space becomes `%20`,
/// and all other UTF-8 bytes use uppercase `%XX`.
String rfc3986Encode(String input) {
  final bytes = utf8.encode(input);
  final out = StringBuffer();
  for (final b in bytes) {
    final isUnreserved =
        (b >= 0x41 && b <= 0x5A) || // A-Z
        (b >= 0x61 && b <= 0x7A) || // a-z
        (b >= 0x30 && b <= 0x39) || // 0-9
        b == 0x2D || // -
        b == 0x2E || // .
        b == 0x5F || // _
        b == 0x7E; // ~
    if (isUnreserved) {
      out.writeCharCode(b);
    } else {
      out
        ..write('%')
        ..write(b.toRadixString(16).toUpperCase().padLeft(2, '0'));
    }
  }
  return out.toString();
}

/// Computes RFC 7636 S256 code challenge from an ASCII [codeVerifier].
String computeSkydiveCodeChallenge(String codeVerifier) {
  final digest = sha256.convert(ascii.encode(codeVerifier));
  return base64UrlEncode(digest.bytes).replaceAll('=', '');
}

/// Builds the exact 8-parameter OpenAI OAuth authorize URL.
String buildSkydiveAuthorizeUrl({
  required String codeChallenge,
  required String state,
}) {
  final params = <(String, String)>[
    ('response_type', 'code'),
    ('client_id', skydiveClientId),
    ('redirect_uri', skydiveRedirectUri),
    ('scope', skydiveScope),
    ('code_challenge', codeChallenge),
    ('code_challenge_method', 'S256'),
    ('id_token_add_issuer', 'true'),
    ('state', state),
  ];
  final query = params.map((entry) => '${rfc3986Encode(entry.$1)}=${rfc3986Encode(entry.$2)}').join('&');
  return '$skydiveAuthorizeUrl?$query';
}

class SkydiveAuthException implements Exception {
  const SkydiveAuthException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'SkydiveAuthException($code: $message)';
}

class SkydivePkceSession {
  const SkydivePkceSession({
    required this.codeVerifier,
    required this.codeChallenge,
    required this.state,
    required this.authorizeUrl,
  });

  final String codeVerifier;
  final String codeChallenge;
  final String state;
  final String authorizeUrl;

  /// Never expose [codeVerifier] in logs or diagnostics.
  @override
  String toString() => 'SkydivePkceSession(state: [redacted], challengeLen: ${codeChallenge.length})';
}

/// Generates a fresh PKCE S256 session (32-byte verifier -> 43 chars, 16-byte hex state).
SkydivePkceSession generateSkydivePkceSession({Random? random}) {
  final rng = random ?? Random.secure();
  final verifierBytes = List<int>.generate(32, (_) => rng.nextInt(256), growable: false);
  final codeVerifier = base64UrlEncode(verifierBytes).replaceAll('=', '');
  final codeChallenge = computeSkydiveCodeChallenge(codeVerifier);
  final stateBytes = List<int>.generate(16, (_) => rng.nextInt(256), growable: false);
  final state = stateBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  final authorizeUrl = buildSkydiveAuthorizeUrl(codeChallenge: codeChallenge, state: state);
  return SkydivePkceSession(
    codeVerifier: codeVerifier,
    codeChallenge: codeChallenge,
    state: state,
    authorizeUrl: authorizeUrl,
  );
}

class SkydiveCallbackResult {
  const SkydiveCallbackResult({required this.code, required this.state});

  final String code;
  final String state;

  @override
  String toString() => 'SkydiveCallbackResult(code: [redacted], state: [redacted])';
}

/// Parses a manually pasted callback URL or query fragment against [expectedState].
///
/// Accepts:
/// - Full URL: `http://localhost:1455/auth/callback?code=...&state=...`
/// - Host+path: `localhost:1455/auth/callback?code=...&state=...`
/// - Path+query: `/auth/callback?code=...&state=...`
/// - Leading `?`: `?code=...&state=...`
/// - Bare query: `code=...&state=...`
///
/// Rejects embedded whitespace, paths other than `/auth/callback`, OAuth errors,
/// missing `code`/`state`, and state mismatches.
SkydiveCallbackResult parseSkydiveCallbackInput(
  String input, {
  required String expectedState,
}) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) {
    throw const SkydiveAuthException('empty_callback', '回调内容为空');
  }
  if (RegExp(r'\s').hasMatch(trimmed)) {
    throw const SkydiveAuthException('invalid_callback', '回调链接不能包含空白字符');
  }

  final hashIndex = trimmed.indexOf('#');
  final withoutFragment = hashIndex >= 0 ? trimmed.substring(0, hashIndex) : trimmed;
  if (withoutFragment.isEmpty) {
    throw const SkydiveAuthException('empty_callback', '回调内容为空');
  }

  final String rawQuery;
  if (withoutFragment.startsWith('?')) {
    rawQuery = withoutFragment.substring(1);
  } else if (withoutFragment.startsWith('/')) {
    final q = withoutFragment.indexOf('?');
    final path = q >= 0 ? withoutFragment.substring(0, q) : withoutFragment;
    if (path != skydiveCallbackPath) {
      throw const SkydiveAuthException('invalid_path', '回调路径必须为 /auth/callback');
    }
    rawQuery = q >= 0 ? withoutFragment.substring(q + 1) : '';
  } else if (withoutFragment.contains('://')) {
    final uri = Uri.tryParse(withoutFragment);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw const SkydiveAuthException('invalid_callback', '无法解析回调链接');
    }
    if (uri.path != skydiveCallbackPath) {
      throw const SkydiveAuthException('invalid_path', '回调路径必须为 /auth/callback');
    }
    rawQuery = uri.query;
  } else {
    final q = withoutFragment.indexOf('?');
    final beforeQuery = q >= 0 ? withoutFragment.substring(0, q) : withoutFragment;
    if (beforeQuery.contains('/')) {
      // Host + path without scheme, e.g. localhost:1455/auth/callback?...
      final uri = Uri.tryParse('http://$withoutFragment');
      if (uri == null || uri.host.isEmpty || uri.path != skydiveCallbackPath) {
        throw const SkydiveAuthException('invalid_path', '回调路径必须为 /auth/callback');
      }
      rawQuery = uri.query;
    } else if (q >= 0) {
      // Something like `localhost:1455?code=...` has empty path != /auth/callback.
      throw const SkydiveAuthException('invalid_path', '回调路径必须为 /auth/callback');
    } else if (withoutFragment.contains('=')) {
      rawQuery = withoutFragment;
    } else {
      throw const SkydiveAuthException('invalid_callback', '无法识别的回调内容');
    }
  }

  return parseSkydiveCallbackQuery(rawQuery, expectedState: expectedState);
}

/// Parses an `application/x-www-form-urlencoded` callback query string.
SkydiveCallbackResult parseSkydiveCallbackQuery(
  String rawQuery, {
  required String expectedState,
}) {
  final values = <String, String>{};
  for (final pair in rawQuery.split('&')) {
    if (pair.isEmpty) continue;
    final eq = pair.indexOf('=');
    final rawKey = eq >= 0 ? pair.substring(0, eq) : pair;
    final rawVal = eq >= 0 ? pair.substring(eq + 1) : '';
    try {
      final key = Uri.decodeQueryComponent(rawKey);
      final val = Uri.decodeQueryComponent(rawVal);
      values[key] = val;
    } on ArgumentError {
      throw const SkydiveAuthException('invalid_callback', '回调参数编码无效');
    } on FormatException {
      throw const SkydiveAuthException('invalid_callback', '回调参数编码无效');
    }
  }

  final error = values['error']?.trim() ?? '';
  if (error.isNotEmpty) {
    final description = values['error_description']?.trim() ?? '';
    final detail = description.isNotEmpty ? '$error: $description' : error;
    throw SkydiveAuthException('oauth_error', detail);
  }

  final code = values['code']?.trim() ?? '';
  if (code.isEmpty) {
    throw const SkydiveAuthException('missing_code', '回调缺少授权码 code');
  }

  final state = values['state']?.trim() ?? '';
  if (state.isEmpty || state != expectedState) {
    throw const SkydiveAuthException('state_mismatch', '回调 state 校验失败，请重新发起登录');
  }

  return SkydiveCallbackResult(code: code, state: state);
}

class SkydiveJwtClaims {
  const SkydiveJwtClaims({
    this.accountId,
    this.planType,
    this.exp,
    this.email,
  });

  final String? accountId;
  final String? planType;
  final int? exp;
  final String? email;
}

/// Decodes the payload segment (index 1) of a JWT without signature verification.
/// Tolerates missing or present Base64URL `=` padding.
SkydiveJwtClaims? decodeSkydiveJwtClaims(String jwt) {
  final parts = jwt.split('.');
  if (parts.length < 2 || parts[1].isEmpty) return null;
  try {
    final normalized = base64Url.normalize(parts[1]);
    final decoded = utf8.decode(base64Url.decode(normalized));
    final raw = jsonDecode(decoded);
    if (raw is! Map) return null;

    String? nonEmptyString(Object? v) {
      if (v is! String) return null;
      final s = v.trim();
      return s.isEmpty ? null : s;
    }

    final authSection = raw[_openaiAuthClaimKey];
    String? accountId;
    String? planType;
    if (authSection is Map) {
      accountId = nonEmptyString(authSection['chatgpt_account_id']);
      planType = nonEmptyString(authSection['chatgpt_plan_type']);
    }
    final expRaw = raw['exp'];
    final exp = expRaw is num && expRaw.toInt() > 0 ? expRaw.toInt() : null;
    final email = nonEmptyString(raw['email']);

    return SkydiveJwtClaims(
      accountId: accountId,
      planType: planType,
      exp: exp,
      email: email,
    );
  } on Object {
    return null;
  }
}

class SkydiveCredentials {
  const SkydiveCredentials({
    required this.accessToken,
    required this.accountId,
    required this.expiresAt,
    this.refreshToken,
    this.idToken,
    this.planType,
    this.email,
  });

  final String accessToken;
  final String? refreshToken;
  final String? idToken;
  final String accountId;
  final String? planType;
  final String? email;

  /// Unix timestamp in seconds.
  final int expiresAt;

  bool get isPaidPlan => isPaidSkydivePlan(planType);

  String get planLabel {
    final plan = planType?.trim();
    if (plan == null || plan.isEmpty) return '未知套餐';
    return plan;
  }

  DateTime? get expiresAtDateTime =>
      expiresAt > 0 ? DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000, isUtc: true).toLocal() : null;

  bool isExpired({int? nowUnixSecs}) {
    final now = nowUnixSecs ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return expiresAt > 0 && now >= expiresAt - skydiveRefreshSkewSecs;
  }

  /// Merges a token endpoint JSON response with JWT claims and optional [previous] credentials.
  factory SkydiveCredentials.fromTokenResponse(
    Map<String, Object?> response, {
    SkydiveCredentials? previous,
    int? nowUnixSecs,
  }) {
    String? nonEmptyString(Object? v) {
      if (v is! String) return null;
      final s = v.trim();
      return s.isEmpty ? null : s;
    }

    final accessToken = nonEmptyString(response['access_token']);
    if (accessToken == null) {
      throw const SkydiveAuthException('missing_access_token', '令牌响应缺少 access_token');
    }
    final idToken = nonEmptyString(response['id_token']);
    final refreshToken = nonEmptyString(response['refresh_token']) ?? previous?.refreshToken;

    final accessClaims = decodeSkydiveJwtClaims(accessToken);
    final idClaims = idToken == null ? null : decodeSkydiveJwtClaims(idToken);

    final accountId = accessClaims?.accountId ?? idClaims?.accountId ?? previous?.accountId;
    if (accountId == null || accountId.isEmpty) {
      throw const SkydiveAuthException('missing_account_id', '无法从令牌解析 ChatGPT 账号标识');
    }

    final planType = accessClaims?.planType ?? idClaims?.planType ?? previous?.planType;
    // Email prefers id_token -> access_token -> previous.
    final email = idClaims?.email ?? accessClaims?.email ?? previous?.email;

    final now = nowUnixSecs ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final expiresInRaw = response['expires_in'];
    final expiresIn = expiresInRaw is num && expiresInRaw.toInt() > 0 ? expiresInRaw.toInt() : null;
    final expiresAt = expiresIn != null
        ? now + expiresIn
        : (accessClaims?.exp ?? idClaims?.exp ?? (now + 3600));

    return SkydiveCredentials(
      accessToken: accessToken,
      refreshToken: refreshToken,
      idToken: idToken ?? previous?.idToken,
      accountId: accountId,
      planType: planType,
      email: email,
      expiresAt: expiresAt,
    );
  }

  Map<String, Object?> toJson() => {
    'accessToken': accessToken,
    if (refreshToken != null) 'refreshToken': refreshToken,
    if (idToken != null) 'idToken': idToken,
    'accountId': accountId,
    if (planType != null) 'planType': planType,
    if (email != null) 'email': email,
    'expiresAt': expiresAt,
  };

  static SkydiveCredentials? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final accessToken = raw['accessToken'];
    final accountId = raw['accountId'];
    final expiresAt = raw['expiresAt'];
    if (accessToken is! String || accessToken.isEmpty || accountId is! String || accountId.isEmpty) {
      return null;
    }
    return SkydiveCredentials(
      accessToken: accessToken,
      refreshToken: raw['refreshToken'] is String ? raw['refreshToken'] as String : null,
      idToken: raw['idToken'] is String ? raw['idToken'] as String : null,
      accountId: accountId,
      planType: raw['planType'] is String ? raw['planType'] as String : null,
      email: raw['email'] is String ? raw['email'] as String : null,
      expiresAt: expiresAt is num ? expiresAt.toInt() : 0,
    );
  }

  /// Strictly redacts all tokens so logs/stacktraces never leak credentials.
  @override
  String toString() =>
      'SkydiveCredentials(accountId: $accountId, planType: $planType, email: $email, expiresAt: $expiresAt, hasRefresh: ${refreshToken != null})';
}

/// Storage abstraction for encrypted Skydive OAuth credentials.
abstract class SkydiveCredentialStore {
  Future<SkydiveCredentials?> read();
  Future<void> write(SkydiveCredentials credentials);
  Future<void> clear();
}

class SecureSkydiveCredentialStore implements SkydiveCredentialStore {
  SecureSkydiveCredentialStore([FlutterSecureStorage? storage]) : _storage = AppSecureStorage(storage);

  final AppSecureStorage _storage;

  @override
  Future<SkydiveCredentials?> read() async {
    try {
      final raw = await _storage.read(key: skydiveAuthStorageKey);
      if (raw == null || raw.isEmpty) return null;
      return SkydiveCredentials.fromJson(jsonDecode(raw));
    } on Object {
      return null;
    }
  }

  @override
  Future<void> write(SkydiveCredentials credentials) async {
    await _storage.write(key: skydiveAuthStorageKey, value: jsonEncode(credentials.toJson()));
  }

  @override
  Future<void> clear() async {
    await _storage.delete(key: skydiveAuthStorageKey);
  }
}

/// Loopback HTTP server listening on `127.0.0.1:1455` for `/auth/callback`.
class SkydiveCallbackServer {
  SkydiveCallbackServer._(this._server, this._completer);

  final HttpServer _server;
  final Completer<SkydiveCallbackResult> _completer;
  bool _closed = false;

  int get port => _server.port;

  Future<SkydiveCallbackResult> get future => _completer.future;

  static Future<SkydiveCallbackServer> start({
    required String expectedState,
    int port = skydiveCallbackPort,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port, shared: true);
    final completer = Completer<SkydiveCallbackResult>();
    final instance = SkydiveCallbackServer._(server, completer);
    unawaited(instance._serve(expectedState));
    return instance;
  }

  Future<void> _serve(String expectedState) async {
    try {
      await for (final request in _server) {
        final path = request.uri.path;
        if (path == '/favicon.ico') {
          request.response.statusCode = HttpStatus.noContent;
          await request.response.close();
          continue;
        }
        if (request.method != 'GET' || path != skydiveCallbackPath) {
          request.response
            ..statusCode = HttpStatus.notFound
            ..headers.contentType = ContentType.text
            ..write('Not Found');
          await request.response.close();
          continue;
        }
        try {
          final result = parseSkydiveCallbackQuery(request.uri.query, expectedState: expectedState);
          await _writeHtml(
            request.response,
            HttpStatus.ok,
            title: '登录成功',
            heading: 'ChatGPT 授权已完成',
            body: '你现在可以关闭此页面，返回 dsh-Go 继续使用 Skydive 实验通道。',
          );
          if (!_completer.isCompleted) {
            _completer.complete(result);
          }
          unawaited(close());
          return;
        } on SkydiveAuthException catch (e) {
          await _writeHtml(
            request.response,
            HttpStatus.badRequest,
            title: '登录未完成',
            heading: '授权校验失败',
            body: e.message,
          );
          if (e.code == 'oauth_error' && !_completer.isCompleted) {
            _completer.completeError(e);
            unawaited(close());
            return;
          }
        }
      }
    } on Object {
      // Server closed while listening.
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _server.close(force: true);
    } on Object {
      // Ignore close races.
    }
    if (!_completer.isCompleted) {
      _completer.completeError(const SkydiveAuthException('cancelled', '本地回调监听已关闭'));
    }
  }

  static Future<void> _writeHtml(
    HttpResponse response,
    int statusCode, {
    required String title,
    required String heading,
    required String body,
  }) async {
    final safeTitle = const HtmlEscape().convert(title);
    final safeHeading = const HtmlEscape().convert(heading);
    final safeBody = const HtmlEscape().convert(body);
    response
      ..statusCode = statusCode
      ..headers.contentType = ContentType('text', 'html', charset: 'utf-8')
      ..write(
        '<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        '<title>$safeTitle</title>'
        '<style>body{font-family:system-ui,-apple-system,sans-serif;max-width:440px;'
        'margin:14vh auto;padding:0 20px;line-height:1.6;color:#1f2328}'
        'h1{font-size:20px;margin-bottom:8px}p{color:#57606a}</style></head>'
        '<body><h1>$safeHeading</h1><p>$safeBody</p></body></html>',
      );
    await response.close();
  }
}

class SkydiveLoginHandle {
  const SkydiveLoginHandle({
    required this.session,
    required this.browserLaunched,
    this.server,
    this.serverError,
  });

  final SkydivePkceSession session;
  final bool browserLaunched;
  final SkydiveCallbackServer? server;
  final String? serverError;
}

class SkydiveAuthService {
  SkydiveAuthService({
    SkydiveCredentialStore? store,
    http.Client Function()? clientFactory,
    int Function()? nowUnixSecs,
    Future<bool> Function(Uri uri)? launchBrowser,
    this.tokenUrl = skydiveTokenUrl,
    this.callbackPort = skydiveCallbackPort,
  }) : _store = store ?? SecureSkydiveCredentialStore(),
       _clientFactory = clientFactory ?? http.Client.new,
       _nowUnixSecs = nowUnixSecs ?? (() => DateTime.now().millisecondsSinceEpoch ~/ 1000),
       _launchBrowser = launchBrowser ?? ((uri) => launchUrl(uri, mode: LaunchMode.externalApplication));

  final SkydiveCredentialStore _store;
  final http.Client Function() _clientFactory;
  final int Function() _nowUnixSecs;
  final Future<bool> Function(Uri uri) _launchBrowser;
  final String tokenUrl;
  final int callbackPort;

  Future<SkydiveCredentials?>? _refreshInFlight;

  Future<SkydiveCredentials?> loadStoredCredentials() => _store.read();

  Future<void> logout() => _store.clear();

  /// Starts a PKCE login session, binds `127.0.0.1:1455` if available, and opens the external browser.
  Future<SkydiveLoginHandle> startBrowserLogin({Random? random}) async {
    final session = generateSkydivePkceSession(random: random);
    SkydiveCallbackServer? server;
    String? serverError;
    try {
      server = await SkydiveCallbackServer.start(expectedState: session.state, port: callbackPort);
    } on Object catch (e) {
      serverError = '本地回调端口 $callbackPort 监听失败（${e.runtimeType}），仍可手动粘贴回调链接';
    }
    var launched = false;
    try {
      launched = await _launchBrowser(Uri.parse(session.authorizeUrl));
    } on Object {
      launched = false;
    }
    return SkydiveLoginHandle(
      session: session,
      browserLaunched: launched,
      server: server,
      serverError: serverError,
    );
  }

  /// Completes login from a pasted callback URL or query string.
  Future<SkydiveCredentials> completeWithCallbackInput(
    String input, {
    required SkydivePkceSession session,
  }) async {
    final callback = parseSkydiveCallbackInput(input, expectedState: session.state);
    return exchangeCode(code: callback.code, codeVerifier: session.codeVerifier);
  }

  /// Exchanges an authorization code for OAuth tokens via `application/x-www-form-urlencoded`.
  Future<SkydiveCredentials> exchangeCode({
    required String code,
    required String codeVerifier,
  }) async {
    final payload = await _postForm({
      'grant_type': 'authorization_code',
      'client_id': skydiveClientId,
      'code': code,
      'redirect_uri': skydiveRedirectUri,
      'code_verifier': codeVerifier,
    });
    final creds = SkydiveCredentials.fromTokenResponse(payload, nowUnixSecs: _nowUnixSecs());
    await _store.write(creds);
    return creds;
  }

  /// Refreshes [current] credentials via `application/x-www-form-urlencoded`.
  Future<SkydiveCredentials> refreshCredentials(SkydiveCredentials current) async {
    final refreshToken = current.refreshToken?.trim() ?? '';
    if (refreshToken.isEmpty) {
      throw const SkydiveAuthException('missing_refresh_token', '缺少 refresh_token，请重新登录');
    }
    final payload = await _postForm({
      'grant_type': 'refresh_token',
      'client_id': skydiveClientId,
      'refresh_token': refreshToken,
    });
    final refreshed = SkydiveCredentials.fromTokenResponse(
      payload,
      previous: current,
      nowUnixSecs: _nowUnixSecs(),
    );
    await _store.write(refreshed);
    return refreshed;
  }

  /// Loads credentials and refreshes automatically if within [skydiveRefreshSkewSecs] of expiry.
  Future<SkydiveCredentials?> ensureFreshCredentials() async {
    final existing = await _store.read();
    if (existing == null) return null;
    if (!existing.isExpired(nowUnixSecs: _nowUnixSecs())) return existing;

    final inFlight = _refreshInFlight;
    if (inFlight != null) return inFlight;

    final task = _runRefresh(existing);
    _refreshInFlight = task;
    try {
      return await task;
    } finally {
      if (identical(_refreshInFlight, task)) _refreshInFlight = null;
    }
  }

  Future<SkydiveCredentials?> _runRefresh(SkydiveCredentials existing) async {
    return refreshCredentials(existing);
  }

  Future<Map<String, Object?>> _postForm(Map<String, String> fields) async {
    final body = fields.entries
        .map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    final client = _clientFactory();
    try {
      final response = await client
          .post(
            Uri.parse(tokenUrl),
            headers: const {'Content-Type': 'application/x-www-form-urlencoded', 'Accept': 'application/json'},
            body: body,
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final summary = _extractSafeErrorSummary(response.body, response.statusCode);
        throw SkydiveAuthException('token_http_${response.statusCode}', summary);
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        throw const SkydiveAuthException('invalid_token_response', '令牌服务返回了无效 JSON');
      }
      return decoded.cast<String, Object?>();
    } on SkydiveAuthException {
      rethrow;
    } on TimeoutException {
      throw const SkydiveAuthException('token_timeout', '令牌请求超时，请检查网络连接');
    } on FormatException {
      throw const SkydiveAuthException('invalid_token_response', '令牌响应解析失败');
    } on Object catch (e) {
      throw SkydiveAuthException('token_network_error', '令牌请求失败：${e.runtimeType}');
    } finally {
      client.close();
    }
  }

  static String _extractSafeErrorSummary(String body, int statusCode) {
    try {
      final parsed = jsonDecode(body);
      if (parsed is Map) {
        final err = parsed['error'];
        final desc = parsed['error_description'];
        if (err is String && err.isNotEmpty) {
          if (desc is String && desc.isNotEmpty) return 'HTTP $statusCode ($err: $desc)';
          return 'HTTP $statusCode ($err)';
        }
        if (err is Map) {
          final msg = err['message'];
          if (msg is String && msg.isNotEmpty) return 'HTTP $statusCode ($msg)';
        }
      }
    } on Object {
      // Ignore non-JSON error bodies.
    }
    return '令牌接口返回 HTTP $statusCode';
  }
}
