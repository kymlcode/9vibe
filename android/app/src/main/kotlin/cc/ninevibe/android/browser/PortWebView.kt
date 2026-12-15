package cc.ninevibe.android.browser

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.GeolocationPermissions
import android.webkit.JavascriptInterface
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.ServiceWorkerClient
import android.webkit.ServiceWorkerController
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import cc.ninevibe.transport.AppText
import cc.ninevibe.transport.BodyStore
import cc.ninevibe.transport.PortBodyGate
import cc.ninevibe.transport.PortBodyShim
import cc.ninevibe.transport.PortProxy
import cc.ninevibe.transport.PortRequest
import cc.ninevibe.transport.PortResponse
import cc.ninevibe.transport.RemotePort
import kotlinx.coroutines.runBlocking
import java.io.ByteArrayInputStream
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit

/**
 * The app's one cookie jar and one web storage, shared by every port page (all main-thread). Each page keeps to its own origin
 * ([RemotePort.customUrl]), so nothing here separates pages; this only keeps the store from growing and from keeping what a page
 * stored. It is emptied as a whole when the first page opens and when the last one closes, never while another page is open (that
 * would log it out), and a page waits for the emptying that is under way before it loads. When a page closes, what it stored under
 * its own origins is deleted at once.
 */
internal object PortStores {
    private var users = 0
    private var wiping = false
    private val waiting = ArrayList<() -> Unit>()

    /** Counts a page in; [onReady] runs (on the main thread) once the stores are in a state the page may start from. */
    fun acquire(onReady: () -> Unit) {
        users++
        if (!wiping && users > 1) { onReady(); return }
        waiting += onReady
        startWipe()
    }

    /** Counts a page out after deleting what it stored under [origins] (`https://port-3000.<scope>.9vibe.invalid`). */
    fun release(origins: Collection<String>) {
        val cookies = CookieManager.getInstance()
        for (origin in origins) {
            WebStorage.getInstance().deleteOrigin(origin)
            // Only cookies of the path `/` can be named from here; the rest of them go with the next full emptying.
            cookies.getCookie(origin)?.split(';')?.map { it.substringBefore('=').trim() }?.filter { it.isNotEmpty() }
                ?.forEach { cookies.setCookie(origin, "$it=; Max-Age=0; Path=/") }
        }
        cookies.flush()
        if (users > 0) users--
        if (users == 0) startWipe()
    }

    private fun startWipe() {
        if (wiping) return
        wiping = true
        CookieManager.getInstance().removeAllCookies {
            WebStorage.getInstance().deleteAllData()
            wiping = false
            val run = ArrayList(waiting); waiting.clear()
            run.forEach { it() }
        }
    }
}

internal enum class NavAction { Back, Forward }

/**
 * The one method the page may call on the app: hands a request body to [PortBodyGate], which refuses it unless the main frame is
 * on the open port's origin. Nothing else is exposed, and the page script takes this object out of `window` before any page
 * script runs ([PortBodyShim]).
 *
 * What this door does NOT do: the platform exposes the object to every frame of the page and does not say which frame calls, so
 * while the main frame is on the port, a frame of another site (or, when the page's own Content-Security-Policy kept the script
 * from running and the object is still on `window`, any script of the page) can call it. What follows from that: it can store
 * bodies of its own choosing under ids of its own choosing, within the limits of [BodyStore] (64 entries, 16 MiB, 120 s), which
 * crowds out the page's own bodies for as long (those requests are then refused with the visible note). It cannot read a stored
 * body, and it cannot make a request of the page use one: only a request on the open port that names the id takes it, once, and
 * the page's own ids are random.
 */
internal class BodyBridge(private val gate: PortBodyGate) {
    @JavascriptInterface
    fun put(id: String?, contentType: String?, base64: String?): Boolean =
        id != null && contentType != null && base64 != null && gate.put(id, contentType, base64)
}

