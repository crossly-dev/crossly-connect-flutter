// The plugin's own WebView, as a platform view (iOS WKWebView on the login session's own brand-new proxied store,
// never the default one; Android android.webkit.WebView). Owned by the plugin rather than taken from webview_flutter
// because the SDK has to control three things webview_flutter does not expose: the data store the iOS proxy is set
// on (a fresh one per login, with the route set before the WebView exists), the Android HTTP-auth
// challenge (the loopback forwarder's 407, answered only for 127.0.0.1 and its realm), and the cookie store read
// with HttpOnly cookies. README "Why a
// platform view of our own" has the long version.
//
// Internal: CrosslyConnectView is the public widget.
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'relay.dart';

const String _viewType = 'net.crossly.connect/webview';

/// Talks to one native WebView.
class ConnectWebViewController {
  ConnectWebViewController._(int id) : _channel = MethodChannel('net.crossly.connect/webview_$id');
  final MethodChannel _channel;

  /// iOS: whether the view was built on its fresh session store (false = refused: an ended or already-used session,
  /// nothing loads). Android has no session: always true.
  Future<bool> attached() async {
    if (defaultTargetPlatform != TargetPlatform.iOS) return true;
    return await _channel.invokeMethod<bool>('attached') ?? false;
  }

  /// The WebView's user agent (what the server replays the session with).
  Future<String?> userAgent() => _channel.invokeMethod<String>('userAgent');

  /// The relay credential after a renewal. Both platforms ignore it in the view: the loopback forwarder holds the
  /// token (iOS: updated by renewRoute; Android: by applyRoute).
  Future<void> setRelay(NativeRoute route) => _channel.invokeMethod<void>('setRelay', {
        'host': route.host,
        'username': route.username,
        'password': route.password,
      });

  /// Stops loading and refuses every further navigation. Sent before the route is cleared, so the WebView cannot
  /// reach the marketplace directly in the moment between the two.
  Future<void> close() => _channel.invokeMethod<void>('close');

  void _listen(_Events events) {
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments;
      switch (call.method) {
        case 'urlChanged':
          if (args is Map && args['url'] is String) events.onUrlChanged(args['url'] as String);
        case 'loadingChanged':
          if (args is Map && args['loading'] is bool) events.onLoadingChanged(args['loading'] as bool);
        case 'relayAuthRejected':
          events.onRelayAuthRejected();
      }
      return null;
    });
  }

  void _detach() => _channel.setMethodCallHandler(null);
}

class _Events {
  const _Events(this.onUrlChanged, this.onLoadingChanged, this.onRelayAuthRejected);
  final ValueChanged<String> onUrlChanged;
  final ValueChanged<bool> onLoadingChanged;
  final VoidCallback onRelayAuthRejected;
}

class ConnectPlatformWebView extends StatefulWidget {
  const ConnectPlatformWebView({
    super.key,
    required this.initialUrl,
    required this.route,
    required this.onCreated,
    required this.onUrlChanged,
    required this.onLoadingChanged,
    required this.onRelayAuthRejected,
    this.userAgent,
    this.nativeSession,
  });

  final String initialUrl;

  /// iOS: the login session (from applyRoute) whose fresh store the WebView is built on.
  final String? nativeSession;

  /// The applied route (the native view holds no relay credential: the loopback forwarder does).
  final NativeRoute route;
  final String? userAgent;
  final ValueChanged<ConnectWebViewController> onCreated;
  final ValueChanged<String> onUrlChanged;
  final ValueChanged<bool> onLoadingChanged;
  final VoidCallback onRelayAuthRejected;

  @override
  State<ConnectPlatformWebView> createState() => _ConnectPlatformWebViewState();
}

class _ConnectPlatformWebViewState extends State<ConnectPlatformWebView> {
  ConnectWebViewController? _controller;

  static final Set<Factory<OneSequenceGestureRecognizer>> _gestures = {
    Factory<OneSequenceGestureRecognizer>(() => EagerGestureRecognizer()),
  };

  Map<String, Object?> get _creationParams => {
        'url': widget.initialUrl,
        'session': widget.nativeSession,
        'userAgent': widget.userAgent,
        'relayHost': widget.route.host,
        'relayUsername': widget.route.username,
        'relayPassword': widget.route.password,
      };

  void _created(int id) {
    final c = ConnectWebViewController._(id);
    c._listen(_Events(
      (url) => widget.onUrlChanged(url),
      (loading) => widget.onLoadingChanged(loading),
      () => widget.onRelayAuthRejected(),
    ));
    _controller = c;
    widget.onCreated(c);
  }

  @override
  void dispose() {
    _controller?._detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
        return UiKitView(
          viewType: _viewType,
          creationParams: _creationParams,
          creationParamsCodec: const StandardMessageCodec(),
          gestureRecognizers: _gestures,
          onPlatformViewCreated: _created,
        );
      case TargetPlatform.android:
        return AndroidView(
          viewType: _viewType,
          creationParams: _creationParams,
          creationParamsCodec: const StandardMessageCodec(),
          gestureRecognizers: _gestures,
          onPlatformViewCreated: _created,
        );
      default:
        // canProxy() refuses every other platform before this is ever built.
        return const SizedBox.shrink();
    }
  }
}
