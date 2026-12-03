// The wire shapes of the partner connect flow (the Crossly Partner API),
// mirroring @crossly/connect-react-native's types.ts.
//
// The partner's SERVER creates a ConnectSession with its partner key
// (`POST /v1/partner/sellers/:id/connect-sessions`) and hands the JSON to its app; the app renders
// `CrosslyConnectView(session: ...)`. The app never holds the partner key: it only uses the session's single-purpose
// `uploadToken`.
//
// Hand-written fromJson (no build_runner step for partners). Timestamps arrive as epoch milliseconds, epoch seconds,
// numeric strings or ISO-8601 strings; all are read by [timestampToMs].

/// Epoch milliseconds of a wire timestamp; null when it does not parse. Bare numbers below 1e12 are seconds.
int? timestampToMs(Object? t) {
  if (t == null) return null;
  if (t is num) {
    if (!t.isFinite) return null;
    return t < 1e12 ? (t * 1000).round() : t.round();
  }
  if (t is DateTime) return t.millisecondsSinceEpoch;
  if (t is String) {
    final s = t.trim();
    if (s.isEmpty) return null;
    final asNum = num.tryParse(s);
    if (asNum != null) return timestampToMs(asNum);
    return DateTime.tryParse(s)?.millisecondsSinceEpoch;
  }
  return null;
}

DateTime? _dateOf(Object? t) {
  final ms = timestampToMs(t);
  return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
}

String _string(Map<String, dynamic> json, String key, {String fallback = ''}) {
  final v = json[key];
  return v is String ? v : fallback;
}

List<String> _strings(Object? v) => v is List ? v.whereType<String>().toList(growable: false) : const <String>[];

Map<String, dynamic>? _map(Object? v) => v is Map ? v.cast<String, dynamic>() : null;

/// Session lifecycle as the server reports it. [unknown] keeps an older SDK working when a status is added.
enum ConnectSessionStatus {
  open('open'),
  uploaded('uploaded'),
  active('active'),
  failed('failed'),
  expired('expired'),
  unknown('unknown');

  const ConnectSessionStatus(this.wireName);
  final String wireName;

  static ConnectSessionStatus fromWire(Object? v) {
    for (final s in values) {
      if (s.wireName == v) return s;
    }
    return unknown;
  }
}

class ConnectSessionLogin {
  const ConnectSessionLogin({required this.url, required this.cookieDomains, required this.loggedInMatchers});

  /// The marketplace login page the WebView opens.
  final String url;

  /// Domains (or origins) whose cookies make up the session, e.g. `poshmark.com` or `https://www.mercari.com`.
  final List<String> cookieDomains;

  /// When the seller counts as signed in, tested against every navigated URL (lower-cased). Each entry is a regular
  /// expression source, case-insensitive; an entry starting with `!` must NOT match. Signed in = no `!` entry
  /// matches and (there is no positive entry, or at least one positive entry matches). Empty = no auto-detection.
  final List<String> loggedInMatchers;

  factory ConnectSessionLogin.fromJson(Map<String, dynamic> json) => ConnectSessionLogin(
        url: _string(json, 'url'),
        cookieDomains: _strings(json['cookieDomains']),
        loggedInMatchers: _strings(json['loggedInMatchers']),
      );

  Map<String, dynamic> toJson() => {'url': url, 'cookieDomains': cookieDomains, 'loggedInMatchers': loggedInMatchers};
}

class ConnectSessionRelay {
  const ConnectSessionRelay({
    required this.host,
    required this.port,
    required this.scheme,
    required this.username,
    required this.password,
    required this.hosts,
    required this.expiresAt,
  });

  final String host;
  final int port;

  /// Always `https` (TLS to the relay). Anything else is refused by the SDK.
  final String scheme;
  final String username;

  /// The sealed relay token: a secret. Never log or display it.
  final String password;

  /// Marketplace hosts that go through the relay (each also covers its subdomains).
  final List<String> hosts;

  /// Null when the server sent an unreadable timestamp (treated as "renew now").
  final DateTime? expiresAt;