/**
 * The web view of a port page (the iPhone's `PortWebView`): a locked-down Android `WebView`. A request to the page's own origin
 * and port is answered by [PortProxy] through the computer; a navigation off that origin and port is cancelled and reported
 * (and so is a request for another of our origins; one from a page that was left, after another port was opened, quietly). Any other request (a picture, font, script or `fetch` to an outside address)
 * loads from the network by itself, as on the iPhone, which checks only navigations: it never touches the connection to the
 * computer and carries none of its credentials. The page's own origin is `https://port-<N>.9vibe.invalid` (never resolvable).
 *
 * Locked down on purpose: no file or content access, one narrow JavaScript bridge ([BodyBridge], to record the bodies of the
 * page's own requests, which the platform hides from the request handler), no pop-up windows, permission prompts, geolocation,
 * file choosers or dialogs, no mixed content, no Safe Browsing look-ups (they would send the page's addresses to Google), no
 * cache, no service workers (they would answer requests outside the proxy and outlive the page).
 *
 * Storage: Android has one cookie jar and one web storage for the whole app, while the iPhone gives each view a non-persistent
 * store. So the origin carries the separation: every open page, and every port opened in it, has its own random scope in the
 * address ([RemotePort.customUrl]), and what a page stores sits under that origin and is deleted when the page is left or
 * closed. The shared stores are emptied as a whole only when no port page at all is open ([PortStores]), so one page closing
 * never logs another out. Cookies with a `Domain` (which would be shared by every page of the family) are ignored by the page
 * script as well as the platform lets us.
 */
internal class PortWebHost(context: Context, ports: RemotePort, port: Int, private val onGone: () -> Unit) {
    @Volatile var activePort: Int = port
    /** The random label of the open page's origin; a new one for every port opened ([RemotePort.customUrl]). */
    @Volatile private var scope: String = RemotePort.newScope()
    private val usedOrigins = LinkedHashSet<String>()
    private var ready = false
    private var destroyed = false
    private var wanted: String? = null
    /** After a port is opened the history of the earlier port is dropped once the new page has loaded. */
    private var clearHistoryAfterLoad = false
    var onState: (back: Boolean, forward: Boolean, loading: Boolean) -> Unit = { _, _, _ -> }
    var onPathChanged: (port: Int, path: String) -> Unit = { _, _ -> }
    var onBlocked: (String) -> Unit = {}
    var reloadToken = 0
    /** A step back or forward is made once, however often the screen is composed before it clears the request. */
    var navConsumed = false
    /** What the view was last told to load (port, path, reload counter); a change of any of the three loads again. */
    var lastLoaded: Triple<Int, String, Int>? = null

    private val bodies = BodyStore()
    private val gate = PortBodyGate(bodies, { scope }) { activePort }
    private val proxy = PortProxy(ports, { scope }, { activePort }, { text -> web.post { onBlocked(text) } }, bodies)
    private val inFlight = Semaphore(MAX_PARALLEL)
    val web: WebView

    init {
        web = WebView(context)
        lockServiceWorkers()
        configure(web)
        web.addJavascriptInterface(BodyBridge(gate), PortBodyShim.BRIDGE)
        web.webViewClient = Client()
        web.webChromeClient = Chrome()
        // The first page waits until a wipe of the shared stores that was needed (no other port page open) has finished.
        PortStores.acquire {
            if (destroyed) return@acquire
            ready = true
            wanted?.let { web.loadUrl(it) }
        }
    }

