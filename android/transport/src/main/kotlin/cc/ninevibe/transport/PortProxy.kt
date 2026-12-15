package cc.ninevibe.transport

import kotlinx.coroutines.CancellationException

/** One request of the web view, as the platform hands it over: the URL, the method, the headers, and whether it is the page itself. */
class PortRequest(val url: String, val method: String, val headers: Map<String, String>, val isMainFrame: Boolean)

/**
 * What goes back to the web view. [status] is always 100-299 or 400-599 (a web view's response object cannot carry a redirect), and
 * [reason] and [mimeType] are never empty.
 */
class PortResponse(val status: Int, val reason: String, val mimeType: String, val encoding: String?, val headers: Map<String, String>, val body: ByteArray)

/**
 * Answers the requests of the port page's web view through the computer (the part of the iPhone's `PortWebView.Coordinator` that
 * is not UI). [route] says what to do with a request: one for the page's own origin and port is forwarded with `port:fetch`
 * ([handle]); a navigation, or anything aimed at another of our origins, is refused and reported; any other request (a picture,
 * font, script or `fetch` to an outside address) is left to the web view to load from the network itself, as on the iPhone, which
 * checks only navigations. Such a request never touches the computer's connection and carries nothing of it.
 *
 * What the Android web view (`shouldInterceptRequest`) changes, and how it is made up for:
 * - it does not give the body of a request. A script that [PortBodyShim] serves records each body of the page's own requests in
 *   [bodies] under a one-time id, and the id comes with the request (header [BodyStore.HEADER] or query parameter
 *   [PortBodyShim.PARAM]); the id is taken out before the request goes on. A request that needs a body and has none recorded is
 *   refused with a visible note instead of being sent without it;
 * - a response cannot be a redirect: a page navigation that is redirected gets a small page that moves on to the new address (so
 *   the address and relative links stay right), any other request is followed here (up to [MAX_REDIRECTS]);
 * - there is no "stop" for a request that the page gave up, so a request runs until the computer answers or the 15 s run out.
 */
