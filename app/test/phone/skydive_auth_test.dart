import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dsh_app/phone/skydive/skydive_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _FixedRandom implements Random {
  _FixedRandom(this._bytes);

  final List<int> _bytes;
  var _cursor = 0;

  @override
  int nextInt(int max) => _bytes[_cursor++ % _bytes.length] % max;

  @override
  bool nextBool() => nextInt(2) == 1;

  @override
  double nextDouble() => nextInt(1000) / 1000.0;
}

class _MemoryStore implements SkydiveCredentialStore {
  SkydiveCredentials? current;

  @override
  Future<SkydiveCredentials?> read() async => current;

  @override
  Future<void> write(SkydiveCredentials credentials) async {
    current = credentials;
  }

  @override
  Future<void> clear() async {
    current = null;
  }
}

String _makeJwt(Map<String, Object?> payload, {bool pad = false}) {
  String encode(Map<String, Object?> part) {
    final encoded = base64UrlEncode(utf8.encode(jsonEncode(part)));
    return pad ? encoded : encoded.replaceAll('=', '');
  }

  return '${encode({'alg': 'RS256', 'typ': 'JWT'})}.${encode(payload)}.signature';
}

void main() {
  group('PKCE S256 & Authorize URL', () {
    test('RFC 7636 Appendix B S256 test vector matches exactly', () {
      const verifier = 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk';
      expect(computeSkydiveCodeChallenge(verifier), 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM');
    });

    test('generateSkydivePkceSession produces 43-char unpadded verifier, S256 challenge and 32-hex state', () {
      final bytes = List<int>.generate(48, (i) => i);
      final session = generateSkydivePkceSession(random: _FixedRandom(bytes));

      expect(session.codeVerifier.length, 43);
      expect(session.codeVerifier.contains('='), isFalse);
      expect(session.codeChallenge, computeSkydiveCodeChallenge(session.codeVerifier));
      expect(session.state, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(session.toString(), isNot(contains(session.codeVerifier)));
    });

    test('authorize URL contains exact 8 RFC-3986 encoded query parameters in order', () {
      final url = buildSkydiveAuthorizeUrl(
        codeChallenge: 'chal_123-ABC',
        state: '0123456789abcdef0123456789abcdef',
      );
      final parts = url.split('?');
      expect(parts.length, 2);
      expect(parts[0], 'https://auth.openai.com/oauth/authorize');

      final rawPairs = parts[1].split('&');
      expect(rawPairs, [
        'response_type=code',
        'client_id=app_EMoamEEZ73f0CkXaXp7hrann',
        'redirect_uri=http%3A%2F%2Flocalhost%3A1455%2Fauth%2Fcallback',
        'scope=openid%20profile%20email%20offline_access',
        'code_challenge=chal_123-ABC',
        'code_challenge_method=S256',
        'id_token_add_issuer=true',
        'state=0123456789abcdef0123456789abcdef',
      ]);
      // Must NOT contain extra parameters or '+' for space.
      expect(parts[1], isNot(contains('+')));
      expect(parts[1], isNot(contains('id_token_add_organizations')));
      expect(parts[1], isNot(contains('codex_cli_simplified_flow')));
    });
  });

  group('Callback URL parsing & local loopback server', () {
    const state = 'abcdef0123456789abcdef0123456789';

    test('accepts all 5 valid manual callback formats and strips fragments', () {
      final cases = <String>[
        'http://localhost:1455/auth/callback?code=c1&state=$state',
        'http://localhost:1455/auth/callback?code=c1&state=$state#section',
        'localhost:1455/auth/callback?code=c1&state=$state',
        '/auth/callback?code=c1&state=$state',
        '?code=c1&state=$state',
        'code=c1&state=$state',
        '  code=c1&state=$state\n',
      ];
      for (final input in cases) {
        final parsed = parseSkydiveCallbackInput(input, expectedState: state);
        expect(parsed.code, 'c1', reason: 'failed on $input');
        expect(parsed.state, state, reason: 'failed on $input');
      }
    });

    test('decodes application/x-www-form-urlencoded values including + and %XX', () {
      final parsed = parseSkydiveCallbackInput(
        'code=abc+def%2F123&state=$state',
        expectedState: state,
      );
      expect(parsed.code, 'abc def/123');
    });

    test('rejects invalid paths, whitespace, state mismatch, missing code and OAuth errors', () {
      final badCases = <({String input, String code})>[
        (input: '', code: 'empty_callback'),
        (input: 'http://localhost:1455/auth/callback?code=a b&state=$state', code: 'invalid_callback'),
        (input: 'http://localhost:1455/auth/callback/extra?code=c1&state=$state', code: 'invalid_path'),
        (input: 'http://localhost:1455/other?code=c1&state=$state', code: 'invalid_path'),
        (input: 'localhost:1455/wrong?code=c1&state=$state', code: 'invalid_path'),
        (input: 'localhost:1455?code=c1&state=$state', code: 'invalid_path'),
        (input: '/auth/callback/extra?code=c1&state=$state', code: 'invalid_path'),
        (input: '/auth/callback?state=$state', code: 'missing_code'),
        (input: '/auth/callback?code=c1&state=wrong', code: 'state_mismatch'),
        (input: '/auth/callback?code=c1', code: 'state_mismatch'),
        (input: '/auth/callback?error=access_denied&error_description=user+cancelled', code: 'oauth_error'),
      ];
      for (final testCase in badCases) {
        expect(
          () => parseSkydiveCallbackInput(testCase.input, expectedState: state),
          throwsA(isA<SkydiveAuthException>().having((e) => e.code, 'code', testCase.code)),
          reason: 'input=${testCase.input}',
        );
      }
    });

    test('local HTTP server serves 204 favicon, 404 subpaths, 400 bad state and 200 valid callback', () async {
      final server = await SkydiveCallbackServer.start(expectedState: state, port: 0);
      addTearDown(server.close);
      final client = HttpClient();
      addTearDown(client.close);

      Future<int> getStatus(String path) async {
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:${server.port}$path'));
        final resp = await req.close();
        await resp.drain<void>();
        return resp.statusCode;
      }

      expect(await getStatus('/favicon.ico'), HttpStatus.noContent);
      expect(await getStatus('/auth/callback/extra?code=c&state=$state'), HttpStatus.notFound);
      expect(await getStatus('/other'), HttpStatus.notFound);
      expect(await getStatus('/auth/callback?code=c&state=wrong'), HttpStatus.badRequest);
      expect(await getStatus('/auth/callback?code=good_code&state=$state'), HttpStatus.ok);

      final result = await server.future;
      expect(result.code, 'good_code');
      expect(result.state, state);
    });
  });

  group('JWT claims, merge precedence & paid plans', () {
    test('decodes padded and unpadded Base64URL JWT payloads', () {
      final payload = {
        'https://api.openai.com/auth': {
          'chatgpt_account_id': 'acct_123',
          'chatgpt_plan_type': 'pro',
        },
        'exp': 1800000000,
        'email': 'alice@example.com',
      };
      for (final padded in [false, true]) {
        final claims = decodeSkydiveJwtClaims(_makeJwt(payload, pad: padded));
        expect(claims, isNotNull);
        expect(claims!.accountId, 'acct_123');
        expect(claims.planType, 'pro');
        expect(claims.exp, 1800000000);
        expect(claims.email, 'alice@example.com');
      }
    });

    test('follows exact merge precedence: email prefers id_token, account/plan prefer access_token', () {
      final accessJwt = _makeJwt({
        'https://api.openai.com/auth': {
          'chatgpt_account_id': 'acct_from_access',
          'chatgpt_plan_type': 'plus',
        },
        'exp': 2000,
        'email': 'access@example.com',
      });
      final idJwt = _makeJwt({
        'https://api.openai.com/auth': {
          'chatgpt_account_id': 'acct_from_id',
          'chatgpt_plan_type': 'free',
        },
        'exp': 3000,
        'email': 'id@example.com',
      });
      const prev = SkydiveCredentials(
        accessToken: 'old_access',
        refreshToken: 'prev_refresh',
        accountId: 'acct_prev',
        planType: 'team',
        email: 'prev@example.com',
        expiresAt: 1500,
      );

      final merged = SkydiveCredentials.fromTokenResponse(
        {
          'access_token': accessJwt,
          'id_token': idJwt,
        },
        previous: prev,
        nowUnixSecs: 1000,
      );
      expect(merged.accountId, 'acct_from_access');
      expect(merged.planType, 'plus');
      expect(merged.email, 'id@example.com');
      expect(merged.expiresAt, 2000); // falls back to access_token.exp when expires_in omitted
      expect(merged.refreshToken, 'prev_refresh');

      // When expires_in is present, now + expires_in wins over JWT exp.
      final withExpiresIn = SkydiveCredentials.fromTokenResponse(
        {
          'access_token': accessJwt,
          'id_token': idJwt,
          'expires_in': 7200,
          'refresh_token': 'new_refresh',
        },
        previous: prev,
        nowUnixSecs: 1000,
      );
      expect(withExpiresIn.expiresAt, 8200);
      expect(withExpiresIn.refreshToken, 'new_refresh');

      // Falls back to id_token -> previous when access_token lacks claims.
      final bareAccessJwt = _makeJwt({'sub': 'u1'});
      final idOnly = SkydiveCredentials.fromTokenResponse(
        {'access_token': bareAccessJwt, 'id_token': idJwt},
        nowUnixSecs: 1000,
      );
      expect(idOnly.accountId, 'acct_from_id');
      expect(idOnly.planType, 'free');
      expect(idOnly.expiresAt, 3000);
      expect(idOnly.email, 'id@example.com');

      // Missing account_id across all sources throws.
      expect(
        () => SkydiveCredentials.fromTokenResponse({'access_token': bareAccessJwt}, nowUnixSecs: 1000),
        throwsA(isA<SkydiveAuthException>().having((e) => e.code, 'code', 'missing_account_id')),
      );
    });

    test('paid plan allowlist matches exact 9 plans case-insensitively and rejects free/null', () {
      for (final plan in [
        'plus',
        'Pro',
        ' promax ',
        'pro_max',
        'PRO-MAX',
        'team',
        'Business',
        'enterprise',
        'edu',
      ]) {
        expect(isPaidSkydivePlan(plan), isTrue, reason: plan);
      }
      for (final plan in [null, '', '  ', 'free', 'starter', 'trial']) {
        expect(isPaidSkydivePlan(plan), isFalse, reason: '$plan');
      }
    });

    test('credentials toString never exposes accessToken or refreshToken', () {
      const creds = SkydiveCredentials(
        accessToken: 'secret-access-token-value',
        refreshToken: 'secret-refresh-token-value',
        idToken: 'secret-id-token-value',
        accountId: 'acct_1',
        planType: 'plus',
        email: 'u@example.com',
        expiresAt: 9999999999,
      );
      final text = creds.toString();
      expect(text, isNot(contains('secret-access-token-value')));
      expect(text, isNot(contains('secret-refresh-token-value')));
      expect(text, isNot(contains('secret-id-token-value')));
    });
  });

  group('Token exchange & auto-refresh', () {
    test('exchanges code and refreshes using application/x-www-form-urlencoded', () async {
      final requests = <http.Request>[];
      final store = _MemoryStore();
      var now = 1000;

      final access1 = _makeJwt({
        'https://api.openai.com/auth': {'chatgpt_account_id': 'acct_1', 'chatgpt_plan_type': 'plus'},
        'exp': 1100,
      });
      final id1 = _makeJwt({'email': 'tester@example.com'});
      final access2 = _makeJwt({
        'https://api.openai.com/auth': {'chatgpt_account_id': 'acct_1', 'chatgpt_plan_type': 'pro'},
        'exp': 5000,
      });

      final service = SkydiveAuthService(
        store: store,
        nowUnixSecs: () => now,
        clientFactory: () => MockClient((req) async {
          requests.add(req);
          final form = Uri.splitQueryString(req.body);
          if (form['grant_type'] == 'authorization_code') {
            return http.Response(
              jsonEncode({
                'access_token': access1,
                'refresh_token': 'ref_1',
                'id_token': id1,
                'expires_in': 100,
              }),
              200,
            );
          }
          if (form['grant_type'] == 'refresh_token') {
            return http.Response(
              jsonEncode({
                'access_token': access2,
                'expires_in': 3600,
              }),
              200,
            );
          }
          return http.Response('bad grant', 400);
        }),
      );

      final creds1 = await service.exchangeCode(code: 'auth_code_1', codeVerifier: 'verifier_1');
      expect(requests.length, 1);
      expect(requests.first.headers['content-type'], startsWith('application/x-www-form-urlencoded'));
      final exchangeForm = Uri.splitQueryString(requests.first.body);
      expect(exchangeForm, {
        'grant_type': 'authorization_code',
        'client_id': skydiveClientId,
        'code': 'auth_code_1',
        'redirect_uri': skydiveRedirectUri,
        'code_verifier': 'verifier_1',
      });
      expect(creds1.email, 'tester@example.com');
      expect(creds1.expiresAt, 1100);

      // Before skew window (1000 < 1100 - 60 = 1040): no refresh request.
      now = 1039;
      final stillFresh = await service.ensureFreshCredentials();
      expect(stillFresh?.accessToken, access1);
      expect(requests.length, 1);

      // At skew window (1040 >= 1100 - 60): refreshes automatically.
      now = 1040;
      final refreshed = await service.ensureFreshCredentials();
      expect(requests.length, 2);
      final refreshForm = Uri.splitQueryString(requests[1].body);
      expect(refreshForm, {
        'grant_type': 'refresh_token',
        'client_id': skydiveClientId,
        'refresh_token': 'ref_1',
      });
      expect(refreshed?.accessToken, access2);
      expect(refreshed?.planType, 'pro');
      expect(refreshed?.email, 'tester@example.com');
      expect(refreshed?.refreshToken, 'ref_1');
    });
  });
}
