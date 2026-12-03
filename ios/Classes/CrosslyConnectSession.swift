//
// One marketplace login = one CrosslyConnectSession = one brand-new WKWebsiteDataStore + one loopback forwarder
// (ConnectLoopbackForwarder.swift: the WebView never talks to the relay, because WKWebView proxy auth is unreliable).
//
// WebKit bug 316948 (fixed in WebKit main 2026-10-19, not in shipped iOS 17/18): a WKWebsiteDataStore keeps reusing
// its connection pool after proxyConfigurations change, so a store that already connected to a host (e.g.
// WKWebsiteDataStore.default(), shared by every WebView in the partner's app) sends that host's requests DIRECT,
// bypassing the proxy.
//
// The invariant: the forwarder is listening (.ready) and the store's proxyConfigurations point at it BEFORE any
// WKWebView exists; at most ONE WKWebView is ever built on the store (claim()); the store's proxy never changes after
// that (a renewal only swaps the token inside the forwarder, and only for the same relay: anything else, Dart closes
// the view, ends the session and begins a new one); and the store and the forwarder are dropped when the login ends.
// No API takes a store from outside, so the default store (or any store with connection history) never reaches a
// login.
//
// Main thread only (Flutter method calls and platform-view creation run there).
//
import Network
import WebKit

final class CrosslyConnectSession {
  let store: WKWebsiteDataStore
  let forwarder: ConnectLoopbackForwarder
  let host: String
  let port: Int
  let domains: Set<String>
  /// A WKWebView was built on the store: it has (or may have) connection history from then on.
  private(set) var used = false

  init(store: WKWebsiteDataStore, forwarder: ConnectLoopbackForwarder, host: String, port: Int, domains: Set<String>) {
    self.store = store
    self.forwarder = forwarder
    self.host = host
    self.port = port
    self.domains = domains
  }

  /// The one WebView this store will ever have; false = refuse to build (it already had one).
  func claim() -> Bool {
    if used { return false }
    used = true
    return true
  }

  /// Same relay (host, port) and same proxied domains: only the token may change, inside the forwarder. A domain
  /// added later could already hold a DIRECT connection in this store's pool, so a different set is a different route.
  func sameRelay(_ route: CrosslyConnectRouteArgs) -> Bool {
    route.host.lowercased() == host && route.port == port
      && Set(ConnectForwarderRules.normalize(hosts: route.domains)) == domains
  }
}

/// The route as Dart sends it (NativeRoute.toChannel()).
struct CrosslyConnectRouteArgs {
  let host: String
  let port: Int
  let username: String
  let password: String
  let domains: [String]

  init(_ args: [String: Any]) {
    host = args["host"] as? String ?? ""
    port = (args["port"] as? NSNumber)?.intValue ?? 443
    username = args["username"] as? String ?? ""
    password = args["password"] as? String ?? ""
    domains = args["domains"] as? [String] ?? []
  }
}

enum CrosslyConnectSessionError: Error {
  case badRoute
  case noSession
  case forwarder
}

enum CrosslyConnectSessions {
  private static var sessions: [String: CrosslyConnectSession] = [:]

  /// Starts the session's forwarder and, once it listens, creates a fresh non-persistent store pointed at it; `done`
  /// gets the session id (main queue). Throws for a route that is not usable.
  @available(iOS 17.0, *)
  static func begin(_ route: CrosslyConnectRouteArgs, _ done: @escaping (Result<String, Error>) -> Void) throws {
    guard let forwarder = ConnectLoopbackForwarder(
      relayHost: route.host, relayPort: route.port, username: route.username, token: route.password,
      hosts: route.domains
    ) else {
      throw CrosslyConnectSessionError.badRoute
    }
    forwarder.start { port in
      guard let port, let proxy = ConnectLoopbackForwarder.proxyConfiguration(port: port, domains: forwarder.hosts)
      else {
        forwarder.stop()
        done(.failure(CrosslyConnectSessionError.forwarder))
        return
      }
      // A NEW store per login: nothing has ever connected through it. Its proxy is the forwarder, set before the
      // view exists.
      let store = WKWebsiteDataStore.nonPersistent()
      store.proxyConfigurations = [proxy]
      let id = UUID().uuidString
      sessions[id] = CrosslyConnectSession(
        store: store,
        forwarder: forwarder,
        host: forwarder.relayHost,
        port: forwarder.relayPort,
        domains: Set(forwarder.hosts)
      )
      done(.success(id))
    }
  }

  /// true = the new token is in the forwarder (new tunnels use it, open ones continue); false = a different relay or
  /// domain set (end and begin anew).
  static func renew(_ id: String, _ route: CrosslyConnectRouteArgs) throws -> Bool {
    guard let session = sessions[id] else { throw CrosslyConnectSessionError.noSession }
    guard session.sameRelay(route), !route.password.isEmpty else { return false }
    session.forwarder.setToken(route.password)
    return true
  }

  static func session(_ id: String) -> CrosslyConnectSession? {
    sessions[id]
  }

  /// The login is over: the forwarder stops now (every tunnel closes); the store (and its cookies, already uploaded)
  /// goes when the last WebView holding it does.
  static func end(_ id: String) {
    sessions.removeValue(forKey: id)?.forwarder.stop()
  }
}
