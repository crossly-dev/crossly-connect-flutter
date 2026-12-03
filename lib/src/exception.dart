/// What went wrong, in [CrosslyConnectException.code].
enum CrosslyConnectErrorCode {
  /// The WebView holds no cookie for the session's domains yet: the seller may not be signed in.
  noCookies('no_cookies'),

  /// POST /cookies was refused.
  uploadFailed('upload_failed'),

  /// POST /relay was refused or returned no usable route.
  relayRenewalFailed('relay_renewal_failed'),

  /// The OAuth page could not be opened.
  oauthFailed('oauth_failed'),

  /// Crossly could not be reached.
  network('network');

  const CrosslyConnectErrorCode(this.wireName);
  final String wireName;
}

/// A recoverable problem, reported through `CrosslyConnectView.onError`.
class CrosslyConnectException implements Exception {
  const CrosslyConnectException(this.code, this.message, {this.status, this.serverCode, this.retryable = false});

  final CrosslyConnectErrorCode code;
  final String message;

  /// HTTP status of a failed Crossly call, when there was one.
  final int? status;

  /// Server error code from the `{ error: { code } }` envelope, when there was one.
  final String? serverCode;

  /// Whether trying again (e.g. the seller tapping "I'm signed in" again) can succeed.
  final bool retryable;

  @override
  String toString() =>
      'CrosslyConnectException(${code.wireName}${status != null ? ', $status' : ''}'
      '${serverCode != null ? ', $serverCode' : ''}): $message';
}