  factory ConnectSessionRelay.fromJson(Map<String, dynamic> json) {
    final port = json['port'];
    return ConnectSessionRelay(
      host: _string(json, 'host'),
      port: port is num && port > 0 ? port.toInt() : 443,
      scheme: _string(json, 'scheme', fallback: 'https'),
      username: _string(json, 'username'),
      password: _string(json, 'password'),
      hosts: _strings(json['hosts']),
      expiresAt: _dateOf(json['expiresAt']),
    );
  }

  Map<String, dynamic> toJson() => {
        'host': host,
        'port': port,
        'scheme': scheme,
        'username': username,
        'password': password,
        'hosts': hosts,
        'expiresAt': expiresAt?.millisecondsSinceEpoch,
      };

  @override
  String toString() => 'ConnectSessionRelay(host: $host, port: $port, hosts: $hosts, expiresAt: $expiresAt)';
}

class ConnectSessionOAuth {
  const ConnectSessionOAuth({required this.authorizeUrl});
  final String authorizeUrl;

  factory ConnectSessionOAuth.fromJson(Map<String, dynamic> json) =>
      ConnectSessionOAuth(authorizeUrl: _string(json, 'authorizeUrl'));

  Map<String, dynamic> toJson() => {'authorizeUrl': authorizeUrl};
}

class ConnectSession {
  const ConnectSession({
    required this.id,
    required this.platform,
    required this.accountId,
    required this.status,
    required this.expiresAt,
    required this.login,
    required this.relay,
    required this.oauth,
    required this.uploadToken,
  });

  final String id;
  final String platform;
  final String? accountId;
  final ConnectSessionStatus status;
  final DateTime? expiresAt;

  /// null for OAuth sessions.
  final ConnectSessionLogin? login;

  /// null only for OAuth platforms.
  final ConnectSessionRelay? relay;
  final ConnectSessionOAuth? oauth;

  /// Single use for /cookies (15 min), reusable for /relay. A secret.
  final String uploadToken;

  /// Reads the ConnectSession JSON, bare or in the /v1 envelope `{ data: {...} }`.
  factory ConnectSession.fromJson(Map<String, dynamic> json) {
    final data = _map(json['data']);
    final j = data != null && json['id'] == null ? data : json;
    final login = _map(j['login']);
    final relay = _map(j['relay']);
    final oauth = _map(j['oauth']);
    final accountId = j['accountId'];
    return ConnectSession(
      id: _string(j, 'id'),
      platform: _string(j, 'platform'),
      accountId: accountId is String ? accountId : null,
      status: ConnectSessionStatus.fromWire(j['status']),
      expiresAt: _dateOf(j['expiresAt']),
      login: login == null ? null : ConnectSessionLogin.fromJson(login),
      relay: relay == null ? null : ConnectSessionRelay.fromJson(relay),
      oauth: oauth == null ? null : ConnectSessionOAuth.fromJson(oauth),
      uploadToken: _string(j, 'uploadToken'),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'platform': platform,
        'accountId': accountId,
        'status': status.wireName,
        'expiresAt': expiresAt?.millisecondsSinceEpoch,
        'login': login?.toJson(),
        'relay': relay?.toJson(),
        'oauth': oauth?.toJson(),
        'uploadToken': uploadToken,
      };

  @override
  String toString() => 'ConnectSession(id: $id, platform: $platform, status: ${status.wireName})';
}

/// Why a device cannot route the login through the relay ([CrosslyConnect.canProxy]).
enum CanProxyReason {
  iosTooOld('ios_too_old'),
  androidNoProxyOverride('android_no_proxy_override'),
  unsupported('unsupported');

  const CanProxyReason(this.wireName);
  final String wireName;

  /// The native capability reason, in the public vocabulary.
  static CanProxyReason fromNative(Object? v) {
    switch (v) {
      case 'ios_too_old':
      case 'ios_below_17':
        return iosTooOld;
      case 'android_no_proxy_override':
      case 'android_no_reverse_bypass':
        return androidNoProxyOverride;
      default:
        return unsupported;
    }
  }
}

class CanProxyResult {
  const CanProxyResult.ok()
      : ok = true,
        reason = null;
  const CanProxyResult.no(CanProxyReason this.reason) : ok = false;

  final bool ok;
  final CanProxyReason? reason;

