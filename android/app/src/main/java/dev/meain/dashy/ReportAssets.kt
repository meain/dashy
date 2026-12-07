package dev.meain.dashy

import java.net.URI

/**
 * Relative files of an HTML report (images, stylesheets, scripts next to it). The report is loaded with a fake https
 * base URL, so every relative reference becomes a request to [REPORT_HOST]; the WebView hands those to the app, which
 * asks the Mac for each one over the authenticated remote channel (`fs.asset`). The Mac does the real checks; this
 * side only turns a request URL into the relative reference and keeps what it fetched.
 */
const val REPORT_HOST = "report.dashy.invalid"
const val REPORT_BASE = "https://$REPORT_HOST/r/"
const val REPORT_ASSET_LIMIT = 10L shl 20

/**
 * The still-encoded relative path of a request for the report's own files, or null when the URL is not one (another
 * host, a path that climbed out of `/r/` with `..`, or the report itself). The query and fragment are dropped.
 */
fun reportAssetRef(url: String): String? {
    val u = runCatching { URI(url).normalize() }.getOrNull() ?: return null
    if (u.scheme != "https" || !REPORT_HOST.equals(u.host, ignoreCase = true)) return null
    val path = u.rawPath ?: return null
    if (!path.startsWith("/r/") || path.length == 3) return null
    return path.substring(3)
}

/** True when [url] points at the fake report host, so it must be answered here and never reach the network. */
fun isReportUrl(url: String): Boolean = runCatching { URI(url).host }.getOrNull()?.equals(REPORT_HOST, ignoreCase = true) == true

/** Fetched assets kept by reference, oldest dropped first once [maxBytes] is passed (a few big images, many small ones). */
class AssetCache(private val maxBytes: Long = 40L shl 20) {
    class Entry(val mime: String, val bytes: ByteArray)

    private val map = LinkedHashMap<String, Entry>(16, 0.75f, true)
    private var total = 0L

    @Synchronized fun get(key: String): Entry? = map[key]

    @Synchronized fun put(key: String, e: Entry) {
        if (e.bytes.size > maxBytes) return
        map.remove(key)?.let { total -= it.bytes.size }
        map[key] = e
        total += e.bytes.size
        val it = map.entries.iterator()
        while (total > maxBytes && it.hasNext()) { val old = it.next(); total -= old.value.bytes.size; it.remove() }
    }

    @Synchronized fun size(): Long = total
}
