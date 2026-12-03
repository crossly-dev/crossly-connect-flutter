//
// The plugin's own WKWebView (platform view `net.crossly.connect/webview`), built on the login session's own store
// (creation param `session`, from applyRoute): a brand-new non-persistent store with the relay route already set
// (CrosslyConnectSession.swift says why never the default store). A session that does not exist or already had a
// WebView is refused: the view stays blank, loads nothing, and answers `attached` with false (Dart blocks the login).
//
// Per-view channel `net.crossly.connect/webview_<id>`:
//   Dart -> native   attached, userAgent, setRelay { host, username, password }, close
//   native -> Dart   urlChanged { url } (every URL change, history API included), loadingChanged { loading },
//                    relayAuthRejected (the relay answered the session's forwarder with a 407: the token)
//
// Navigation: only http(s), about:, data: and blob: load; anything else (app links, custom schemes) is refused so the
// login cannot leave the proxied WebView. New-window links load in this view. After `close` nothing loads.
//
// Proxy auth: none here. The store's proxy is the session's loopback forwarder (ConnectLoopbackForwarder.swift), which
// authenticates to the relay itself, preemptively; WebKit never sees a relay challenge. `setRelay` is accepted and
// ignored on iOS (the token reaches the forwarder through renewRoute); a proxy challenge, which the forwarder never
// sends, is cancelled.
//
import Flutter
import UIKit
import WebKit

final class CrosslyConnectWebViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    CrosslyConnectWebView(frame: frame, viewId: viewId, args: args as? [String: Any] ?? [:], messenger: messenger)
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }
}

final class CrosslyConnectWebView: NSObject, FlutterPlatformView, WKNavigationDelegate, WKUIDelegate {
  private let webView: WKWebView
  private let channel: FlutterMethodChannel
  private var closed = false
  /// Built on a fresh session store it claimed; false = refused, nothing ever loads.
  private let attached: Bool
  private var observations: [NSKeyValueObservation] = []

  init(frame: CGRect, viewId: Int64, args: [String: Any], messenger: FlutterBinaryMessenger) {
    let config = WKWebViewConfiguration()
    // The login session's store: brand new, route already on it, claimed by this view only. Never the default store
    // (or any store that already connected): a refused view gets an empty store of its own and loads nothing.
    let session = (args["session"] as? String).flatMap(CrosslyConnectSessions.session)
    attached = session?.claim() ?? false
    config.websiteDataStore = attached ? session!.store : WKWebsiteDataStore.nonPersistent()
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    webView = WKWebView(frame: frame, configuration: config)
    channel = FlutterMethodChannel(name: "net.crossly.connect/webview_\(viewId)", binaryMessenger: messenger)
    super.init()

    if let ua = args["userAgent"] as? String, !ua.isEmpty {
      webView.customUserAgent = ua
    }
    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.allowsBackForwardNavigationGestures = true

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      self.handle(call, result)
    }
    if attached, let session {
      // The relay refused the forwarder's token: Dart renews (or blocks the login).
      session.forwarder.onRelayRefused { [weak self] status in
        guard let self = self, !self.closed, status == 407 else { return }
        self.channel.invokeMethod("relayAuthRejected", arguments: nil)
      }
    }
    observations = [
      webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
        guard let self = self, !self.closed, let url = wv.url?.absoluteString else { return }
        self.channel.invokeMethod("urlChanged", arguments: ["url": url])
      },
      webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
        self?.channel.invokeMethod("loadingChanged", arguments: ["loading": wv.isLoading])
      },
    ]

    if !attached {
      closed = true // refused: decidePolicyFor cancels every navigation
    } else if let raw = args["url"] as? String, let url = URL(string: raw), Self.loadable(url) {
      webView.load(URLRequest(url: url))
    }
  }

  deinit {
    observations.forEach { $0.invalidate() }
    channel.setMethodCallHandler(nil)
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    webView.stopLoading()
  }

  func view() -> UIView { webView }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "attached":
      result(attached)
    case "userAgent":
      if let ua = webView.customUserAgent, !ua.isEmpty {
        result(ua)
      } else {
        webView.evaluateJavaScript("navigator.userAgent") { value, _ in result(value as? String) }
      }
    case "setRelay":
      // Android answers the relay's 407 with it; on iOS the forwarder holds the token (renewRoute updates it).
      result(nil)
    case "close":
      // Sent by Dart before it clears the route: nothing may load from here on (page timers included).
      closed = true
      webView.stopLoading()
      webView.loadHTMLString("", baseURL: nil)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  static func loadable(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    return ["http", "https", "about", "data", "blob"].contains(scheme)
  }

  // MARK: WKNavigationDelegate

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    if closed {
      // Only the about:blank that replaces the page on close.
      decisionHandler(navigationAction.request.url?.scheme?.lowercased() == "about" ? .allow : .cancel)
      return
    }
    guard let url = navigationAction.request.url, Self.loadable(url) else {
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }

  func webView(
    _ webView: WKWebView,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.isProxy() else {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    // The only proxy is the loopback forwarder, which never challenges: never hand anything a credential.
    completionHandler(.cancelAuthenticationChallenge, nil)
  }

  // MARK: WKUIDelegate

  /// target=_blank / window.open: load in this (proxied) view instead of a new window or the system browser.
  func webView(
    _ webView: WKWebView,
    createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if !closed, navigationAction.targetFrame == nil, let url = navigationAction.request.url, Self.loadable(url) {
      webView.load(navigationAction.request)
    }
    return nil
  }
}