    /** No service worker may run: it would answer the page's requests outside the proxy and live on after the page. */
    private fun lockServiceWorkers() {
        val controller = ServiceWorkerController.getInstance()
        controller.serviceWorkerWebSettings.apply {
            allowContentAccess = false
            allowFileAccess = false
            blockNetworkLoads = true
            cacheMode = WebSettings.LOAD_NO_CACHE
        }
        controller.setServiceWorkerClient(object : ServiceWorkerClient() {
            override fun shouldInterceptRequest(request: WebResourceRequest): WebResourceResponse =
                WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), ByteArrayInputStream(ByteArray(0)))
        })
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun configure(web: WebView) {
        val s = web.settings
        s.javaScriptEnabled = true          // the page is the person's own dev server and needs it, as in the iPhone's web view
        s.domStorageEnabled = true
        s.allowFileAccess = false
        s.allowContentAccess = false
        @Suppress("DEPRECATION") run {
            s.allowFileAccessFromFileURLs = false
            s.allowUniversalAccessFromFileURLs = false
            s.databaseEnabled = false
            s.saveFormData = false
        }
        s.setGeolocationEnabled(false)
        s.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        s.safeBrowsingEnabled = false
        s.cacheMode = WebSettings.LOAD_NO_CACHE
        s.setSupportMultipleWindows(false)
        s.javaScriptCanOpenWindowsAutomatically = false
        s.mediaPlaybackRequiresUserGesture = true
        s.useWideViewPort = true
        s.loadWithOverviewMode = true
        s.setSupportZoom(true)
        s.builtInZoomControls = true
        s.displayZoomControls = false
        web.setBackgroundColor(android.graphics.Color.TRANSPARENT)
        web.isVerticalScrollBarEnabled = true
    }

    /** Loads [port] and [path] when they, or the reload counter, differ from what was loaded last. */
    fun load(port: Int, path: String, token: Int) {
        val earlier = lastLoaded?.first
        activePort = port
        reloadToken = token
        if (lastLoaded == Triple(port, path, token)) return
        if (earlier != null && earlier != port) {
            // Another port: a new origin scope, so that the page that is left cannot reach the new one and storage is not shared.
            scope = RemotePort.newScope()
            clearHistoryAfterLoad = true
        }
        lastLoaded = Triple(port, path, token)
        val url = RemotePort.customUrl(scope, port, path) ?: return
        usedOrigins += RemotePort.customUrl(scope, port, "/")!!.removeSuffix("/")
        wanted = url
        if (ready) web.loadUrl(url)
    }

    fun navigate(action: NavAction) {
        when (action) {
            NavAction.Back -> if (web.canGoBack()) web.goBack()
            NavAction.Forward -> if (web.canGoForward()) web.goForward()
        }
    }

    private fun publishState(loading: Boolean) = onState(web.canGoBack(), web.canGoForward(), loading)

    fun destroy() {
        if (destroyed) return
        destroyed = true
        gate.onUrl(null)
        bodies.clear()
        web.stopLoading()
        web.removeJavascriptInterface(PortBodyShim.BRIDGE)
        web.webViewClient = WebViewClient()
        web.loadUrl("about:blank")
        web.clearHistory()
        web.removeAllViews()
        web.destroy()
        PortStores.release(usedOrigins)
    }

    private inner class Client : WebViewClient() {
        /**
         * Answers the requests of the open port itself and refuses the ones that must not leave; a null (only for a request that is
         * not a navigation and is not for one of our origins) lets the view load it from the network.
         */
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val asked = PortRequest(request.url.toString(), request.method ?: "GET", request.requestHeaders ?: emptyMap(), request.isForMainFrame)
            val route = proxy.route(asked)
            if (route == PortProxy.Route.Direct) return null
            if (route == PortProxy.Route.Proxy && request.isForMainFrame) gate.onUrl(asked.url)   // before the page's scripts run
            val answer = try {
                // A page with hundreds of requests waits its turn, but not for ever: after the wait it gets the timeout card.
                if (!inFlight.tryAcquire(QUEUE_WAIT_SECONDS, TimeUnit.SECONDS)) {
                    PortProxy.errorPage(activePort, AppText.string("The computer did not answer in time."))
                } else try { runBlocking { proxy.handle(asked) } } finally { inFlight.release() }
            } catch (e: Exception) {
                PortProxy.errorPage(activePort, RemotePort.describe(e))
            }
            return WebResourceResponse(answer.mimeType, answer.encoding, answer.status, answer.reason, answer.headers, ByteArrayInputStream(answer.body))
        }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            val target = request.url.toString()
            if (PortProxy.isLeftPage(target, scope)) return true         // a page that was left asks to go on: nothing to report
            val blocked = PortProxy.navigationBlocked(target, scope, activePort)
            if (blocked == null) { gate.onUrl(target); return false }
            view.post { onBlocked(blocked) }
            return true
        }

        override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) { gate.onUrl(url); publishState(true) }

        override fun onPageFinished(view: WebView, url: String?) {
            gate.onUrl(url)
            publishState(false)
            val parsed = url?.let { RemotePort.parseCustomUrl(it, scope) } ?: return
            if (clearHistoryAfterLoad) { clearHistoryAfterLoad = false; view.clearHistory(); publishState(false) }
            val path = BodyStore.stripId(parsed.path).second      // a form post's one-time id is not part of the page's address
            lastLoaded = Triple(parsed.port, path, reloadToken)
            onPathChanged(parsed.port, path)
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (request.isForMainFrame) publishState(false)
        }

        /** A dead renderer would take the app with it: the screen makes a new view instead. */
        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            view.post { onGone() }
            return true
        }
    }

    private inner class Chrome : WebChromeClient() {
        override fun onCreateWindow(view: WebView?, isDialog: Boolean, isUserGesture: Boolean, resultMsg: android.os.Message?): Boolean = false
        override fun onPermissionRequest(request: PermissionRequest) = request.deny()
        override fun onGeolocationPermissionsShowPrompt(origin: String?, callback: GeolocationPermissions.Callback) = callback.invoke(origin, false, false)
        override fun onJsAlert(view: WebView?, url: String?, message: String?, result: JsResult): Boolean { result.cancel(); return true }
        override fun onJsConfirm(view: WebView?, url: String?, message: String?, result: JsResult): Boolean { result.cancel(); return true }
        override fun onJsPrompt(view: WebView?, url: String?, message: String?, defaultValue: String?, result: JsPromptResult): Boolean { result.cancel(); return true }
        override fun onJsBeforeUnload(view: WebView?, url: String?, message: String?, result: JsResult): Boolean { result.cancel(); return true }
        override fun onShowFileChooser(webView: WebView?, filePathCallback: ValueCallback<Array<Uri>>, fileChooserParams: FileChooserParams?): Boolean {
            filePathCallback.onReceiveValue(null)
            return true
        }
        override fun onConsoleMessage(consoleMessage: ConsoleMessage?): Boolean = true
    }

    private companion object {
        /** Requests answered at the same time; the rest wait, so a page with hundreds of files does not flood the one connection. */
        const val MAX_PARALLEL = 6
        /** How long a request may wait for one of those places before it is answered with a timeout card. */
        const val QUEUE_WAIT_SECONDS = 20L
    }
}

