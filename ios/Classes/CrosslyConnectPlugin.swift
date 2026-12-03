//
// The iOS half of crossly_connect (lib/src/platform.dart has the Dart face; mirrors
// @crossly/connect-react-native's ios/CrosslyConnectModule.swift).
//
// iOS 17 added WKWebsiteDataStore.proxyConfigurations, taking Network framework ProxyConfigurations. The WebView does
// NOT talk to the relay: WKWebView proxy auth is unreliable (WebKit bug 264309, Proxy-Authorization not sent even
// after a 407; Apple DTS forum 759417; HTTPS-proxy fixes only in iOS 18). Each login runs an in-app LOOPBACK
// FORWARDER (ConnectLoopbackForwarder.swift): the store's proxy is a plain HTTP CONNECT proxy on 127.0.0.1:<random
// port>, no TLS, no credential; the forwarder opens TLS to the relay itself and sends the token preemptively
// (`Proxy-Authorization: Basic`), for the session's marketplace hosts on 443 only.
//
// ONE FRESH STORE PER LOGIN, never the default store (CrosslyConnectSession.swift: WebKit bug 316948, a used store
// keeps its connection pool after a proxy change, so hosts it already reached go DIRECT):
//   applyRoute   starts the forwarder and, once it listens, a brand-new WKWebsiteDataStore.nonPersistent() proxied
//                through it; returns its session id. Dart passes it to the WebView (CrosslyConnectWebView.swift
//                builds the one WKWebView on it), so the view never exists before the listener is ready.
//   renewRoute   a new token for the SAME relay (host, port, domains) goes into the forwarder (new tunnels use it,
//                open ones continue); anything else returns false, and Dart closes the view, ends the session and
//                begins a new one.
//   readCookies / clearCookies   that session's store, never the default store.
//   clearRoute   ends the session: the forwarder stops, the store and its cookies go.
//
// Deliberate settings:
//   matchDomains   = the relay's hosts: only the marketplace's hosts go to the forwarder (it, like the relay, refuses
//                  every other host with a 403). The rest (CDNs, captcha, the host app's own web traffic) stays
//                  direct, as the extension's PAC does: routing ALL of the store's traffic to a forwarder that refuses
//                  third-party hosts would break those pages, and forwarding them anywhere but the relay is not allowed.
//   allowFailover  false: if the forwarder is unreachable the login FAILS, it never falls back to the phone's IP.
//
// UNVERIFIED ON A DEVICE: that matchDomains matches by suffix (www.depop.com for depop.com), and that WebKit's
// networking process reaches the app's 127.0.0.1 listener with no local-network prompt.
//
import AuthenticationServices
import Flutter
import Network
import UIKit
import WebKit

