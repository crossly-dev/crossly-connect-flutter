// CrosslyConnectView(session: ..., onResult: ...): signs a seller in to a marketplace inside a WebView whose
// marketplace traffic goes through the seller's own Crossly proxy (via the relay), and hands the resulting session to
// Crossly. Headless: it draws only the WebView; every other pixel comes from the partner's builders.
//
// Order (the invariant is "no marketplace login ever leaves from a non-proxy IP"):
//   1. OAuth session (`session.oauth`): open the authorize URL in an auth session / the system browser, report. Done.
//   2. canProxy(); no relay, or a device that cannot proxy -> `blocked`, the WebView is never created.
//   3. Renew the relay first if it is about to expire, apply it natively (awaited until in effect), optionally clear
//      the WebView's cookies. iOS: "apply" begins a login session, a brand-new data store with the route set before
//      its one WebView exists (never the default store: WebKit bug 316948 lets a used store bypass a proxy change for
//      hosts it already reached); the cookies are read from that store.
//   4. Create the WebView on `session.login.url`. Each URL change is tested against `loggedInMatchers`; on a match
//      (or the partner's "I'm signed in" control) read the cookies of `cookieDomains` and POST them with the upload
//      token.
//   5. Renew the relay 3 minutes before each expiry; a failed renewal closes the WebView (`blocked`). iOS: a renewal
//      onto a different relay closes the WebView, ends its session and recreates both on a new one.
//   6. Dispose / blocked / done: the WebView is closed first, then the proxy route is cleared (iOS: session ended).
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

import 'api.dart';
import 'cookies.dart' show cookieUrls;
import 'crossly_connect.dart';
import 'exception.dart';
import 'login_matchers.dart';
import 'models.dart';
import 'platform.dart';
import 'relay.dart';
import 'web_view.dart';

enum CrosslyConnectPhase { preparing, login, blocked, done }

/// What the partner's controls (built under the WebView) get.
class CrosslyConnectControlsState {
  const CrosslyConnectControlsState({
    required this.currentUrl,
    required this.loggedInDetected,
    required this.uploading,
    required this.pageLoading,
    required this.confirmLoggedIn,
  });

  /// The page the WebView is on.
  final String currentUrl;

  /// A URL matched `loggedInMatchers` (an upload follows unless `autoDetect` is off).
  final bool loggedInDetected;

  /// Cookies are being read / uploaded.
  final bool uploading;

  /// A page is loading in the WebView.
  final bool pageLoading;

  /// Upload the session now: the "I'm signed in" button, for when detection misses.
  final VoidCallback confirmLoggedIn;
}

typedef CrosslyConnectErrorCallback = void Function(CrosslyConnectException error, bool auto);
typedef CrosslyConnectBlockedBuilder = Widget Function(BuildContext context, BlockedReason reason);
typedef CrosslyConnectControlsBuilder = Widget Function(BuildContext context, CrosslyConnectControlsState state);
typedef CrosslyConnectCompleteBuilder = Widget Function(BuildContext context, ConnectResult result);

class CrosslyConnectView extends StatefulWidget {
  const CrosslyConnectView({
    super.key,
    required this.session,
    required this.onResult,
    this.onError,
    this.blockedBuilder,
    this.loadingBuilder,
    this.controlsBuilder,
    this.completeBuilder,
    this.clearCookiesFirst = false,
    this.autoDetect = true,
    this.settle = const Duration(milliseconds: 1500),
    this.openAuthSession,
    this.oauthCallbackUrlScheme,
    this.userAgent,
    this.apiBaseUrl,
    this.httpClient,
  });

  /// The ConnectSession your server got from POST /v1/partner/sellers/:id/connect-sessions. A new `id` starts over.
  final ConnectSession session;

  /// Called once per session: connected, blocked, or the OAuth outcome.
  final ValueChanged<ConnectResult> onResult;

  /// Recoverable problems (an upload that failed, no cookies yet, a renewal that failed). `auto` = from detection.
  final CrosslyConnectErrorCallback? onError;

  /// Shown instead of the login when the device or the session cannot proxy. No direct login exists.
  final CrosslyConnectBlockedBuilder? blockedBuilder;

  /// Shown while preparing the route, over the WebView while a page loads, and while an OAuth page is open.
  final WidgetBuilder? loadingBuilder;

  /// Built under the WebView: your own header/footer/"I'm signed in" control.
  final CrosslyConnectControlsBuilder? controlsBuilder;

  /// Shown after the session was handed over (the WebView is gone by then).
  final CrosslyConnectCompleteBuilder? completeBuilder;