class PortProxy(
    private val ports: RemotePort,
    /** The scope of the page that is open now ([RemotePort.ORIGIN_SUFFIX]); a page of an earlier scope is a page that was left. */
    private val scope: () -> String,
    private val activePort: () -> Int,
    /** Tells the person why something was refused (the banner above the page). May be called from any thread. */
    private val onBlocked: (String) -> Unit,
    /** The bodies the page's script recorded. */
    private val bodies: BodyStore = BodyStore(),
) {
    enum class Route { Proxy, Direct, Block }

    /** What to do with [request]: see the class comment. */
    fun route(request: PortRequest): Route {
        if (RemotePort.parseCustomUrl(request.url, scope())?.port == activePort()) return Route.Proxy
        if (isOurOrigin(request.url)) return Route.Block
        return if (request.isMainFrame || looksLikeNavigation(request.headers)) Route.Block else Route.Direct
    }

    /** The answer for a request of [Route.Proxy]; anything else is refused with a 403 (and reported), never forwarded. */
    suspend fun handle(request: PortRequest): PortResponse {
        val parsed = RemotePort.parseCustomUrl(request.url)
        val port = activePort()
        // A page that was left (another port was opened since) may still ask for things: refused, but not worth a banner.
        if (parsed != null && parsed.scope != scope()) return PortResponse(403, "Forbidden", "text/plain", "utf-8", emptyMap(), "Blocked".toByteArray())
        if (parsed == null || parsed.port != port) {
            onBlocked(AppText.string("Blocked request outside allowed port"))
            return PortResponse(403, "Forbidden", "text/plain", "utf-8", emptyMap(), "Blocked".toByteArray())
        }
        val (urlId, cleanPath) = BodyStore.stripId(parsed.path)
        if (cleanPath.substringBefore('?') == PortBodyShim.PATH) return scriptResponse()
        val method = request.method.uppercase()
        val id = request.headers.entries.firstOrNull { it.key.lowercase() == BodyStore.HEADER }?.value ?: urlId
        var headers = request.headers.filterKeys { it.lowercase() !in DROPPED_HEADERS && it.lowercase() != BodyStore.HEADER }
        var body: ByteArray? = null
        val recorded = if (method == "GET" || method == "HEAD") null else id?.let { bodies.take(it) }
        // A page that carries the id of a form post but has no body for it is the history (back, forward or reload) of that post.
        if (recorded == null && request.isMainFrame && urlId != null) return resubmitPage(port)
        if (method != "GET" && method != "HEAD") {
            if (recorded == null && method in BODY_METHODS) {
                val text = AppText.string("The body of this %s request could not be captured, so it was not sent.", method)
                onBlocked(text)
                return errorPage(port, text, 501, "Not Implemented")
            }
            if (recorded != null) {
                body = recorded.bytes.takeIf { it.isNotEmpty() }
                // The type the script recorded wins: the web view's own header can name another multipart boundary than the bytes use.
                if (recorded.contentType.isNotEmpty()) headers = headers.filterKeys { it.lowercase() != "content-type" } + ("content-type" to recorded.contentType)
            }
        }
        try {
            var path = cleanPath
            var verb = method
            var hops = 0
            while (true) {
                val res = ports.fetch(port, path, verb, headers, body)
                val next = res.redirectPath
                if (res.status in 300..399 && next != null) {
                    if (request.isMainFrame) {
                        val url = RemotePort.customUrl(scope(), port, next) ?: return errorPage(port, AppText.string("Unexpected response (%s)", res.status))
                        return redirectPage(url)
                    }
                    if (++hops > MAX_REDIRECTS) return errorPage(port, AppText.string("Too many redirects"))
                    // As a browser does: 303 (and 301 or 302 after a POST) go on as a GET with no body, 307 and 308 repeat the request.
                    if (verb != "HEAD" && (res.status == 303 || ((res.status == 301 || res.status == 302) && verb == "POST"))) {
                        verb = "GET"; body = null
                        headers = headers.filterKeys { it.lowercase() != "content-type" }
                    }
                    path = next
                    continue
                }
                return answer(port, res)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is RemotePort.PortError.BlockedRedirect) onBlocked(e.message)
            return errorPage(port, RemotePort.describe(e))
        }
    }

    private fun scriptResponse(): PortResponse =
        PortResponse(200, "OK", "application/javascript", "utf-8", mapOf("cache-control" to "no-store"), PortBodyShim.script().toByteArray())

    private fun answer(port: Int, res: RemotePort.HttpResponse): PortResponse {
        val status = res.status
        if (status !in 200..299 && status !in 400..599) return errorPage(port, AppText.string("Unexpected response (%s)", status))
        val contentType = res.headers["content-type"] ?: res.contentType
        val (mime, encoding) = splitContentType(contentType)
        val headers = res.headers.filterKeys { it != "content-length" && it != "content-type" }
        val body = if (mime.lowercase() in DOCUMENT_TYPES) injectShim(res.body, RemotePort.customUrl(scope(), port, PortBodyShim.PATH)!!) else res.body
        return PortResponse(status, res.statusText.ifBlank { reasonFor(status) }, mime, encoding, headers, body)
    }

    companion object {
        const val MAX_REDIRECTS = 10
        private val DOCUMENT_TYPES = setOf("text/html", "application/xhtml+xml")
        private val OUR_HOST = Regex("^[A-Za-z][A-Za-z0-9+.\\-]*://[^/?#]*" + Regex.escape(RemotePort.ORIGIN_SUFFIX) + "(?::[0-9]+)?(?:[/?#].*)?$", setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL))

        /** An address on one of our (never resolvable) origins, of any port or scheme. */
        private fun isOurOrigin(url: String): Boolean = OUR_HOST.matches(url)

        /** The headers a web view sends for a page or a frame (not for a picture, script or `fetch`). */
        private fun looksLikeNavigation(headers: Map<String, String>): Boolean = headers.entries.any { (k, v) ->
            when (k.lowercase()) {
                "accept" -> v.trimStart().startsWith("text/html", ignoreCase = true)
                "sec-fetch-dest" -> v.lowercase() in setOf("document", "iframe", "frame", "embed", "object")
                "upgrade-insecure-requests" -> true
                else -> false
            }
        }

        private val HEAD_TAG = Regex("<head(?:\\s[^>]*)?>", RegexOption.IGNORE_CASE)
        private val HTML_TAG = Regex("<html(?:\\s[^>]*)?>", RegexOption.IGNORE_CASE)
        private val DOCTYPE = Regex("<!doctype[^>]*>", RegexOption.IGNORE_CASE)

        /**
         * [html] with `<script src="[scriptUrl]">` as its first script: after `<head>`, else after `<html>`, else after the doctype
         * (before it would put the page in quirks mode), else at the start. A page in UTF-16 is left alone.
         */
        fun injectShim(html: ByteArray, scriptUrl: String): ByteArray {
            if (html.size >= 2 && ((html[0] == 0xFE.toByte() && html[1] == 0xFF.toByte()) || (html[0] == 0xFF.toByte() && html[1] == 0xFE.toByte()))) return html
            val start = String(html, 0, minOf(html.size, 16 * 1024), Charsets.ISO_8859_1)
            val at = (HEAD_TAG.find(start) ?: HTML_TAG.find(start) ?: DOCTYPE.find(start))?.range?.last?.plus(1) ?: 0
            val tag = "<script src=\"${escapeHtml(scriptUrl).replace("\"", "&quot;")}\"></script>".toByteArray(Charsets.ISO_8859_1)
            return html.copyOfRange(0, at) + tag + html.copyOfRange(at, html.size)
        }
        private val BODY_METHODS = setOf("POST", "PUT", "PATCH")
        /**
         * Not forwarded: answers to the conditional ones would be a 304, which the web view's response object cannot carry (the
         * page is not cached anyway), and `x-requested-with` is the web view naming this app, which the iPhone's does not send.
         */
        private val DROPPED_HEADERS = setOf("if-none-match", "if-modified-since", "if-range", "x-requested-with")

        /**
         * The text of the banner for a navigation that leaves the page's own origin and port, or null when it may go on. Mirrors
         * the iPhone's `decidePolicyFor`: the page's own port and `about:blank` pass, everything else is refused.
         */
        fun navigationBlocked(url: String, scope: String, activePort: Int): String? {
            if (RemotePort.parseCustomUrl(url, scope)?.port == activePort) return null
            if (url == "about:blank") return null
            return AppText.string("External navigation blocked: %s", hostOf(url) ?: url)
        }

        /** An address of one of our origins but of an earlier scope: a page that was left. Nothing to tell the person about. */
        fun isLeftPage(url: String, scope: String): Boolean = RemotePort.parseCustomUrl(url)?.let { it.scope != scope } ?: false

        private fun hostOf(url: String): String? {
            val authority = Regex("^[A-Za-z][A-Za-z0-9+.\\-]*://([^/?#]*)").find(url)?.groupValues?.get(1) ?: return null
            val host = authority.substringAfterLast('@').let { if (it.startsWith("[")) it.substringBefore(']') + "]" else it.substringBefore(':') }
            return host.ifEmpty { null }
        }

        /** `text/html; charset=utf-8` as the pair a web view response wants. */
        fun splitContentType(value: String): Pair<String, String?> {
            val parts = value.split(';')
            val mime = parts[0].trim().ifEmpty { "application/octet-stream" }
            val charset = parts.drop(1).map { it.trim() }.firstOrNull { it.lowercase().startsWith("charset=") }
                ?.substringAfter('=')?.trim()?.trim('"', '\'')?.ifEmpty { null }
            return mime to charset
        }

        fun reasonFor(status: Int): String = when (status) {
            200 -> "OK"; 201 -> "Created"; 202 -> "Accepted"; 204 -> "No Content"; 206 -> "Partial Content"
            400 -> "Bad Request"; 401 -> "Unauthorized"; 403 -> "Forbidden"; 404 -> "Not Found"; 405 -> "Method Not Allowed"
            408 -> "Request Timeout"; 409 -> "Conflict"; 410 -> "Gone"; 416 -> "Range Not Satisfiable"; 429 -> "Too Many Requests"
            500 -> "Internal Server Error"; 501 -> "Not Implemented"; 502 -> "Bad Gateway"; 503 -> "Service Unavailable"; 504 -> "Gateway Timeout"
            else -> if (status in 200..299) "OK" else "Error"
        }

        fun escapeHtml(s: String): String = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

        /** The card the iPhone shows when the computer cannot answer (same text and colours). */
        fun errorPage(port: Int, message: String, status: Int = 502, reason: String = "Bad Gateway"): PortResponse {
            val html = """
                <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
                <style>
                :root{color-scheme:light dark;}
                body{font-family:-apple-system,system-ui,sans-serif;margin:0;padding:28px 20px;background:#0e0f12;color:#f2f3f5;line-height:1.5;}
                .card{max-width:420px;margin:12vh auto 0;padding:20px;border-radius:16px;background:rgba(255,255,255,0.05);border:1px solid rgba(255,255,255,0.1);}
                h3{margin:0 0 8px;font-size:17px;font-weight:600;}
                p{margin:0;font-size:14px;color:rgba(242,243,245,0.72);}
                @media (prefers-color-scheme: light){
                  body{background:#f5f6f8;color:#14161a;}
                  .card{background:#ffffff;border-color:rgba(20,22,26,0.09);}
                  p{color:rgba(20,22,26,0.68);}
                }
                </style></head><body><div class="card"><h3>Port :$port</h3><p>${escapeHtml(message)}</p></div></body></html>
            """.trimIndent()
            return PortResponse(status, reason, "text/html", "utf-8", emptyMap(), html.toByteArray())
        }

        /** What a page shows for the history of a form post: the post cannot be made again without the person's form. */
        fun resubmitPage(port: Int): PortResponse =
            errorPage(port, AppText.string("This page was the answer to a form. It cannot be sent again from here: go back to the form and submit it once more."), 200, "OK")

        /** A page navigation that the computer redirected: a page that goes on to the new address and replaces itself in the history. */
        fun redirectPage(url: String): PortResponse {
            val attr = url.replace("&", "&amp;").replace("\"", "&quot;").replace("'", "&#39;").replace("<", "&lt;").replace(">", "&gt;")
            val html = "<!doctype html><html><head><meta charset=\"utf-8\"><meta http-equiv=\"refresh\" content=\"0;url=$attr\">" +
                "<script>location.replace(${jsString(url)})</script></head><body></body></html>"
            return PortResponse(200, "OK", "text/html", "utf-8", mapOf("cache-control" to "no-store"), html.toByteArray())
        }

        /** A JavaScript string literal that cannot end the script block or the string early. */
        fun jsString(s: String): String {
            val out = StringBuilder("\"")
            for (ch in s) when {
                ch == '\\' || ch == '"' || ch == '\'' || ch == '<' || ch == '>' || ch == '&' || ch == ' ' || ch == ' ' || ch < ' ' ->
                    out.append("\\u").append(ch.code.toString(16).padStart(4, '0'))
                else -> out.append(ch)
            }
            return out.append('"').toString()
        }
    }
}
