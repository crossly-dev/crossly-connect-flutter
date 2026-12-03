// The two Crossly calls the app makes, both authenticated by the session's upload token (never the partner key):
//
//   POST /v1/partner/connect-sessions/:id/cookies   the signed-in session (single use)
//   POST /v1/partner/connect-sessions/:id/relay     a fresh relay route (renewal; reusable)
//
// Over an injectable http.Client, so it is unit-tested with package:http/testing.dart's MockClient. Responses may
// come bare or in the /v1 envelope `{ data: {...} }`.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'exception.dart';
import 'models.dart';

const String defaultApiBaseUrl = 'https://crossly.net/api';

/// The body of POST /cookies.
class UploadBody {
  const UploadBody({required this.cookies, required this.userAgent, this.platformUser});

  final List<UploadCookie> cookies;

  /// The WebView's user agent: the server replays the session with it.
  final String userAgent;
  final String? platformUser;

  Map<String, dynamic> toJson() => {
        'cookies': [for (final c in cookies) c.toJson()],
        'userAgent': userAgent,
        if (platformUser != null) 'platformUser': platformUser,
      };
}

/// What POST /cookies answers (both fields optional on the wire).
class UploadResponse {
  const UploadResponse({this.id, this.status});
  final String? id;
  final ConnectSessionStatus? status;
}

class CrosslyConnectApi {
  CrosslyConnectApi({String? baseUrl, http.Client? client, this.timeout = const Duration(seconds: 20)})
      : baseUrl = (baseUrl ?? defaultApiBaseUrl).replaceFirst(RegExp(r'/+$'), ''),
        _client = client,
        _ownsClient = client == null;

  final String baseUrl;
  final Duration timeout;
  http.Client? _client;
  final bool _ownsClient;

  http.Client get _http => _client ??= http.Client();

  Uri _sessionUri(String sessionId, String verb) =>
      Uri.parse('$baseUrl/v1/partner/connect-sessions/${Uri.encodeComponent(sessionId)}/$verb');

  /// Hands the signed-in session to Crossly. Single use per upload token.
  Future<UploadResponse> uploadCookies(String sessionId, String uploadToken, UploadBody body) async {
    final res = await _post(_sessionUri(sessionId, 'cookies'), uploadToken, body.toJson(),
        CrosslyConnectErrorCode.uploadFailed);
    if (res is! Map) return const UploadResponse();
    final id = res['id'];
    final status = res['status'];
    return UploadResponse(
      id: id is String ? id : null,
      status: status is String ? ConnectSessionStatus.fromWire(status) : null,
    );
  }

  /// A fresh route for the same session. The response is the relay object (optionally under `relay`).
  Future<ConnectSessionRelay> renewRelay(String sessionId, String uploadToken) async {
    final res = await _post(_sessionUri(sessionId, 'relay'), uploadToken, const <String, dynamic>{},
        CrosslyConnectErrorCode.relayRenewalFailed);
    final obj = res is Map && res['relay'] is Map ? res['relay'] : res;
    if (obj is! Map || obj['host'] is! String || obj['password'] is! String) {
      throw const CrosslyConnectException(
          CrosslyConnectErrorCode.relayRenewalFailed, 'Crossly returned no relay route.');
    }
    return ConnectSessionRelay.fromJson(obj.cast<String, dynamic>());
  }

  Future<Object?> _post(Uri uri, String uploadToken, Map<String, dynamic> body, CrosslyConnectErrorCode failCode) async {
    http.Response res;
    try {
      res = await _http
          .post(
            uri,
            headers: {
              'Authorization': 'Bearer $uploadToken',
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const CrosslyConnectException(CrosslyConnectErrorCode.network, 'Could not reach Crossly: timed out',
          retryable: true);
    } catch (err) {
      throw CrosslyConnectException(CrosslyConnectErrorCode.network, 'Could not reach Crossly: ${_short(err)}',
          retryable: true);
    }
    final parsed = _parse(res.body);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final envelope = parsed is Map && parsed['error'] is Map ? parsed['error'] as Map : null;
      final message = envelope?['message'];
      final code = envelope?['code'];
      throw CrosslyConnectException(
        failCode,
        message is String ? message : 'Crossly answered ${res.statusCode}',
        status: res.statusCode,
        serverCode: code is String ? code : null,
        // 5xx / 429 can pass on a retry; a 4xx (used or expired token, closed session) cannot.
        retryable: res.statusCode >= 500 || res.statusCode == 429,
      );
    }
    return _unwrap(parsed);
  }

  static Object? _parse(String text) {
    if (text.isEmpty) return null;
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  static Object? _unwrap(Object? parsed) {
    if (parsed is Map && parsed['data'] is Map) return parsed['data'];
    return parsed;
  }

  static String _short(Object err) {
    final s = err.toString();
    return s.length > 200 ? s.substring(0, 200) : s;
  }

  /// Closes the http client when this instance created it.
  void close() {
    if (!_ownsClient) return;
    _client?.close();
    _client = null;
  }
}