  @override
  String toString() => ok ? 'CanProxyResult(ok)' : 'CanProxyResult(no: ${reason!.wireName})';
}

/// Why [CrosslyConnectView] refused to open (or closed) the login. There is no direct (unproxied) path: every one of
/// these means the seller cannot connect from this device right now.
enum BlockedReason {
  iosTooOld('ios_too_old'),
  androidNoProxyOverride('android_no_proxy_override'),
  unsupported('unsupported'),

  /// The session carries no relay (and is not OAuth), or the login config is missing.
  relayUnavailable('relay_unavailable'),

  /// The native side refused the route (or the relay kept rejecting its credential).
  proxyApplyFailed('proxy_apply_failed'),

  /// The relay token could not be renewed before it expired.
  relayRenewalFailed('relay_renewal_failed');

  const BlockedReason(this.wireName);
  final String wireName;

  static BlockedReason fromCanProxy(CanProxyReason? r) {
    switch (r) {
      case CanProxyReason.iosTooOld:
        return iosTooOld;
      case CanProxyReason.androidNoProxyOverride:
        return androidNoProxyOverride;
      case CanProxyReason.unsupported:
      case null:
        return unsupported;
    }
  }
}

/// How an OAuth session ended, as far as the app can see. The partner's server learns the real outcome from
/// GET /v1/partner/connect-sessions/:id or the `connection.active` webhook.
enum OAuthOutcome {
  /// The auth session returned to the callback URL ([ConnectResultOAuth.url] is it).
  completed('completed'),

  /// The seller closed it.
  dismissed('dismissed'),

  /// Handed to the system browser / a Custom Tab with no way to observe the end.
  opened('opened');

  const OAuthOutcome(this.wireName);
  final String wireName;
}

/// Reported once per session by [CrosslyConnectView.onResult].
sealed class ConnectResult {
  const ConnectResult({required this.sessionId, required this.platform});
  final String sessionId;
  final String platform;
}

/// The signed-in session was handed to Crossly.
final class ConnectResultConnected extends ConnectResult {
  const ConnectResultConnected({
    required super.sessionId,
    required super.platform,
    required this.accountId,
    required this.status,
    required this.cookieCount,
  });

  final String? accountId;

  /// Session status the server answered with (usually `uploaded`; `active` once verified).
  final ConnectSessionStatus status;
  final int cookieCount;

  @override
  String toString() => 'ConnectResult.connected($platform, status: ${status.wireName}, cookies: $cookieCount)';
}

/// The login was not opened, or was closed: the device or the session cannot proxy.
final class ConnectResultBlocked extends ConnectResult {
  const ConnectResultBlocked({required super.sessionId, required super.platform, required this.reason});
  final BlockedReason reason;

  @override
  String toString() => 'ConnectResult.blocked($platform, ${reason.wireName})';
}

/// An OAuth marketplace: the authorize page was opened outside the app.
final class ConnectResultOAuth extends ConnectResult {
  const ConnectResultOAuth({required super.sessionId, required super.platform, required this.outcome, this.url});
  final OAuthOutcome outcome;
  final String? url;

  @override
  String toString() => 'ConnectResult.oauth($platform, ${outcome.wireName})';
}

enum CookieSameSite {
  strict('Strict'),
  lax('Lax'),
  none('None');

  const CookieSameSite(this.wireName);
  final String wireName;

  static CookieSameSite fromRaw(Object? raw) {
    final v = (raw is String ? raw : '').toLowerCase();
    if (v == 'strict') return strict;
    if (v == 'none' || v == 'no_restriction') return none;
    return lax;
  }
}

/// A cookie in the shape POST /v1/partner/connect-sessions/:id/cookies takes.
class UploadCookie {
  const UploadCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.path,
    this.expires,
    this.httpOnly = false,
    this.secure = true,
    this.sameSite = CookieSameSite.lax,
  });

  final String name;
  final String value;
  final String domain;
  final String path;

  /// Epoch milliseconds; null for a session cookie.
  final int? expires;
  final bool httpOnly;
  final bool secure;
  final CookieSameSite sameSite;

  Map<String, dynamic> toJson() => {
        'name': name,
        'value': value,
        'domain': domain,
        'path': path,
        if (expires != null) 'expires': expires,
        'httpOnly': httpOnly,
        'secure': secure,
        'sameSite': sameSite.wireName,
      };

  // Never prints the value.
  @override
  String toString() => 'UploadCookie($name; $domain$path)';
}