/**
 * The page of [port] at [path], reloaded when [reloadToken] changes. [navAction] asks for one step back or forward and is
 * cleared through [onNavActionDone]. The callbacks are for what the screen shows: the arrows and the spinner ([onState]), the path
 * bar ([onPathChanged]) and the orange banner ([onBlocked]).
 */
@Composable
internal fun PortWebView(
    ports: RemotePort,
    port: Int,
    path: String,
    reloadToken: Int,
    navAction: NavAction?,
    onNavActionDone: () -> Unit,
    onState: (back: Boolean, forward: Boolean, loading: Boolean) -> Unit,
    onPathChanged: (port: Int, path: String) -> Unit,
    onBlocked: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    var generation by remember { mutableIntStateOf(0) }
    key(generation) {
        val host = remember { PortWebHost(context, ports, port) { generation++ } }
        host.onState = onState; host.onPathChanged = onPathChanged; host.onBlocked = onBlocked
        val lifecycle = LocalLifecycleOwner.current.lifecycle
        DisposableEffect(lifecycle, host) {
            val observer = LifecycleEventObserver { _, event ->
                when (event) {
                    Lifecycle.Event.ON_PAUSE -> host.web.onPause()
                    Lifecycle.Event.ON_RESUME -> host.web.onResume()
                    else -> {}
                }
            }
            lifecycle.addObserver(observer)
            onDispose { lifecycle.removeObserver(observer) }
        }
        AndroidView(
            factory = { host.web },
            modifier = modifier,
            update = {
                if (navAction != null) {
                    if (!host.navConsumed) { host.navConsumed = true; host.navigate(navAction); it.post { onNavActionDone() } }
                } else {
                    host.navConsumed = false
                    host.load(port, path, reloadToken)
                }
            },
            onRelease = { host.destroy() },
        )
    }
}
