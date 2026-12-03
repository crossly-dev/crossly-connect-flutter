import 'dart:convert';

import 'package:crossly_connect/crossly_connect.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const cookie = UploadCookie(name: 'sid', value: 'v', domain: '.depop.com', path: '/');

/// A client answering every request with [status] and [body] (JSON-encoded unless null), recording the requests.
(MockClient, List<http.Request>) fake(int status, Object? body) {
  final seen = <http.Request>[];
  final client = MockClient((req) async {
    seen.add(req);
    return http.Response(body == null ? '' : jsonEncode(body), status);
  });
  return (client, seen);
}

Future<CrosslyConnectException> failure(Future<Object?> f) async {
  try {
    await f;
  } on CrosslyConnectException catch (e) {
    return e;
  }
  fail('expected a CrosslyConnectException');
}

void main() {
  group('uploadCookies', () {
    test('POSTs the cookies with the upload token, never anything else', () async {
      final (client, seen) = fake(200, {'id': 'cs_1', 'status': 'uploaded'});
      final api = CrosslyConnectApi(client: client);
      final res = await api.uploadCookies('cs_1', 'up_tok', const UploadBody(cookies: [cookie], userAgent: 'UA'));
      expect(res.id, 'cs_1');
      expect(res.status, ConnectSessionStatus.uploaded);
      final req = seen.single;
      expect(req.url.toString(), '$defaultApiBaseUrl/v1/partner/connect-sessions/cs_1/cookies');
      expect(req.method, 'POST');
      expect(req.headers['Authorization'], 'Bearer up_tok');
      expect(req.headers['Content-Type'], startsWith('application/json'));
      expect(jsonDecode(req.body), {
        'cookies': [
          {'name': 'sid', 'value': 'v', 'domain': '.depop.com', 'path': '/', 'httpOnly': false, 'secure': true, 'sameSite': 'Lax'},
        ],
        'userAgent': 'UA',
      });
    });

    test('sends platformUser only when set', () async {
      final (client, seen) = fake(200, {});
      await CrosslyConnectApi(client: client).uploadCookies(
          'cs', 't', const UploadBody(cookies: [cookie], userAgent: 'UA', platformUser: 'seller1'));
      expect((jsonDecode(seen.single.body) as Map)['platformUser'], 'seller1');
    });

    test('unwraps a { data } envelope and honours a custom base URL', () async {
      final (client, seen) = fake(200, {
        'data': {'id': 'cs_2', 'status': 'active'},
      });
      final api = CrosslyConnectApi(client: client, baseUrl: 'https://sandbox.example/api/');
      final res = await api.uploadCookies('cs/2', 't', const UploadBody(cookies: [cookie], userAgent: 'UA'));
      expect(res.status, ConnectSessionStatus.active);
      expect(seen.single.url.toString(), 'https://sandbox.example/api/v1/partner/connect-sessions/cs%2F2/cookies');
    });

    test('turns an error envelope into a non-retryable exception on 4xx', () async {
      final (client, _) = fake(410, {
        'error': {'code': 'upload_token_used', 'message': 'Token already used'},
      });
      final err = await failure(CrosslyConnectApi(client: client)
          .uploadCookies('cs_1', 't', const UploadBody(cookies: [cookie], userAgent: 'UA')));
      expect(err.code, CrosslyConnectErrorCode.uploadFailed);
      expect(err.status, 410);
      expect(err.serverCode, 'upload_token_used');
      expect(err.retryable, isFalse);
      expect(err.message, 'Token already used');
    });

    test('marks 5xx and 429 retryable', () async {
      for (final status in [500, 503, 429]) {
        final (client, _) = fake(status, null);
        final err = await failure(CrosslyConnectApi(client: client)
            .uploadCookies('cs', 't', const UploadBody(cookies: [cookie], userAgent: 'UA')));
        expect(err.code, CrosslyConnectErrorCode.uploadFailed);
        expect(err.status, status);
        expect(err.retryable, isTrue);
      }
    });

    test('reports a network failure as retryable', () async {
      final client = MockClient((_) async => throw http.ClientException('offline'));
      final err = await failure(
          CrosslyConnectApi(client: client).uploadCookies('cs', 't', const UploadBody(cookies: [cookie], userAgent: 'UA')));
      expect(err.code, CrosslyConnectErrorCode.network);
      expect(err.retryable, isTrue);
    });

    test('reports a timeout as a retryable network failure', () async {
      final client = MockClient((_) => Future<http.Response>.delayed(const Duration(seconds: 5), () => http.Response('', 200)));
      final err = await failure(CrosslyConnectApi(client: client, timeout: const Duration(milliseconds: 10))
          .uploadCookies('cs', 't', const UploadBody(cookies: [cookie], userAgent: 'UA')));
      expect(err.code, CrosslyConnectErrorCode.network);
      expect(err.retryable, isTrue);
    });

    test('accepts an empty success body', () async {
      final (client, _) = fake(204, null);
      final res = await CrosslyConnectApi(client: client)
          .uploadCookies('cs', 't', const UploadBody(cookies: [cookie], userAgent: 'UA'));
      expect(res.id, isNull);
      expect(res.status, isNull);
    });
  });

  group('renewRelay', () {
    final relay = {
      'host': 'relay.example.net',
      'port': 443,
      'scheme': 'https',
      'username': 'crossly',
      'password': 'sealed2',
      'hosts': ['depop.com'],
      'expiresAt': 1800000000000,
    };

    void expectRelay(ConnectSessionRelay r) {
      expect(r.host, 'relay.example.net');
      expect(r.password, 'sealed2');
      expect(r.hosts, ['depop.com']);
      expect(r.expiresAt!.millisecondsSinceEpoch, 1800000000000);
    }

    test('POSTs /relay with the upload token and returns the route', () async {
      final (client, seen) = fake(200, relay);
      expectRelay(await CrosslyConnectApi(client: client).renewRelay('cs_1', 'up'));
      expect(seen.single.url.toString(), '$defaultApiBaseUrl/v1/partner/connect-sessions/cs_1/relay');
      expect(seen.single.headers['Authorization'], 'Bearer up');
    });

    test('accepts the /v1 envelope, { relay } and { data: { relay } }', () async {
      for (final body in [
        {'data': relay},
        {'relay': relay},
        {
          'data': {'relay': relay},
        },
      ]) {
        final (client, _) = fake(200, body);
        expectRelay(await CrosslyConnectApi(client: client).renewRelay('cs', 't'));
      }
    });

    test('fails when no route comes back', () async {
      final (client, _) = fake(200, {'available': false, 'reason': 'no_proxy'});
      final err = await failure(CrosslyConnectApi(client: client).renewRelay('cs', 't'));
      expect(err.code, CrosslyConnectErrorCode.relayRenewalFailed);
    });

    test('fails with the server code on refusal', () async {
      final (client, _) = fake(403, {
        'error': {'code': 'partner_suspended', 'message': 'Suspended'},
      });
      final err = await failure(CrosslyConnectApi(client: client).renewRelay('cs', 't'));
      expect(err.code, CrosslyConnectErrorCode.relayRenewalFailed);
      expect(err.status, 403);
      expect(err.serverCode, 'partner_suspended');
      expect(err.retryable, isFalse);
    });
  });
}