  /// Sign the WebView out of every site first (a login for a NEW account). Clears the plugin WebView's whole jar.
  final bool clearCookiesFirst;

  /// Upload as soon as a URL matches `loggedInMatchers`. Default true.
  final bool autoDetect;

  /// Wait after a logged-in match before reading cookies (some land on the redirect's first XHR). Default 1.5 s.
  final Duration settle;

  /// OAuth sessions: open the authorize URL your own way. Default: the plugin's native opener.
  final OpenAuthSession? openAuthSession;

  /// OAuth sessions, iOS: the callback scheme your app handles; with it the page opens in an
  /// ASWebAuthenticationSession (outcome `completed` / `dismissed`), without it in the system browser (`opened`).
  /// Android always opens a Custom Tab (`opened`).
  final String? oauthCallbackUrlScheme;

  /// WebView user agent override (also what is reported to Crossly). Default: the WebView's own.
  final String? userAgent;

  /// Crossly API origin + `/api`. Default https://crossly.net/api.
  final String? apiBaseUrl;

  /// Inject an http client (tests, custom networking).
  final http.Client? httpClient;

  @override
  State<CrosslyConnectView> createState() => _CrosslyConnectViewState();
}

/// Native route operations run one after another, app-wide, so a late apply from a closed view can never land after
/// the clear (or after a newer view's apply).
abstract final class _RouteQueue {
  static Future<void> _tail = Future<void>.value();

  static Future<T> run<T>(Future<T> Function() op) {
    final done = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        done.complete(await op());
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }
}

/// Test isolation only: forgets any route operation still queued by a previous test (its fake-async zone is gone).
@visibleForTesting
void resetRouteQueueForTesting() => _RouteQueue._tail = Future<void>.value();

class _CrosslyConnectViewState extends State<CrosslyConnectView> {
  CrosslyConnectPhase _phase = CrosslyConnectPhase.preparing;
  BlockedReason _blockedReason = BlockedReason.unsupported;
  ConnectResult? _result;
  ConnectSessionRelay? _relay;
  NativeRoute? _route;

  /// iOS: the login session (its own proxied store) the WebView is built on; null on Android.
  String? _nativeSession;
  String _currentUrl = '';
  bool _loggedInDetected = false;
  bool _uploading = false;
  bool _pageLoading = true;

  /// Bumped per session and on dispose: async work from an older generation is dropped.
  int _generation = 0;
  bool _reported = false;
  bool _uploadBusy = false;
  String? _webViewUserAgent;
  Timer? _settleTimer;
  Timer? _renewTimer;
  ConnectWebViewController? _view;
  CompiledMatchers _matchers = CompiledMatchers.compile(const []);
  late CrosslyConnectApi _api;

  @override
  void initState() {
    super.initState();
    _api = CrosslyConnectApi(baseUrl: widget.apiBaseUrl, client: widget.httpClient);
    _start();
  }

  @override
  void didUpdateWidget(CrosslyConnectView old) {
    super.didUpdateWidget(old);
    if (old.apiBaseUrl != widget.apiBaseUrl || old.httpClient != widget.httpClient) {
      _api.close();
      _api = CrosslyConnectApi(baseUrl: widget.apiBaseUrl, client: widget.httpClient);
    }
    if (old.session.id != widget.session.id) {
      _teardown();
      _start();
    }
  }

  @override
  void dispose() {
    _teardown();
    _api.close();
    super.dispose();
  }

  // ---- lifecycle -----------------------------------------------------------------------------------------------

  void _start() {
    final gen = ++_generation;
    final s = widget.session;
    _phase = CrosslyConnectPhase.preparing;
    _blockedReason = BlockedReason.unsupported;
    _result = null;
    _relay = null;
    _route = null;
    _nativeSession = null;
    _currentUrl = s.login?.url ?? '';
    _loggedInDetected = false;
    _uploading = false;
    _pageLoading = true;
    _reported = false;
    _uploadBusy = false;
    _webViewUserAgent = null;
    _matchers = CompiledMatchers.compile(s.login?.loggedInMatchers ?? const []);
    // After this frame: a blocked result must not reach the partner's onResult while the tree is building.
    unawaited(Future<void>.microtask(() => _prepare(gen, s)));
  }

  bool _live(int gen) => mounted && gen == _generation;

