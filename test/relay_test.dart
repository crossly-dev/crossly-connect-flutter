import 'package:crossly_connect/crossly_connect.dart';
import 'package:crossly_connect/src/relay.dart';
import 'package:flutter_test/flutter_test.dart';

ConnectSessionRelay relay({
  String host = 'relay.example.net',
  int port = 443,
  String scheme = 'https',
  String username = 'crossly',
  String password = 'sealed',
  List<String> hosts = const ['poshmark.com', '*.poshmark.com', ' .poshmark.com '],
}) =>
    ConnectSessionRelay(
      host: host,
      port: port,
      scheme: scheme,
      username: username,
      password: password,
      hosts: hosts,
      expiresAt: null,
    );

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1800000000000, isUtc: true);

  group('renewDelay', () {
    test('renews 3 minutes before expiry', () {
      expect(renewDelay(now.add(const Duration(minutes: 15)), now: now), const Duration(minutes: 12));
      expect(renewBefore, const Duration(minutes: 3));
    });

    test('never schedules faster than the floor', () {
      expect(renewDelay(now.add(const Duration(minutes: 1)), now: now), minRenewDelay);
      expect(renewDelay(now.subtract(const Duration(milliseconds: 1)), now: now), minRenewDelay);
      expect(renewDelay(null, now: now), minRenewDelay);
    });

    test('a token issued with exactly the floor left still waits the floor', () {
      expect(renewDelay(now.add(renewBefore + minRenewDelay), now: now), minRenewDelay);
      expect(renewDelay(now.add(renewBefore + minRenewDelay + const Duration(seconds: 1)), now: now),
          minRenewDelay + const Duration(seconds: 1));
    });
  });

  group('needsRenewalNow', () {
    test('is true for an expired, nearly expired or unreadable expiry', () {
      expect(needsRenewalNow(now.subtract(const Duration(milliseconds: 1)), now: now), isTrue);
      expect(needsRenewalNow(now.add(const Duration(seconds: 10)), now: now), isTrue);
      expect(needsRenewalNow(null, now: now), isTrue);
      expect(needsRenewalNow(now.add(const Duration(minutes: 10)), now: now), isFalse);
    });
  });

  group('nativeRouteOf', () {
    test('builds the native route with clean, deduped domains', () {
      expect(
        nativeRouteOf(relay()),
        const NativeRoute(
          host: 'relay.example.net',
          port: 443,
          username: 'crossly',
          password: 'sealed',
          domains: ['poshmark.com'],
        ),
      );
    });

    test('defaults the username and the port', () {
      final r = nativeRouteOf(relay(username: '', port: 0))!;
      expect(r.username, 'crossly');
      expect(r.port, 443);
    });

    test('refuses a missing, plain-HTTP or incomplete relay (no direct fallback)', () {
      expect(nativeRouteOf(null), isNull);
      expect(nativeRouteOf(relay(scheme: 'http')), isNull);
      expect(nativeRouteOf(relay(host: '')), isNull);
      expect(nativeRouteOf(relay(password: '')), isNull);
      expect(nativeRouteOf(relay(hosts: const ['  '])), isNull);
    });

    test('toChannel carries what the native side reads', () {
      expect(nativeRouteOf(relay())!.toChannel(), {
        'host': 'relay.example.net',
        'port': 443,
        'username': 'crossly',
        'password': 'sealed',
        'domains': ['poshmark.com'],
      });
      expect(nativeRouteOf(relay()).toString(), isNot(contains('sealed')));
    });
  });
}
