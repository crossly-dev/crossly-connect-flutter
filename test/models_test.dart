import 'package:crossly_connect/crossly_connect.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> sessionJson() => {
      'id': 'cs_1',
      'platform': 'poshmark',
      'accountId': null,
      'status': 'open',
      'expiresAt': '2030-01-01T00:00:00.000Z',
      'login': {
        'url': 'https://poshmark.com/login',
        'cookieDomains': ['poshmark.com'],
        'loggedInMatchers': ['/feed', '!login'],
      },
      'relay': {
        'host': 'relay.example.net',
        'port': 443,
        'scheme': 'https',
        'username': 'crossly',
        'password': 'sealed',
        'hosts': ['poshmark.com'],
        'expiresAt': 1800000000000,
      },
      'oauth': null,
      'uploadToken': 'up_tok',
    };

void main() {
  group('timestampToMs', () {
    test('reads ms, seconds, numeric strings and ISO strings', () {
      expect(timestampToMs(1800000000000), 1800000000000);
      expect(timestampToMs(1800000000), 1800000000000);
      expect(timestampToMs('1800000000000'), 1800000000000);
      expect(timestampToMs('2030-01-01T00:00:00.000Z'), DateTime.utc(2030).millisecondsSinceEpoch);
      expect(timestampToMs('nope'), isNull);
      expect(timestampToMs(''), isNull);
      expect(timestampToMs(null), isNull);
    });
  });

  group('ConnectSession.fromJson', () {
    test('reads a cookie-platform session', () {
      final s = ConnectSession.fromJson(sessionJson());
      expect(s.id, 'cs_1');
      expect(s.platform, 'poshmark');
      expect(s.accountId, isNull);
      expect(s.status, ConnectSessionStatus.open);
      expect(s.expiresAt, DateTime.utc(2030));
      expect(s.login!.url, 'https://poshmark.com/login');
      expect(s.login!.cookieDomains, ['poshmark.com']);
      expect(s.login!.loggedInMatchers, ['/feed', '!login']);
      expect(s.relay!.host, 'relay.example.net');
      expect(s.relay!.port, 443);
      expect(s.relay!.scheme, 'https');
      expect(s.relay!.password, 'sealed');
      expect(s.relay!.expiresAt!.millisecondsSinceEpoch, 1800000000000);
      expect(s.oauth, isNull);
      expect(s.uploadToken, 'up_tok');
    });

    test('reads an OAuth session (login and relay null)', () {
      final s = ConnectSession.fromJson({
        ...sessionJson(),
        'platform': 'ebay',
        'login': null,
        'relay': null,
        'oauth': {'authorizeUrl': 'https://auth.ebay.com/oauth2/authorize?x=1'},
      });
      expect(s.login, isNull);
      expect(s.relay, isNull);
      expect(s.oauth!.authorizeUrl, startsWith('https://auth.ebay.com/'));
    });

    test('unwraps the /v1 { data } envelope', () {
      final s = ConnectSession.fromJson({'data': sessionJson()});
      expect(s.id, 'cs_1');
      expect(s.relay!.hosts, ['poshmark.com']);
    });

    test('tolerates an unknown status, a missing port and an unreadable expiry', () {
      final j = sessionJson();
      j['status'] = 'something_new';
      (j['relay'] as Map<String, dynamic>)
        ..remove('port')
        ..['expiresAt'] = 'garbage';
      final s = ConnectSession.fromJson(j);
      expect(s.status, ConnectSessionStatus.unknown);
      expect(s.relay!.port, 443);
      expect(s.relay!.expiresAt, isNull);
    });

    test('round-trips through toJson', () {
      final s = ConnectSession.fromJson(sessionJson());
      final again = ConnectSession.fromJson(s.toJson());
      expect(again.toJson(), s.toJson());
    });

    test('toString never prints a secret', () {
      final s = ConnectSession.fromJson(sessionJson());
      expect(s.toString(), isNot(contains('up_tok')));
      expect(s.relay.toString(), isNot(contains('sealed')));
    });
  });

  group('reasons', () {
    test('maps native capability reasons to the public vocabulary', () {
      expect(CanProxyReason.fromNative('ios_too_old'), CanProxyReason.iosTooOld);
      expect(CanProxyReason.fromNative('ios_below_17'), CanProxyReason.iosTooOld);
      expect(CanProxyReason.fromNative('android_no_proxy_override'), CanProxyReason.androidNoProxyOverride);
      expect(CanProxyReason.fromNative('android_no_reverse_bypass'), CanProxyReason.androidNoProxyOverride);
      expect(CanProxyReason.fromNative('whatever'), CanProxyReason.unsupported);
      expect(CanProxyReason.fromNative(null), CanProxyReason.unsupported);
    });

    test('a canProxy reason becomes the same blocked reason', () {
      expect(BlockedReason.fromCanProxy(CanProxyReason.iosTooOld), BlockedReason.iosTooOld);
      expect(BlockedReason.fromCanProxy(CanProxyReason.androidNoProxyOverride), BlockedReason.androidNoProxyOverride);
      expect(BlockedReason.fromCanProxy(null), BlockedReason.unsupported);
      expect(BlockedReason.relayRenewalFailed.wireName, 'relay_renewal_failed');
    });
  });

  group('UploadCookie.toJson', () {
    test('omits expires for a session cookie and uses wire sameSite names', () {
      const c = UploadCookie(name: 'a', value: 'b', domain: 'depop.com', path: '/', sameSite: CookieSameSite.none);
      expect(c.toJson(), {
        'name': 'a',
        'value': 'b',
        'domain': 'depop.com',
        'path': '/',
        'httpOnly': false,
        'secure': true,
        'sameSite': 'None',
      });
      expect(c.toString(), isNot(contains('b;')));
    });
  });
}
