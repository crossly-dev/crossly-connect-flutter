// Logged-in detection from the session's `login.loggedInMatchers` (models.dart has the grammar): regex sources,
// case-insensitive, `!` = must not match. Pure, so it is unit-tested without a device.

/// [loggedInMatchers] compiled once per session.
class CompiledMatchers {
  CompiledMatchers._(this.positive, this.negative);

  final List<RegExp> positive;
  final List<RegExp> negative;

  bool get isEmpty => positive.isEmpty && negative.isEmpty;

  factory CompiledMatchers.compile(Iterable<String> matchers) {
    final positive = <RegExp>[];
    final negative = <RegExp>[];
    for (final raw in matchers) {
      final m = raw.trim();
      if (m.isEmpty) continue;
      final neg = m.startsWith('!');
      final re = _compile(neg ? m.substring(1) : m);
      if (re == null) continue;
      (neg ? negative : positive).add(re);
    }
    return CompiledMatchers._(List.unmodifiable(positive), List.unmodifiable(negative));
  }

  static RegExp? _compile(String source) {
    try {
      return RegExp(source, caseSensitive: false);
    } on FormatException {
      // A matcher this engine cannot parse never matches; the manual "I'm signed in" path still works.
      return null;
    }
  }

  /// Whether [url] is a signed-in page. With no usable matcher at all it is never true (auto-detection off; the
  /// partner's UI confirms by hand), so an empty list cannot upload the login page's anonymous cookies.
  bool matches(String url) {
    if (isEmpty) return false;
    if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(url)) return false; // about:, data:, intent: never
    final u = url.toLowerCase();
    if (negative.any((re) => re.hasMatch(u))) return false;
    return positive.isEmpty || positive.any((re) => re.hasMatch(u));
  }
}

/// Whether [url] is a signed-in page according to [matchers] (see [CompiledMatchers.matches]).
bool isLoggedInUrl(List<String> matchers, String url) => CompiledMatchers.compile(matchers).matches(url);
