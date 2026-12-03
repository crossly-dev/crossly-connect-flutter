/*
 * The plugin's own android.webkit.WebView (platform view `net.crossly.connect/webview`). It shares the process-wide
 * ProxyController override and CookieManager with every WebView in the app; what it adds over a stock WebView is the
 * loopback forwarder's 407, answered here with the forwarder's own per-login credential and ONLY for host 127.0.0.1
 * with the forwarder's realm (LoopbackRelayForwarder.answersChallenge). The relay token never reaches this view: the
 * forwarder holds it. Every other HTTP auth challenge is cancelled.
 *
 * Per-view channel `net.crossly.connect/webview_<id>`:
 *   Dart -> native   userAgent, setRelay (accepted for the Dart API; ignored on Android), close
 *   native -> Dart   urlChanged { url } (navigations and history API), loadingChanged { loading }, relayAuthRejected
 *                    (the relay refused the token several times in a row; reported by the forwarder)
 *
 * Navigation: only http(s), about:, data: and blob: load; intent:, app links and custom schemes are refused so the
 * login cannot leave the proxied WebView. setSupportMultipleWindows(false) keeps target=_blank in this view. After
 * `close` (sent by Dart before it clears the route) nothing loads and the page is replaced by about:blank.
 */
package net.crossly.connect.flutter

import android.content.Context
import android.graphics.Bitmap
import android.view.View
import android.webkit.CookieManager
import android.webkit.HttpAuthHandler
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

class CrosslyConnectWebViewFactory(private val messenger: BinaryMessenger) :
  PlatformViewFactory(StandardMessageCodec.INSTANCE) {
  override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
    CrosslyConnectWebView(context, viewId, (args as? Map<*, *>) ?: emptyMap<String, Any>(), messenger)
}

class CrosslyConnectWebView(
  context: Context,
  viewId: Int,
  args: Map<*, *>,
  messenger: BinaryMessenger,
) : PlatformView, MethodChannel.MethodCallHandler {
  private val channel = MethodChannel(messenger, "net.crossly.connect/webview_$viewId")
  private val webView = WebView(context)
  private var closed = false
  private var destroyed = false

  init {
    webView.settings.apply {
      javaScriptEnabled = true
      domStorageEnabled = true
      javaScriptCanOpenWindowsAutomatically = false
      setSupportMultipleWindows(false)
      (args["userAgent"] as? String)?.takeIf { it.isNotBlank() }?.let { userAgentString = it }
    }
    CookieManager.getInstance().apply {
      setAcceptCookie(true)
      setAcceptThirdPartyCookies(webView, true)
    }
    webView.webViewClient = Client()
    webView.webChromeClient = WebChromeClient()
    channel.setMethodCallHandler(this)
    live.add(this)
    (args["url"] as? String)?.takeIf { loadable(it) }?.let { webView.loadUrl(it) }
  }

  override fun getView(): View = webView

  override fun dispose() {
    closed = true
    destroyed = true
    live.remove(this)
    channel.setMethodCallHandler(null)
    webView.stopLoading()
    webView.destroy()
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "userAgent" -> result.success(if (destroyed) null else webView.settings.userAgentString)
      // The relay credential lives in the loopback forwarder (the plugin's applyRoute swaps it), never in the view.
      "setRelay" -> result.success(null)
      "close" -> {
        closed = true
        if (!destroyed) {
          webView.stopLoading()
          webView.loadUrl("about:blank")
        }
        result.success(null)
      }
      else -> result.notImplemented()
    }
  }

  private fun send(method: String, args: Any?) {
    if (!destroyed) channel.invokeMethod(method, args)
  }

  private inner class Client : WebViewClient() {
    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
      closed || !loadable(request.url.toString())

    @Deprecated("Pre-API-24 path")
    override fun shouldOverrideUrlLoading(view: WebView, url: String): Boolean = closed || !loadable(url)

    override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
      if (closed) return
      send("loadingChanged", mapOf("loading" to true))
      send("urlChanged", mapOf("url" to url))
    }

    override fun onPageFinished(view: WebView, url: String) {
      if (closed) return
      send("loadingChanged", mapOf("loading" to false))
    }

    override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) {
      if (!closed) send("urlChanged", mapOf("url" to url))
    }

    override fun onReceivedHttpAuthRequest(view: WebView, handler: HttpAuthHandler, host: String?, realm: String?) {
      // Only the loopback forwarder's own 407 (host 127.0.0.1, its realm) gets its per-login credential.
      val forwarder = CrosslyConnectPlugin.forwarder
      if (!closed && forwarder != null && forwarder.answersChallenge(host, realm)) {
        handler.proceed(forwarder.loopbackUsername, forwarder.loopbackPassword)
      } else {
        handler.cancel()
      }
    }
  }

  companion object {
    /** Live views (main thread): told when the forwarder reports the relay refusing the token. */
    private val live = mutableSetOf<CrosslyConnectWebView>()

    fun relayRejected() {
      for (v in live.toList()) if (!v.closed) v.send("relayAuthRejected", null)
    }

    fun loadable(url: String): Boolean {
      val scheme = url.substringBefore(':', "").lowercase()
      return scheme == "http" || scheme == "https" || scheme == "about" || scheme == "data" || scheme == "blob"
    }
  }
}