  Future<void> _prepare(int gen, ConnectSession s) async {
    if (!_live(gen)) return;
    final oauth = s.oauth;
    if (oauth != null) {
      try {
        final r = await runOAuth(oauth.authorizeUrl,
            openAuthSession: widget.openAuthSession, callbackUrlScheme: widget.oauthCallbackUrlScheme);
        if (!_live(gen)) return;
        setState(() => _phase = CrosslyConnectPhase.done);
        _report(ConnectResultOAuth(sessionId: s.id, platform: s.platform, outcome: r.outcome, url: r.url));
      } catch (err) {
        if (_live(gen)) {
          _fail(CrosslyConnectException(CrosslyConnectErrorCode.oauthFailed, _messageOf(err), retryable: true), false);
        }
      }
      return;
    }

    final login = s.login;
    if (login == null || login.url.isEmpty || nativeRouteOf(s.relay) == null) {
      _block(BlockedReason.relayUnavailable);
      return;
    }
    debugPrint('P before canProxy');
    final cap = await CrosslyConnect.canProxy();
    debugPrint('P after canProxy live=${_live(gen)} ok=${cap.ok}');
    if (!_live(gen)) return;
    if (!cap.ok) {
      _block(BlockedReason.fromCanProxy(cap.reason));
      return;
    }

    var current = s.relay!;
    if (needsRenewalNow(current.expiresAt)) {
      try {
        current = await _api.renewRelay(s.id, s.uploadToken);
      } catch (err) {
        if (!_live(gen)) return;
        _fail(_asRenewalError(err), false);
        _block(BlockedReason.relayRenewalFailed);
        return;
      }
      if (!_live(gen)) return;
    }
    debugPrint('P renewalDone exp=${current.expiresAt} now=${DateTime.now()}');
    final route = nativeRouteOf(current);
    if (route == null) {
      _block(BlockedReason.relayUnavailable);
      return;
    }

    String? nativeSession;
    debugPrint('P queueing');
    try {
      final applied = await _RouteQueue.run(() async {
        if (!_live(gen)) return false; // closed before our turn: the teardown's clear is already queued
        nativeSession = await CrosslyConnectPlatform.instance.applyRoute(route);
        return true;
      });
      if (!applied) return;
      if (!_live(gen)) {
        // Torn down while applying: the teardown did not know this session, so it ends here.
        if (nativeSession != null) unawaited(clearRouteQuietly(session: nativeSession));
        return;
      }
    } catch (_) {
      if (_live(gen)) _block(BlockedReason.proxyApplyFailed);
      return;
    }
    _nativeSession = nativeSession;

    // iOS: the session's store is brand new, nothing to sign out of.
    if (widget.clearCookiesFirst && nativeSession == null) {
      try {
        await CrosslyConnectPlatform.instance.clearCookies();
      } catch (_) {
        // Nothing to clear is fine: the login still works.
      }
      if (!_live(gen)) return;
    }

    setState(() {
      _relay = current;
      _route = route;
      _phase = CrosslyConnectPhase.login;
    });
    _scheduleRenewal();
  }

  /// Closes the WebView, then clears the route (queued, so it lands after any apply in flight).
  void _closeViewThenClearRoute() {
    final view = _view;
    final session = _nativeSession;
    final login = widget.session.login;
    _view = null;
    _nativeSession = null;
    unawaited(_RouteQueue.run(() async {
      if (view != null) {
        try {
          await view.close();
        } catch (_) {
          // Already disposed by the framework: nothing left to stop.
        }
      }
      await clearRouteQuietly(session: session);
      // Android: the marketplace session must not stay in the app's WebView store (handed over or abandoned).
      if (login != null) {
        try {
          await CrosslyConnectPlatform.instance.purgeCookies(cookieUrls(login));
        } catch (_) {
          // No WebView provider: there is no store to clean either.
        }
      }
    }));
  }

  void _teardown() {
    _generation++;
    _settleTimer?.cancel();
    _renewTimer?.cancel();
    _closeViewThenClearRoute();
  }

  void _report(ConnectResult r) {
    if (_reported) return;
    _reported = true;
    if (mounted) setState(() => _result = r);
    widget.onResult(r);
  }

  void _fail(CrosslyConnectException err, bool auto) => widget.onError?.call(err, auto);

  void _block(BlockedReason reason) {
    if (_phase == CrosslyConnectPhase.blocked || _phase == CrosslyConnectPhase.done) return;
    _settleTimer?.cancel();
    _renewTimer?.cancel();
    if (mounted) {
      setState(() {
        _phase = CrosslyConnectPhase.blocked;
        _blockedReason = reason;
      });
    }
    _closeViewThenClearRoute();
    final s = widget.session;
    _report(ConnectResultBlocked(sessionId: s.id, platform: s.platform, reason: reason));
  }

  // ---- 5: relay renewal ------------------------------------------------------------------------------------------

