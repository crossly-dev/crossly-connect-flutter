// Relay route helpers: the renewal schedule and the native route. Pure, unit-tested.
import 'models.dart';

/// Renew this long before the token expires (a login that outlasts the 15-minute token).
const Duration renewBefore = Duration(minutes: 3);

/// Never renew more often than this (a clock-skewed or already-short token must not loop).
const Duration minRenewDelay = Duration(seconds: 30);

/// How long from [now] until the route should be renewed. An unreadable expiry renews after [minRenewDelay].
Duration renewDelay(DateTime? expiresAt, {DateTime? now}) {
  if (expiresAt == null) return minRenewDelay;
  final at = expiresAt.difference(now ?? DateTime.now()) - renewBefore;
  return at > minRenewDelay ? at : minRenewDelay;
}

/// Whether a route is too close to expiry to apply as is (renew it first).
bool needsRenewalNow(DateTime? expiresAt, {DateTime? now}) {
  if (expiresAt == null) return true;
  return expiresAt.difference(now ?? DateTime.now()) <= minRenewDelay;
}

/// The route the native side applies.
class NativeRoute {
  const NativeRoute({
    required this.host,
    required this.port,
    required this.username,
    required this.password,
    required this.domains,
  });

  final String host;
  final int port;
  final String username;

  /// The relay token. A secret: crosses the method channel only.
  final String password;
  final List<String> domains;

  Map<String, Object> toChannel() =>
      {'host': host, 'port': port, 'username': username, 'password': password, 'domains': domains};

  @override
  bool operator ==(Object other) =>
      other is NativeRoute &&
      other.host == host &&
      other.port == port &&
      other.username == username &&
      other.password == password &&
      other.domains.length == domains.length &&
      Iterable<int>.generate(domains.length).every((i) => other.domains[i] == domains[i]);

  @override
  int get hashCode => Object.hash(host, port, username, password, Object.hashAll(domains));

  @override
  String toString() => 'NativeRoute($host:$port, $domains)';
}

/// The route the native side applies; null when the relay is not usable (no direct fallback exists).
NativeRoute? nativeRouteOf(ConnectSessionRelay? relay) {
  // Only TLS-to-relay is supported: a plain-HTTP proxy would put the token on the network in clear.
  if (relay == null || relay.scheme != 'https') return null;
  final domains = <String>{};
  for (final h in relay.hosts) {
    final d = h.trim().toLowerCase().replaceFirst(RegExp(r'^\*?\.'), '');
    if (d.isNotEmpty) domains.add(d);
  }
  if (relay.host.isEmpty || relay.password.isEmpty || domains.isEmpty) return null;
  return NativeRoute(
    host: relay.host,
    port: relay.port > 0 ? relay.port : 443,
    username: relay.username.isNotEmpty ? relay.username : 'crossly',
    password: relay.password,
    domains: List.unmodifiable(domains),
  );
}
