/*
 * CookieManager output -> the channel's cookie maps ({ name, value, domain?, path?, expires? (epoch ms), secure?,
 * httpOnly?, sameSite? }). Dart (lib/src/cookies.dart) dedupes and narrows them to the session's cookie domains.
 */
package net.crossly.connect.flutter

import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone

internal object CookieParser {
  /** `a=b; c=d` (CookieManager.getCookie): names and values only. */
  fun parseCookieHeader(header: String?): List<Map<String, Any>> {
    if (header.isNullOrBlank()) return emptyList()
    return header.split(';').mapNotNull { part ->
      val eq = part.indexOf('=')
      if (eq <= 0) return@mapNotNull null
      val name = part.substring(0, eq).trim()
      if (name.isEmpty()) null else mapOf("name" to name, "value" to part.substring(eq + 1).trim())
    }
  }

  /** One Set-Cookie style line (CookieManagerCompat.getCookieInfo): `name=value; Domain=..; Path=/; Secure; ...`. */
  fun parseSetCookie(line: String): Map<String, Any>? {
    val parts = line.split(';')
    val first = parts.firstOrNull() ?: return null
    val eq = first.indexOf('=')
    if (eq <= 0) return null
    val name = first.substring(0, eq).trim()
    if (name.isEmpty()) return null
    val out = mutableMapOf<String, Any>("name" to name, "value" to first.substring(eq + 1).trim())
    var maxAgeMs: Long? = null
    for (raw in parts.drop(1)) {
      val attr = raw.trim()
      if (attr.isEmpty()) continue
      val i = attr.indexOf('=')
      val key = (if (i < 0) attr else attr.substring(0, i)).trim().lowercase(Locale.US)
      val value = if (i < 0) "" else attr.substring(i + 1).trim()
      when (key) {
        "domain" -> if (value.isNotEmpty()) out["domain"] = value
        "path" -> if (value.isNotEmpty()) out["path"] = value
        "secure" -> out["secure"] = true
        "httponly" -> out["httpOnly"] = true
        "samesite" -> if (value.isNotEmpty()) out["sameSite"] = value
        "expires" -> parseHttpDate(value)?.let { out["expires"] = it }
        "max-age" -> value.toLongOrNull()?.let { maxAgeMs = System.currentTimeMillis() + it * 1000 }
      }
    }
    maxAgeMs?.let { out["expires"] = it } // Max-Age wins over Expires (RFC 6265 5.3)
    if (!out.containsKey("secure")) out["secure"] = false
    if (!out.containsKey("httpOnly")) out["httpOnly"] = false
    return out
  }

  private val httpDateFormats = listOf(
    "EEE, dd MMM yyyy HH:mm:ss zzz",
    "EEE, dd-MMM-yyyy HH:mm:ss zzz",
    "EEE, dd MMM yyyy HH:mm:ss",
    "EEE MMM dd HH:mm:ss yyyy",
  )

  private fun parseHttpDate(value: String): Long? {
    for (pattern in httpDateFormats) {
      try {
        val f = SimpleDateFormat(pattern, Locale.US)
        f.timeZone = TimeZone.getTimeZone("GMT")
        return f.parse(value)?.time ?: continue
      } catch (_: Exception) {
        // next pattern
      }
    }
    return null
  }
}
