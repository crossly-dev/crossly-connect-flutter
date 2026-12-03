// Which URLs to read the WebView's cookie store for, and its cookies in the upload shape. Pure (no channel), so it is
// unit-tested; platform.dart does the reading.
import 'models.dart';

/// A raw cookie as the native store returns it.
class JarCookie {
  const JarCookie({
    required this.name,
    required this.value,
    this.domain,
    this.path,
    this.expires,
    this.secure,
    this.httpOnly,
    this.sameSite,
  });

  final String name;
  final String value;
  final String? domain;
  final String? path;

  /// Epoch ms, seconds or an ISO string (anything [timestampToMs] reads).
  final Object? expires;
  final bool? secure;
  final bool? httpOnly;
  final String? sameSite;

  factory JarCookie.fromChannel(Map<Object?, Object?> m) {
    String? s(String k) => m[k] is String ? m[k] as String : null;
    bool? b(String k) => m[k] is bool ? m[k] as bool : null;
    return JarCookie(
      name: s('name') ?? '',
      value: s('value') ?? '',
      domain: s('domain'),
      path: s('path'),
      expires: m['expires'],
      secure: b('secure'),
      httpOnly: b('httpOnly'),
      sameSite: s('sameSite'),
    );
  }
}

/// The cookies read for one URL.
class JarRead {
  const JarRead(this.url, this.cookies);
  final String url;
  final List<JarCookie> cookies;
}

final _schemeHost = RegExp(r'^[a-z][a-z0-9+.-]*://([^/?#:]+)');

/// `https://www.mercari.com/login/` / `.poshmark.com` / `depop.com` -> the bare host.
String hostOf(String entry) {
  final s = entry.trim().toLowerCase();
  final m = _schemeHost.firstMatch(s);
  final host = m != null ? m.group(1)! : s.split(RegExp(r'[/?#:]')).first;
  return host.replaceFirst(RegExp(r'^\.+'), '');
}

/// Whether a cookie's domain sits on (or under) one of the session's cookie domains.
bool domainAllowed(String cookieDomain, List<String> cookieDomains) {
  final d = hostOf(cookieDomain);
  return cookieDomains.any((entry) {
    final allowed = hostOf(entry);
    return allowed.isNotEmpty && (d == allowed || d.endsWith('.$allowed'));
  });
}

/// The origins to read: one per cookie domain, plus the login page's own origin (host-only cookies such as Mercari's
/// on www.mercari.com only come back for their exact host). Deduped, https.
List<String> cookieUrls(ConnectSessionLogin login) {
  final hosts = <String>{};
  for (final d in login.cookieDomains) {
    final h = hostOf(d);
    if (h.isNotEmpty) hosts.add(h);
  }
  final loginHost = hostOf(login.url);
  if (loginHost.isNotEmpty && domainAllowed(loginHost, login.cookieDomains)) hosts.add(loginHost);
  return [for (final h in hosts) 'https://$h'];
}

/// The store's cookies for every URL, in the upload shape: deduped on (name, domain, path), restricted to the
/// session's cookie domains, a cookie without a domain taken as host-only on the URL it was read for.
List<UploadCookie> toUploadCookies(List<JarRead> read, List<String> cookieDomains) {
  final out = <String, UploadCookie>{};
  for (final r in read) {
    final urlHost = hostOf(r.url);
    for (final c in r.cookies) {
      if (c.name.isEmpty) continue;
      final domain = (c.domain ?? '').trim().isNotEmpty ? c.domain!.trim() : urlHost;
      if (!domainAllowed(domain, cookieDomains)) continue;
      final path = (c.path ?? '').isNotEmpty ? c.path! : '/';
      final key = '${c.name}\u0000${domain.toLowerCase()}\u0000$path';
      if (out.containsKey(key)) continue;
      out[key] = UploadCookie(
        name: c.name,
        value: c.value,
        domain: domain,
        path: path,
        expires: timestampToMs(c.expires),
        httpOnly: c.httpOnly ?? false,
        secure: c.secure ?? true,
        sameSite: CookieSameSite.fromRaw(c.sameSite),
      );
    }
  }
  return out.values.toList(growable: false);
}
