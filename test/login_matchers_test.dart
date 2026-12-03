import 'package:crossly_connect/crossly_connect.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('isLoggedInUrl', () {
    const poshmark = [r'/(closet|feed|news)\b', '/@'];
    const facebook = ['!login|checkpoint|recover', r'facebook\.com'];

    test('matches a positive anchor', () {
      expect(isLoggedInUrl(poshmark, 'https://poshmark.com/feed'), isTrue);
      expect(isLoggedInUrl(poshmark, 'https://poshmark.com/closet/someone'), isTrue);
    });

    test('does not match the login page', () {
      expect(isLoggedInUrl(poshmark, 'https://poshmark.com/login'), isFalse);
    });

    test('is case-insensitive on the URL', () {
      expect(isLoggedInUrl(poshmark, 'https://POSHMARK.com/FEED'), isTrue);
    });

    test('lets a negative matcher veto a positive one', () {
      expect(isLoggedInUrl(facebook, 'https://www.facebook.com/'), isTrue);
      expect(isLoggedInUrl(facebook, 'https://www.facebook.com/login/?next=x'), isFalse);
      expect(isLoggedInUrl(facebook, 'https://www.facebook.com/checkpoint/123'), isFalse);
    });

    test('accepts negative-only lists (any http page not vetoed)', () {
      expect(isLoggedInUrl(['!/login'], 'https://example.com/home'), isTrue);
      expect(isLoggedInUrl(['!/login'], 'https://example.com/login'), isFalse);
    });

    test('never matches with no usable matcher (auto-detection off)', () {
      expect(isLoggedInUrl([], 'https://poshmark.com/feed'), isFalse);
      expect(isLoggedInUrl(['', '  '], 'https://poshmark.com/feed'), isFalse);
    });

    test('skips a matcher that does not compile instead of throwing', () {
      expect(isLoggedInUrl(['(', '/feed'], 'https://poshmark.com/feed'), isTrue);
      expect(isLoggedInUrl(['('], 'https://poshmark.com/feed'), isFalse);
    });

    test('never counts non-http pages', () {
      expect(isLoggedInUrl(['!/login'], 'about:blank'), isFalse);
      expect(isLoggedInUrl(['.*'], 'intent://x'), isFalse);
    });

    test('a case-sensitive-looking matcher still matches case-insensitively', () {
      expect(isLoggedInUrl(['/Feed'], 'https://poshmark.com/feed'), isTrue);
    });
  });

  group('CompiledMatchers', () {
    test('compiles once and splits positive from negative', () {
      final c = CompiledMatchers.compile(const ['/feed', '/closet', '!login']);
      expect(c.positive, hasLength(2));
      expect(c.negative, hasLength(1));
      expect(c.matches('https://poshmark.com/news'), isFalse);
      expect(c.matches('https://poshmark.com/feed'), isTrue);
    });

    test('is empty for an empty list', () {
      expect(CompiledMatchers.compile(const []).isEmpty, isTrue);
    });
  });
}
