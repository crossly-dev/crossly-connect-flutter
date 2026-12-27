// The paths of CrosslyConnectView that end before a WebView exists (blocked, OAuth) plus canProxy(), over a fake
// native platform. The login itself needs a device (README "Device checks").
import 'package:crossly_connect/crossly_connect.dart';
import 'package:crossly_connect/src/cookies.dart';
import 'package:crossly_connect/src/platform.dart';
import 'package:crossly_connect/src/relay.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class FakePlatform extends CrosslyConnectPlatform {
  NativeCapability cap = const NativeCapability(supported: true);
  bool applyThrows = false;
  AuthSessionResult auth = const AuthSessionResult(type: 'opened');
  static final trace = <String>[];
  final calls = <String>[];
  final applied = <NativeRoute>[];

  @override
  Future<NativeCapability> capability() async {
    calls.add('capability');
    return cap;
  }

  @override
  Future<String?> applyRoute(NativeRoute route) async {
    calls.add('applyRoute');
    if (applyThrows) throw StateError('refused');
    applied.add(route);
    return null;
  }

  @override
  Future<bool> renewRoute(String session, NativeRoute route) async {
    calls.add('renewRoute');
    return true;
  }

  @override
  Future<void> clearRoute({String? session}) async {
    trace.add('clearRoute-start');
    calls.add('clearRoute');
  }

  @override
  Future<List<JarRead>> readCookies(List<String> urls, {String? session}) async {
    calls.add('readCookies');
    return const [];
  }

  @override
  Future<void> clearCookies({String? session}) async => calls.add('clearCookies');

  @override
  Future<AuthSessionResult> openAuthSession(String url, {String? callbackScheme, bool preferEphemeral = false}) async {
    calls.add('openAuthSession:${callbackScheme ?? '-'}');
    return auth;
  }
}

ConnectSession session({bool withRelay = true, bool oauth = false}) => ConnectSession.fromJson({
      'id': 'cs_1',
      'platform': oauth ? 'ebay' : 'poshmark',
      'accountId': null,
      'status': 'open',
      'expiresAt': DateTime.now().add(const Duration(minutes: 15)).toIso8601String(),
      'login': oauth
          ? null
          : {
              'url': 'https://poshmark.com/login',
              'cookieDomains': ['poshmark.com'],
              'loggedInMatchers': ['/feed'],
            },
      'relay': withRelay && !oauth
          ? {
              'host': 'relay.example.net',
              'port': 443,
              'scheme': 'https',
              'username': 'crossly',
              'password': 'sealed',
              'hosts': ['poshmark.com'],
              'expiresAt': DateTime.now().add(const Duration(minutes: 15)).millisecondsSinceEpoch,
            }
          : null,
      'oauth': oauth ? {'authorizeUrl': 'https://auth.ebay.com/oauth2/authorize'} : null,
      'uploadToken': 'up_tok',
    });

Widget host(ConnectSession s, List<ConnectResult> results, {String? scheme}) => Directionality(
      textDirection: TextDirection.ltr,
      child: CrosslyConnectView(
        session: s,
        onResult: results.add,
        oauthCallbackUrlScheme: scheme,
        loadingBuilder: (_) => const Text('loading'),
        blockedBuilder: (_, reason) => Text('blocked:${reason.wireName}'),
        completeBuilder: (_, r) => const Text('done'),
      ),
    );

/// testWidgets that unmounts the tree and lets the queued route teardown finish inside the test's own fake-async
/// zone. CrosslyConnectView serialises native route calls on a static queue; a teardown left to the framework's
/// end-of-test unmount would never run and would block every later test's route calls.
void viewTest(String description, Future<void> Function(WidgetTester tester) body) {
  testWidgets(description, (tester) async {
    FakePlatform.trace.add('TEST ${description}');
    await body(tester);
    FakePlatform.trace.add('body done');
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 10; i++) {
      await tester.pump();
    }
    FakePlatform.trace.add('end');
  });
}

void main() {
  late FakePlatform fake;

  setUp(() {
    fake = FakePlatform();
    // flutter_test's default target platform is Android: the view and canProxy() take the Android path.
    CrosslyConnectPlatform.instance = fake;
  });

  group('canProxy', () {
    test('ok when the native side supports the route', () async {
      expect((await CrosslyConnect.canProxy()).ok, isTrue);
    });

    test('maps the native reason', () async {
      fake.cap = const NativeCapability(supported: false, reason: 'android_no_proxy_override');
      final r = await CrosslyConnect.canProxy();
      expect(r.ok, isFalse);
      expect(r.reason, CanProxyReason.androidNoProxyOverride);
    });

    test('unsupported on other platforms, without asking the native side', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final r = await CrosslyConnect.canProxy();
        expect(r.reason, CanProxyReason.unsupported);
        expect(fake.calls, isEmpty);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('CrosslyConnectView', () {
    viewTest('blocks without a relay and never applies a route', (tester) async {
      final results = <ConnectResult>[];
      await tester.pumpWidget(host(session(withRelay: false), results));
      await tester.pump();
      expect(find.text('blocked:relay_unavailable'), findsOneWidget);
      expect((results.single as ConnectResultBlocked).reason, BlockedReason.relayUnavailable);
      expect(fake.calls, isNot(contains('applyRoute')));
    });

    viewTest('blocks when the device cannot proxy', (tester) async {
      fake.cap = const NativeCapability(supported: false, reason: 'ios_too_old');
      final results = <ConnectResult>[];
      await tester.pumpWidget(host(session(), results));
      await tester.pump();
      await tester.pump();
      expect(find.text('blocked:ios_too_old'), findsOneWidget);
      expect(results, hasLength(1));
      expect(fake.calls, isNot(contains('applyRoute')));
    });

    viewTest('blocks and clears the route when applying it fails', (tester) async {
      fake.applyThrows = true;
      final results = <ConnectResult>[];
      await tester.pumpWidget(host(session(), results));
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      debugPrint('DBG calls=${fake.calls} trace=${FakePlatform.trace}');
      expect(find.text('blocked:proxy_apply_failed'), findsOneWidget);
      expect((results.single as ConnectResultBlocked).reason, BlockedReason.proxyApplyFailed);
      expect(fake.calls.last, 'clearRoute');
    });

    viewTest('OAuth sessions open the authorize URL and report the outcome', (tester) async {
      fake.auth = const AuthSessionResult(type: 'success', url: 'myapp://done?ok=1');
      final results = <ConnectResult>[];
      await tester.pumpWidget(host(session(oauth: true), results, scheme: 'myapp'));
      await tester.pump();
      await tester.pump();
      final r = results.single as ConnectResultOAuth;
      expect(r.outcome, OAuthOutcome.completed);
      expect(r.url, 'myapp://done?ok=1');
      expect(fake.calls, ['openAuthSession:myapp']);
      expect(find.text('done'), findsOneWidget);
    });

    viewTest('a dismissed auth session reports dismissed', (tester) async {
      fake.auth = const AuthSessionResult(type: 'dismissed');
      final results = <ConnectResult>[];
      await tester.pumpWidget(host(session(oauth: true), results));
      await tester.pump();
      await tester.pump();
      expect((results.single as ConnectResultOAuth).outcome, OAuthOutcome.dismissed);
    });

    viewTest('unmounting clears the route', (tester) async {
      fake.cap = const NativeCapability(supported: false, reason: 'unsupported');
      await tester.pumpWidget(host(session(), <ConnectResult>[]));
      await tester.pump();
      fake.calls.clear();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(fake.calls, contains('clearRoute'));
    });
  });
}
