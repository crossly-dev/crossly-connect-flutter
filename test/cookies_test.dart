import 'package:crossly_connect/crossly_connect.dart';
import 'package:crossly_connect/src/cookies.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('hostOf', () {
    test('takes the host of origins, URLs, dotted and bare domains', () {
      expect(hostOf('https://www.mercari.com/login/'), 'www.mercari.com');
      expect(hostOf('.poshmark.com'), 'poshmark.com');
      expect(hostOf('Depop.com'), 'depop.com');
      expect(hostOf('https://offerup.com:443/x'), 'offerup.com');
    });
  });

  group('cookieUrls', () {
    test('reads each cookie domain plus the login host', () {
      expect(
        cookieUrls(const ConnectSessionLogin(
            url: 'https://www.mercari.com/login/', cookieDomains: ['mercari.com'], loggedInMatchers: [])),
        ['https://mercari.com', 'https://www.mercari.com'],
      );
    });

    test('dedupes and ignores a login host outside the cookie domains', () {
      expect(
        cookieUrls(const ConnectSessionLogin(
            url: 'https://accounts.example.org/login',
            cookieDomains: ['poshmark.com', '.poshmark.com'],
            loggedInMatchers: [])),
        ['https://poshmark.com'],
      );
    });
  });

  group('domainAllowed', () {
    test('allows the domain and its subdomains only', () {
      expect(domainAllowed('.poshmark.com', ['poshmark.com']), isTrue);
      expect(domainAllowed('www.poshmark.com', ['poshmark.com']), isTrue);
      expect(domainAllowed('notposhmark.com', ['poshmark.com']), isFalse);
      expect(domainAllowed('poshmark.com.evil.io', ['poshmark.com']), isFalse);
    });
  });

  group('toUploadCookies', () {
    test('maps attributes, dedupes across URLs and drops foreign domains', () {
      final out = toUploadCookies([
        const JarRead('https://mercari.com', [
          JarCookie(
            name: 'sid',
            value: 'a',
            domain: '.mercari.com',
            path: '/',
            expires: '2030-01-01T00:00:00.000Z',
            httpOnly: true,
            secure: true,
            sameSite: 'no_restriction',
          ),
          JarCookie(name: 'tracker', value: 'x', domain: '.ads.example'),
        ]),
        const JarRead('https://www.mercari.com', [
          JarCookie(name: 'sid', value: 'a', domain: '.mercari.com', path: '/'),
          JarCookie(name: '_mwus', value: 'b'),
        ]),
      ], [
        'mercari.com'
      ]);
      expect([for (final c in out) c.toJson()], [
        {
          'name': 'sid',
          'value': 'a',
          'domain': '.mercari.com',
          'path': '/',
          'expires': DateTime.utc(2030).millisecondsSinceEpoch,
          'httpOnly': true,
          'secure': true,
          'sameSite': 'None',
        },
        // Host-only: no domain from the store (Android getCookie), so the host it was read for.
        {'name': '_mwus', 'value': 'b', 'domain': 'www.mercari.com', 'path': '/', 'httpOnly': false, 'secure': true, 'sameSite': 'Lax'},
      ]);
    });

    test('takes epoch-ms expiries as the native stores send them', () {
      final out = toUploadCookies([
        const JarRead('https://depop.com', [JarCookie(name: 'a', value: 'b', domain: 'depop.com', expires: 1800000000000)]),
      ], [
        'depop.com'
      ]);
      expect(out.single.expires, 1800000000000);
    });

    test('keeps same-name cookies on different paths', () {
      final out = toUploadCookies([
        const JarRead('https://depop.com', [
          JarCookie(name: 't', value: '1', domain: 'depop.com', path: '/'),
          JarCookie(name: 't', value: '2', domain: 'depop.com', path: '/api'),
        ]),
      ], [
        'depop.com'
      ]);
      expect(out.map((c) => c.path), ['/', '/api']);
    });

    test('omits an unparseable expiry (session cookie) and maps strict', () {
      final c = toUploadCookies([
        const JarRead('https://depop.com', [JarCookie(name: 'a', value: 'b', expires: 'not a date', sameSite: 'Strict')]),
      ], [
        'depop.com'
      ]).single;
      expect(c.expires, isNull);
      expect(c.toJson().containsKey('expires'), isFalse);
      expect(c.sameSite, CookieSameSite.strict);
    });

    test('reads channel maps', () {
      final c = JarCookie.fromChannel(const {
        'name': 'sid',
        'value': 'v',
        'domain': '.depop.com',
        'path': '/',
        'expires': 1800000000000,
        'secure': true,
        'httpOnly': true,
        'sameSite': 'lax',
      });
      expect(c.name, 'sid');
      expect(c.httpOnly, isTrue);
      expect(c.expires, 1800000000000);
    });
  });
}
