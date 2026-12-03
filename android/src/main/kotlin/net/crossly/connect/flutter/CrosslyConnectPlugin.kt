/*
 * The Android half of crossly_connect (lib/src/platform.dart has the Dart face; mirrors
 * @crossly/connect-react-native's CrosslyConnectModule.kt).
 *
 * androidx.webkit ProxyController.setProxyOverride sets ONE proxy configuration for every WebView in the process.
 * The rule is `http://127.0.0.1:<port>`: an in-app loopback forwarder (LoopbackRelayForwarder.kt) that takes the
 * WebView's plain HTTP CONNECT, opens TLS to the relay itself (system trust, hostname verified, pinned: RelayPins) and
 * sends the relay token as a PREEMPTIVE Proxy-Authorization. The WebView is never pointed at the relay directly:
 * Android WebView cannot authenticate to an HTTPS proxy (no onReceivedHttpAuthRequest,
 * net::ERR_PROXY_AUTH_UNSUPPORTED), and the relay is one. The relay token never reaches the WebView: the forwarder
 * demands its own random per-login loopback credential on every CONNECT (407 otherwise), and the plugin's WebView
 * (CrosslyConnectWebView.kt) answers only that challenge (host 127.0.0.1, the forwarder's realm).
 *
 * Reverse bypass (PROXY_OVERRIDE_REVERSE_BYPASS): only the marketplace's hosts go to the forwarder; everything else in
 * the host app (CDNs, captcha and sign-in providers on other domains) stays direct, as the extension's PAC does. The
 * forwarder refuses any other host anyway (403, the relay's own allowlist rule). Without reverse bypass the WebView
 * counts as unsupported (`android_no_proxy_override`).
 *
 * applyRoute answers Dart only from the override's completion callback, with the forwarder listening; Dart creates
 * the WebView after that. The same relay + hosts again (a renewal) swaps the token in the live forwarder without
 * touching the override; a different route gets a new forwarder (the old one closes once the new override is in
 * effect). clearRoute removes the override, then closes the forwarder and its tunnels. purgeCookies expires the
 * login's cookies in CookieManager and flushes (WebViewCookiePurge.kt). Tokens are only ever in memory.
 */
package net.crossly.connect.flutter

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.webkit.CookieManager
import androidx.browser.customtabs.CustomTabsIntent
import androidx.webkit.CookieManagerCompat
import androidx.webkit.ProxyConfig
import androidx.webkit.ProxyController
import androidx.webkit.WebViewFeature
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor

class CrosslyConnectPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {
  companion object {
    /**
     * The loopback forwarder the override points at (main thread only; one route per process, like the override).
     * CrosslyConnectWebView answers its 407 with its credential.
     */
    internal var forwarder: LoopbackRelayForwarder? = null
  }

  private var channel: MethodChannel? = null
  private var context: Context? = null
  private var activity: Activity? = null
  private val main = Handler(Looper.getMainLooper())

  /** The override's callbacks hop to the main thread, where Flutter results must be answered. */
  private val mainExecutor = Executor { main.post(it) }

