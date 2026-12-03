// CrosslyConnect.canProxy(), the cookie reader and the OAuth opener: everything CrosslyConnectView does that is not
// widget state.
import 'package:flutter/foundation.dart';

import 'cookies.dart';
import 'models.dart';
import 'platform.dart';

/// Opens an OAuth authorize URL your own way (e.g. flutter_web_auth_2) and reports how it ended.
typedef OpenAuthSession = Future<AuthSessionResult> Function(String authorizeUrl);

abstract final class CrosslyConnect {
  /// Whether this device can route a WebView login through the Crossly relay. Call it before offering
  /// "Connect <marketplace>" at all; [CrosslyConnectView] calls it again before opening anything.
  static Future<CanProxyResult> canProxy() async {
    if (kIsWeb) return const CanProxyResult.no(CanProxyReason.unsupported);
    if (defaultTargetPlatform != TargetPlatform.iOS && defaultTargetPlatform != TargetPlatform.android) {
      return const CanProxyResult.no(CanProxyReason.unsupported);
    }
    try {
      final c = await CrosslyConnectPlatform.instance.capability();
      return c.supported ? const CanProxyResult.ok() : CanProxyResult.no(CanProxyReason.fromNative(c.reason));
    } catch (_) {
      // MissingPluginException (no native half) or a failed probe: a device that cannot proxy.
      return const CanProxyResult.no(CanProxyReason.unsupported);
    }
  }
}

/// Every cookie of the session's domains the WebView holds (HttpOnly included), in the upload shape. iOS:
/// [nativeSession]'s own store (the login never runs on the default store).
Future<List<UploadCookie>> readSessionCookies(ConnectSessionLogin login, {String? nativeSession}) async {
  final read = await CrosslyConnectPlatform.instance.readCookies(cookieUrls(login), session: nativeSession);
  return toUploadCookies(read, login.cookieDomains);
}

/// OAuth marketplaces (`session.oauth`): no WebView and no proxy. The seller authorizes Crossly's app in the system
/// browser / ASWebAuthenticationSession / a Custom Tab, and the marketplace redirects to Crossly's server, which
/// finishes the connection. The app only opens the page and reports what it saw.
Future<({OAuthOutcome outcome, String? url})> runOAuth(
  String authorizeUrl, {
  OpenAuthSession? openAuthSession,
  String? callbackUrlScheme,
}) async {
  if (!RegExp(r'^https://', caseSensitive: false).hasMatch(authorizeUrl)) {
    throw ArgumentError('The authorize URL is not https.');
  }
  final r = openAuthSession != null
      ? await openAuthSession(authorizeUrl)
      : await CrosslyConnectPlatform.instance.openAuthSession(authorizeUrl, callbackScheme: callbackUrlScheme);
  return switch (r.type) {
    'success' => (outcome: OAuthOutcome.completed, url: r.url),
    'opened' => (outcome: OAuthOutcome.opened, url: null),
    _ => (outcome: OAuthOutcome.dismissed, url: null),
  };
}