public final class CrosslyConnectPlugin: NSObject, FlutterPlugin {
  /// The running ASWebAuthenticationSession (kept alive until it completes).
  private var authSession: ASWebAuthenticationSession?
  private let anchor = CrosslyConnectPresentationAnchor()

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "net.crossly.connect/methods", binaryMessenger: registrar.messenger())
    let instance = CrosslyConnectPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.register(
      CrosslyConnectWebViewFactory(messenger: registrar.messenger()),
      withId: "net.crossly.connect/webview"
    )
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "capability":
      if #available(iOS 17.0, *) {
        result(["supported": true])
      } else {
        result(["supported": false, "reason": "ios_too_old"])
      }
    case "applyRoute":
      applyRoute(args, result)
    case "renewRoute":
      renewRoute(args, result)
    case "clearRoute":
      if let session = args["session"] as? String {
        CrosslyConnectSessions.end(session)
      }
      result(nil)
    case "readCookies":
      guard let store = (args["session"] as? String).flatMap(CrosslyConnectSessions.session)?.store else {
        result(FlutterError(code: "no_session", message: "The login session has ended.", details: nil))
        return
      }
      readCookies(store, args["urls"] as? [String] ?? [], result)
    case "clearCookies":
      // A fresh session store has nothing to clear; no session = nothing to sign out of.
      guard let store = (args["session"] as? String).flatMap(CrosslyConnectSessions.session)?.store else {
        result(nil)
        return
      }
      store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { result(nil) }
    case "openAuthSession":
      openAuthSession(args, result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: route

  private func applyRoute(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard #available(iOS 17.0, *) else {
      result(FlutterError(code: "unsupported", message: "ios_too_old", details: nil))
      return
    }
    do {
      // The forwarder listens, then a brand-new store proxied through it: the WebView Dart creates next is built on it.
      try CrosslyConnectSessions.begin(CrosslyConnectRouteArgs(args)) { outcome in
        switch outcome {
        case .success(let id):
          result(id)
        case .failure:
          result(FlutterError(code: "bad_route", message: "The relay route could not be started.", details: nil))
        }
      }
    } catch {
      result(FlutterError(code: "bad_route", message: "The relay route is not usable.", details: nil))
    }
  }

  private func renewRoute(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard #available(iOS 17.0, *) else {
      result(FlutterError(code: "unsupported", message: "ios_too_old", details: nil))
      return
    }
    guard let session = args["session"] as? String, let route = args["route"] as? [String: Any] else {
      result(FlutterError(code: "no_session", message: "The login session has ended.", details: nil))
      return
    }
    do {
      result(try CrosslyConnectSessions.renew(session, CrosslyConnectRouteArgs(route)))
    } catch CrosslyConnectSessionError.noSession {
      result(FlutterError(code: "no_session", message: "The login session has ended.", details: nil))
    } catch {
      result(FlutterError(code: "bad_route", message: "The relay route is not usable.", details: nil))
    }
  }

  // MARK: cookies

  /// Every cookie of the login session's store (HttpOnly included) that belongs to each URL's host: domain cookies
  /// covering it, and host-only cookies on it or under it. Dart narrows them to the session's cookie domains again.
  private func readCookies(_ store: WKWebsiteDataStore, _ urls: [String], _ result: @escaping FlutterResult) {
    store.httpCookieStore.getAllCookies { cookies in
      let out: [[String: Any]] = urls.map { url in
        let host = URL(string: url)?.host?.lowercased() ?? ""
        let matching = host.isEmpty ? [] : cookies.filter { c in
          let d = c.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
          return !d.isEmpty && (host == d || host.hasSuffix("." + d) || d.hasSuffix("." + host))
        }
        return ["url": url, "cookies": matching.map(Self.cookieDict)]
      }
      result(out)
    }
  }

  private static func cookieDict(_ c: HTTPCookie) -> [String: Any] {
    var d: [String: Any] = [
      "name": c.name,
      "value": c.value,
      "domain": c.domain,
      "path": c.path,
      "secure": c.isSecure,
      "httpOnly": c.isHTTPOnly,
    ]
    if let expires = c.expiresDate {
      d["expires"] = Int64(expires.timeIntervalSince1970 * 1000)
    }
    if let policy = c.sameSitePolicy {
      d["sameSite"] = policy.rawValue
    }
    return d
  }

  // MARK: OAuth

  private func openAuthSession(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard let raw = args["url"] as? String, let url = URL(string: raw), url.scheme?.lowercased() == "https" else {
      result(FlutterError(code: "oauth_failed", message: "The authorize URL is not https.", details: nil))
      return
    }
    guard let scheme = args["callbackScheme"] as? String, !scheme.isEmpty else {
      // No callback scheme: hand the page to the system browser; the server learns the outcome.
      UIApplication.shared.open(url, options: [:]) { ok in
        if ok {
          result(["type": "opened"])
        } else {
          result(FlutterError(code: "oauth_failed", message: "Could not open the browser.", details: nil))
        }
      }
      return
    }
    let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { [weak self] callback, error in
      self?.authSession = nil
      if let callback = callback {
        result(["type": "success", "url": callback.absoluteString])
      } else if let e = error as? ASWebAuthenticationSessionError, e.code == .canceledLogin {
        result(["type": "dismissed"])
      } else {
        result(FlutterError(code: "oauth_failed", message: error?.localizedDescription ?? "Auth session failed.", details: nil))
      }
    }
    session.presentationContextProvider = anchor
    session.prefersEphemeralWebBrowserSession = (args["preferEphemeral"] as? Bool) ?? false
    authSession = session
    if !session.start() {
      authSession = nil
      result(FlutterError(code: "oauth_failed", message: "The auth session did not start.", details: nil))
    }
  }
}

final class CrosslyConnectPresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
    return windows.first { $0.isKeyWindow } ?? windows.first ?? ASPresentationAnchor()
  }
}