  void _scheduleRenewal() {
    _renewTimer?.cancel();
    final relay = _relay;
    if (relay == null || _phase != CrosslyConnectPhase.login) return;
    final gen = _generation;
    _renewTimer = Timer(renewDelay(relay.expiresAt), () => unawaited(_renew(gen)));
  }

  Future<void> _renew(int gen) async {
    final s = widget.session;
    bool stillLogin() => _live(gen) && _phase == CrosslyConnectPhase.login;
    try {
      final next = await _api.renewRelay(s.id, s.uploadToken);
      final route = nativeRouteOf(next);
      if (route == null) {
        throw const CrosslyConnectException(
            CrosslyConnectErrorCode.relayRenewalFailed, 'Crossly returned no usable route.');
      }
      if (!stillLogin()) return;
      final session = _nativeSession;
      if (session != null) {
        // iOS: the token goes onto the live store only for the same relay; otherwise the WebView and its store are
        // rebuilt on a new session (never re-point a store that already connected).
        final renewed = await _RouteQueue.run(() async {
          if (!stillLogin()) return null;
          final same = await CrosslyConnectPlatform.instance.renewRoute(session, route);
          if (same) await _view?.setRelay(route);
          return same;
        });
        if (renewed == null || !stillLogin()) return;
        if (!renewed) {
          await _rebuildOnNewSession(gen, session, route);
          if (!stillLogin()) return;
        }
      } else {
        // The view learns the new credential (and relay host) first, so the 407 that follows the new route is answered.
        await _view?.setRelay(route);
        final applied = await _RouteQueue.run(() async {
          if (!stillLogin()) return false;
          await CrosslyConnectPlatform.instance.applyRoute(route);
          return true;
        });
        if (!applied || !stillLogin()) return;
      }
      setState(() {
        _relay = next;
        _route = route;
      });
      _scheduleRenewal();
    } catch (err) {
      if (!stillLogin()) return;
      _fail(_asRenewalError(err), false);
      _block(BlockedReason.relayRenewalFailed);
    }
  }

  /// iOS, renewal onto a different relay: close the WebView, end its session, begin a new one and let the build
  /// create a new WebView on it (keyed by the session).
  Future<void> _rebuildOnNewSession(int gen, String old, NativeRoute route) async {
    final view = _view;
    _view = null;
    final fresh = await _RouteQueue.run(() async {
      if (view != null) {
        try {
          await view.close();
        } catch (_) {
          // Already disposed: nothing left to stop.
        }
      }
      await clearRouteQuietly(session: old);
      if (!_live(gen) || _phase != CrosslyConnectPhase.login) return null;
      return CrosslyConnectPlatform.instance.applyRoute(route);
    });
    if (!_live(gen) || _phase != CrosslyConnectPhase.login) {
      if (fresh != null) unawaited(clearRouteQuietly(session: fresh));
      return;
    }
    if (fresh == null) {
      throw const CrosslyConnectException(
          CrosslyConnectErrorCode.relayRenewalFailed, 'No login session for the new relay.');
    }
    setState(() {
      _nativeSession = fresh;
      _route = route;
      _pageLoading = true;
    });
  }

  // ---- 4: detection + upload -------------------------------------------------------------------------------------

  void _onCreated(ConnectWebViewController c) {
    final gen = _generation;
    _view = c;
    // iOS: a view the plugin refused (ended or already-used session) loads nothing; the login cannot go on.
    c.attached().then((ok) {
      if (!ok && gen == _generation && mounted && _phase == CrosslyConnectPhase.login) {
        _block(BlockedReason.proxyApplyFailed);
      }
    }).catchError((Object _) {
      if (gen == _generation && mounted && _phase == CrosslyConnectPhase.login) _block(BlockedReason.proxyApplyFailed);
    });
    if (widget.userAgent != null) return;
    c.userAgent().then((ua) {
      if (gen == _generation && ua != null && ua.isNotEmpty) {
        _webViewUserAgent = ua.length > 512 ? ua.substring(0, 512) : ua;
      }
    }).catchError((Object _) {
      // No user agent yet: read again at upload time.
    });
  }

  void _onUrlChanged(String url) {
    if (!mounted || _phase != CrosslyConnectPhase.login) return;
    setState(() => _currentUrl = url);
    if (!widget.autoDetect || _loggedInDetected || !_matchers.matches(url)) return;
    setState(() => _loggedInDetected = true);
    _settleTimer?.cancel();
    _settleTimer = Timer(widget.settle, () => unawaited(_upload(true)));
  }

  void _onLoadingChanged(bool loading) {
    if (mounted && _pageLoading != loading) setState(() => _pageLoading = loading);
  }