  /** Bumped by clearRoute: an apply whose override lands after a clear closes its forwarder instead of keeping it. */
  private var generation = 0

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    context = binding.applicationContext
    channel = MethodChannel(binding.binaryMessenger, "net.crossly.connect/methods").also { it.setMethodCallHandler(this) }
    binding.platformViewRegistry.registerViewFactory(
      "net.crossly.connect/webview",
      CrosslyConnectWebViewFactory(binding.binaryMessenger),
    )
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    // The engine is going away: no login can still be using the forwarder.
    forwarder?.close()
    forwarder = null
    channel?.setMethodCallHandler(null)
    channel = null
    context = null
  }

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    activity = binding.activity
  }

  override fun onDetachedFromActivityForConfigChanges() {
    activity = null
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
    activity = binding.activity
  }

  override fun onDetachedFromActivity() {
    activity = null
  }

  private fun supported(): Boolean =
    WebViewFeature.isFeatureSupported(WebViewFeature.PROXY_OVERRIDE) &&
      WebViewFeature.isFeatureSupported(WebViewFeature.PROXY_OVERRIDE_REVERSE_BYPASS)

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "capability" ->
        if (supported()) result.success(mapOf("supported" to true))
        else result.success(mapOf("supported" to false, "reason" to "android_no_proxy_override"))
      "applyRoute" -> applyRoute(call, result)
      "clearRoute" -> clearRoute(result)
      "readCookies" -> readCookies(call.argument<List<String>>("urls") ?: emptyList(), result)
      "clearCookies" -> {
        val cm = CookieManager.getInstance()
        cm.removeAllCookies {
          cm.flush()
          result.success(null)
        }
      }
      "purgeCookies" -> {
        WebViewCookiePurge.purge(call.argument<List<String>>("urls").orEmpty().filter { it.startsWith("https://", true) })
        result.success(null)
      }
      "openAuthSession" -> openAuthSession(call.argument<String>("url"), result)
      else -> result.notImplemented()
    }
  }

  // ---- route ------------------------------------------------------------------------------------------------------

  private fun applyRoute(call: MethodCall, result: MethodChannel.Result) {
    if (!supported()) {
      result.error("unsupported", "android_no_proxy_override", null)
      return
    }
    val host = call.argument<String>("host").orEmpty()
    val port = call.argument<Int>("port") ?: 443
    val username = call.argument<String>("username").orEmpty().ifEmpty { "crossly" }
    val password = call.argument<String>("password").orEmpty()
    val domains = call.argument<List<String>>("domains").orEmpty().filter { it.isNotBlank() }
    if (host.isEmpty() || password.isEmpty() || domains.isEmpty() || port !in 1..65535) {
      result.error("bad_route", "The relay route is not usable.", null)
      return
    }
    val live = forwarder
    if (live != null && live.matches(host, port, domains)) {
      // A renewal for the same relay and hosts: new tunnels use the new token; the override stays as it is.
      live.updateToken(password)
      result.success(null)
      return
    }
    val next = try {
      LoopbackRelayForwarder(
        relayHost = host,
        relayPort = port,
        hosts = domains,
        token = password,
        username = username,
        onRelayRejected = { main.post { CrosslyConnectWebView.relayRejected() } },
      )
    } catch (e: Exception) {
      result.error("apply_failed", e.message ?: "The forwarder did not start", null)
      return
    }
    val gen = generation
    val builder = ProxyConfig.Builder().addProxyRule(next.proxyRule)
    for (domain in next.hosts) {
      builder.addBypassRule(domain)
      builder.addBypassRule("*.$domain")
    }
    builder.setReverseBypassEnabled(true)
    try {
      // Answer only once the override is in effect: Dart creates the WebView after this returns.
      ProxyController.getInstance().setProxyOverride(builder.build(), mainExecutor) {
        if (gen != generation) {
          next.close() // cleared meanwhile: the clear's own override change follows this one
        } else if (forwarder !== next) {
          forwarder?.close()
          forwarder = next
        }
        result.success(null)
      }
    } catch (e: Exception) {
      next.close()
      result.error("apply_failed", e.message ?: "setProxyOverride failed", null)
    }
  }

  private fun clearRoute(result: MethodChannel.Result) {
    val live = forwarder
    forwarder = null
    generation++
    if (!WebViewFeature.isFeatureSupported(WebViewFeature.PROXY_OVERRIDE)) {
      live?.close()
      result.success(null)
      return
    }
    try {
      // The forwarder closes once no WebView is routed to it any more.
      ProxyController.getInstance().clearProxyOverride(mainExecutor) {
        live?.close()
        result.success(null)
      }
    } catch (e: Exception) {
      live?.close()
      result.error("clear_failed", e.message ?: "clearProxyOverride failed", null)
    }
  }

  // ---- cookies ----------------------------------------------------------------------------------------------------

  /**
   * The WebView's cookies (HttpOnly included) for each URL. With GET_COOKIE_INFO the full Set-Cookie attributes
   * (domain, path, expiry, flags) come back; otherwise CookieManager.getCookie gives name=value pairs only, and Dart
   * takes each as host-only on the URL it was read for.
   */
  private fun readCookies(urls: List<String>, result: MethodChannel.Result) {
    val cm = CookieManager.getInstance()
    val withInfo = WebViewFeature.isFeatureSupported(WebViewFeature.GET_COOKIE_INFO)
    val out = urls.map { url ->
      val cookies: List<Map<String, Any>> =
        try {
          if (withInfo) CookieManagerCompat.getCookieInfo(cm, url).mapNotNull { CookieParser.parseSetCookie(it) }
          else CookieParser.parseCookieHeader(cm.getCookie(url))
        } catch (e: Exception) {
          CookieParser.parseCookieHeader(cm.getCookie(url))
        }
      mapOf("url" to url, "cookies" to cookies)
    }
    result.success(out)
  }

  // ---- OAuth ------------------------------------------------------------------------------------------------------

  /** A Custom Tab (the system browser when no Custom Tabs provider exists). The end is not observable: `opened`. */
  private fun openAuthSession(url: String?, result: MethodChannel.Result) {
    if (url == null || !url.startsWith("https://", ignoreCase = true)) {
      result.error("oauth_failed", "The authorize URL is not https.", null)
      return
    }
    val ctx: Context = activity ?: context ?: run {
      result.error("oauth_failed", "No context to open the page from.", null)
      return
    }
    val uri = Uri.parse(url)
    try {
      val tab = CustomTabsIntent.Builder().setShowTitle(true).build()
      if (ctx !is Activity) tab.intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
      tab.launchUrl(ctx, uri)
      result.success(mapOf("type" to "opened"))
    } catch (e: ActivityNotFoundException) {
      try {
        val view = Intent(Intent.ACTION_VIEW, uri)
        if (ctx !is Activity) view.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ctx.startActivity(view)
        result.success(mapOf("type" to "opened"))
      } catch (e2: Exception) {
        result.error("oauth_failed", "No browser to open the page.", null)
      }
    }
  }
}
