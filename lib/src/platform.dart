// The Dart face of the plugin's native half (ios/Classes/CrosslyConnectPlugin.swift,
// android/.../CrosslyConnectPlugin.kt): routes the plugin's own WebView through the Crossly relay, reads its cookie
// store and opens OAuth pages.
//
//   iOS 17+   a login SESSION: `applyRoute` starts an in-app loopback forwarder (127.0.0.1, random port; it opens
//             TLS to the relay and sends the token preemptively, marketplace hosts on 443 only: WKWebView's own
//             proxy auth is unreliable) and, once it listens, a brand-new WKWebsiteDataStore.nonPersistent() proxied
//             through it (plain CONNECT to 127.0.0.1, no credential, matchDomains = the marketplace hosts, no
//             failover), and returns its id; the plugin's WebView is built on that store only. Never the default
//             store: WebKit bug 316948 (unfixed in shipped iOS 17/18) keeps a used store's connection pool after a
//             proxy change, so hosts it already reached go DIRECT. `renewRoute` swaps the forwarder's token only for
//             the same relay; a different relay = close the view, end the session, begin a new one. Cookies are read
//             from (and cleared on) that store; `clearRoute` stops the forwarder and ends it.
//   Android   androidx.webkit ProxyController.setProxyOverride `https://<relay>:<port>` with reverse bypass (only the
//             marketplace hosts use it), awaited until the override is in effect; the relay's 407 is answered by
//             the plugin's WebViewClient for the relay host only.
//
// Android: `applyRoute` replaces any earlier route; `clearRoute` removes it. A build without the native half (a test
// host, desktop, web) gets MissingPluginException and the login is refused, never run on the device's own IP.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'cookies.dart';
import 'relay.dart';

/// What the native side reports about proxy support.
class NativeCapability {
  const NativeCapability({required this.supported, this.reason});
  final bool supported;
  final String? reason;
}

/// What an auth session returned.
class AuthSessionResult {
  const AuthSessionResult({required this.type, this.url});

  /// `success` (returned to the callback URL), `dismissed`, or `opened` (handed off, end not observable).
  final String type;
  final String? url;
}

/// The native operations the SDK uses. Replace [instance] in tests.
abstract class CrosslyConnectPlatform {
  static CrosslyConnectPlatform instance = MethodChannelCrosslyConnect();

  Future<NativeCapability> capability();

  /// iOS: a brand-new proxied store for one login; returns its session id (pass it to the WebView). Android: the
  /// process-wide override; returns null.
  Future<String?> applyRoute(NativeRoute route);

  /// iOS only: true = the new token is on the session's store (same relay host, port and domains); false = a
  /// different relay: close the WebView, end the session and apply anew (a used store is never re-pointed).
  Future<bool> renewRoute(String session, NativeRoute route);

  /// iOS: ends [session] (its store and cookies go with it). Android: removes the override.
  Future<void> clearRoute({String? session});

  /// Every cookie (HttpOnly included) the WebView store holds for each URL. iOS: [session]'s store.
  Future<List<JarRead>> readCookies(List<String> urls, {String? session});

  /// Signs the plugin's WebView out of every site (its whole cookie store). iOS: [session]'s store.
  Future<void> clearCookies({String? session});

  /// Android: expires every cookie the WebView store sends to these https URLs and flushes, so the marketplace session
  /// does not stay in the app's WebView profile once Crossly has it (or the login ended). iOS: nothing to do (the
  /// session's own store is dropped with it).
  Future<void> purgeCookies(List<String> urls) async {}

  /// iOS: ASWebAuthenticationSession when [callbackScheme] is set, else the system browser. Android: a Custom Tab.
  Future<AuthSessionResult> openAuthSession(String url, {String? callbackScheme, bool preferEphemeral = false});
}

@visibleForTesting
const MethodChannel crosslyConnectChannel = MethodChannel('net.crossly.connect/methods');

class MethodChannelCrosslyConnect extends CrosslyConnectPlatform {
  MethodChannelCrosslyConnect({MethodChannel channel = crosslyConnectChannel}) : _channel = channel;
  final MethodChannel _channel;

  @override
  Future<NativeCapability> capability() async {
    final m = await _channel.invokeMapMethod<String, Object?>('capability');
    final reason = m?['reason'];
    return NativeCapability(supported: m?['supported'] == true, reason: reason is String ? reason : null);
  }

  @override
  Future<String?> applyRoute(NativeRoute route) => _channel.invokeMethod<String>('applyRoute', route.toChannel());

  @override
  Future<bool> renewRoute(String session, NativeRoute route) async =>
      await _channel.invokeMethod<bool>('renewRoute', {'session': session, 'route': route.toChannel()}) ?? false;

  @override
  Future<void> clearRoute({String? session}) =>
      _channel.invokeMethod<void>('clearRoute', session == null ? null : {'session': session});

  @override
  Future<List<JarRead>> readCookies(List<String> urls, {String? session}) async {
    final raw = await _channel.invokeListMethod<Object?>('readCookies', {
          'urls': urls,
          if (session != null) 'session': session,
        }) ??
        const [];
    final out = <JarRead>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final url = entry['url'];
      final cookies = entry['cookies'];
      if (url is! String) continue;
      out.add(JarRead(url, [
        if (cookies is List)
          for (final c in cookies)
            if (c is Map) JarCookie.fromChannel(c.cast<Object?, Object?>()),
      ]));
    }
    return out;
  }

  @override
  Future<void> clearCookies({String? session}) =>
      _channel.invokeMethod<void>('clearCookies', session == null ? null : {'session': session});

  @override
  Future<void> purgeCookies(List<String> urls) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    await _channel.invokeMethod<void>('purgeCookies', {'urls': urls});
  }

  @override
  Future<AuthSessionResult> openAuthSession(String url, {String? callbackScheme, bool preferEphemeral = false}) async {
    final m = await _channel.invokeMapMethod<String, Object?>('openAuthSession', {
      'url': url,
      if (callbackScheme != null) 'callbackScheme': callbackScheme,
      'preferEphemeral': preferEphemeral,
    });
    final type = m?['type'];
    final resultUrl = m?['url'];
    return AuthSessionResult(type: type is String ? type : 'dismissed', url: resultUrl is String ? resultUrl : null);
  }
}

/// Removes the route (iOS: ends [session]; Android: every WebView in the app goes direct again). Safe when nothing
/// was applied.
Future<void> clearRouteQuietly({String? session}) async {
  try {
    await CrosslyConnectPlatform.instance.clearRoute(session: session);
  } catch (_) {
    // The WebView is already closed when this runs, and the next apply replaces the route anyway.
  }
}