  void _onRelayAuthRejected() {
    // The relay keeps refusing the credential: the login cannot finish on the seller's IP.
    if (mounted && _phase == CrosslyConnectPhase.login) _block(BlockedReason.proxyApplyFailed);
  }

  Future<String> _userAgentForUpload() async {
    final override = widget.userAgent;
    if (override != null && override.isNotEmpty) return override;
    if (_webViewUserAgent != null) return _webViewUserAgent!;
    try {
      final ua = await _view?.userAgent();
      if (ua != null && ua.isNotEmpty) return ua.length > 512 ? ua.substring(0, 512) : ua;
    } catch (_) {
      // Fall through: the server accepts an unknown UA, it only loses fidelity.
    }
    return 'unknown';
  }

  Future<void> _upload(bool auto) async {
    final s = widget.session;
    final login = s.login;
    if (login == null || _uploadBusy || _phase != CrosslyConnectPhase.login) return;
    final gen = _generation;
    _uploadBusy = true;
    setState(() => _uploading = true);
    try {
      final cookies = await readSessionCookies(login, nativeSession: _nativeSession);
      if (cookies.isEmpty) {
        throw const CrosslyConnectException(
            CrosslyConnectErrorCode.noCookies, 'No session cookies yet: the seller may not be signed in.',
            retryable: true);
      }
      final ua = await _userAgentForUpload();
      final res = await _api.uploadCookies(s.id, s.uploadToken, UploadBody(cookies: cookies, userAgent: ua));
      if (!_live(gen)) return;
      _settleTimer?.cancel();
      _renewTimer?.cancel();
      setState(() => _phase = CrosslyConnectPhase.done);
      _closeViewThenClearRoute();
      _report(ConnectResultConnected(
        sessionId: s.id,
        platform: s.platform,
        accountId: s.accountId,
        status: res.status ?? ConnectSessionStatus.uploaded,
        cookieCount: cookies.length,
      ));
    } catch (err) {
      if (!_live(gen)) return;
      if (auto) setState(() => _loggedInDetected = false); // a later URL may match again
      _fail(
        err is CrosslyConnectException
            ? err
            : CrosslyConnectException(CrosslyConnectErrorCode.uploadFailed, _messageOf(err), retryable: true),
        auto,
      );
    } finally {
      if (gen == _generation) {
        _uploadBusy = false;
        if (mounted) setState(() => _uploading = false);
      }
    }
  }

  // ---- build -----------------------------------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    switch (_phase) {
      case CrosslyConnectPhase.blocked:
        return widget.blockedBuilder?.call(context, _blockedReason) ?? const SizedBox.shrink();
      case CrosslyConnectPhase.done:
        final result = _result;
        return result == null ? const SizedBox.shrink() : widget.completeBuilder?.call(context, result) ?? const SizedBox.shrink();
      case CrosslyConnectPhase.preparing:
        return widget.loadingBuilder?.call(context) ?? const SizedBox.shrink();
      case CrosslyConnectPhase.login:
        break;
    }
    final login = widget.session.login;
    final route = _route;
    if (login == null || route == null) return widget.loadingBuilder?.call(context) ?? const SizedBox.shrink();

    final loading = widget.loadingBuilder;
    final controls = widget.controlsBuilder;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ConnectPlatformWebView(
                // A new iOS session (renewal onto another relay) is a new WebView on its own store.
                key: ValueKey<String>('${widget.session.id}/${_nativeSession ?? ''}'),
                initialUrl: login.url,
                nativeSession: _nativeSession,
                route: route,
                userAgent: widget.userAgent,
                onCreated: _onCreated,
                onUrlChanged: _onUrlChanged,
                onLoadingChanged: _onLoadingChanged,
                onRelayAuthRejected: _onRelayAuthRejected,
              ),
              if (_pageLoading && loading != null) Positioned.fill(child: loading(context)),
            ],
          ),
        ),
        if (controls != null)
          controls(
            context,
            CrosslyConnectControlsState(
              currentUrl: _currentUrl,
              loggedInDetected: _loggedInDetected,
              uploading: _uploading,
              pageLoading: _pageLoading,
              confirmLoggedIn: () => unawaited(_upload(false)),
            ),
          ),
      ],
    );
  }
}

CrosslyConnectException _asRenewalError(Object err) => err is CrosslyConnectException
    ? err
    : CrosslyConnectException(CrosslyConnectErrorCode.relayRenewalFailed, _messageOf(err));

String _messageOf(Object err) => err is CrosslyConnectException ? err.message : err.toString();
