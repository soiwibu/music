package io.github.soiwibu.mayhat

import android.annotation.SuppressLint
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.MutableContextWrapper
import android.graphics.Bitmap
import android.graphics.Color
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature

/**
 * The app's screen part: one WebView with the web app, kept here (not in the screen) so music goes on when the screen
 * is closed. When nothing plays and the app is not on screen for a while, the WebView is let go to give its memory back;
 * only the small player notification stays. Opening the app (or Play in the notification) makes it again.
 */
@SuppressLint("StaticFieldLeak")
object WebHost {
    const val TAG = "MayHat"
    const val HOME = "https://soiwibu.github.io/music/"
    /** let go of the screen part this long after the app was left with nothing playing */
    private const val IDLE_MS = 60_000L
    /** a song download started this recently counts as busy (offline saving runs in the page) */
    private const val NET_MS = 180_000L

    var web: WebView? = null
        private set
    private var wrap: MutableContextWrapper? = null
    var generation = 0
        private set
    var home = HOME
    var handlers: Set<String> = emptySet()
    /** what to do once the page has opened (Play pressed in the notification while the screen part was gone) */
    private var pending: String? = null
    private var pendingSince = 0L
    var activity: MainActivity? = null
        private set
    private val main = Handler(Looper.getMainLooper())
    private lateinit var appCtx: Context
    private var shimJs = ""

    val alive get() = web != null

    fun init(ctx: Context) { appCtx = ctx.applicationContext }

    fun ensure(ctx: Context): WebView {
        web?.let { return it }
        appCtx = ctx.applicationContext
        if (shimJs.isEmpty()) shimJs = appCtx.assets.open("shim.js").bufferedReader().use { it.readText() }
        val w = MutableContextWrapper(appCtx)
        wrap = w
        val gen = ++generation
        handlers = emptySet()
        val v = WebView(w)
        v.setBackgroundColor(Color.TRANSPARENT)
        v.isVerticalScrollBarEnabled = false
        v.overScrollMode = View.OVER_SCROLL_NEVER
        with(v.settings) {
            javaScriptEnabled = true
            domStorageEnabled = true
            @Suppress("DEPRECATION")
            databaseEnabled = true
            mediaPlaybackRequiresUserGesture = false
            allowFileAccess = false
            allowContentAccess = true
            setSupportMultipleWindows(false)
            javaScriptCanOpenWindowsAutomatically = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            textZoom = 100
            setSupportZoom(false)
            builtInZoomControls = false
            displayZoomControls = false
            loadWithOverviewMode = false
            useWideViewPort = true
            offscreenPreRaster = false
        }
        v.addJavascriptInterface(Bridge(gen), "MHDNative")
        val origin = Uri.parse(home).let { it.scheme + "://" + it.authority }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            WebViewCompat.addDocumentStartJavaScript(v, shimJs, setOf(origin))
        }
        v.webViewClient = Client()
        v.webChromeClient = Chrome()
        web = v
        v.loadUrl(home)
        Log.i(TAG, "screen part made (#$gen)")
        return v
    }

    fun attach(act: MainActivity, parent: ViewGroup) {
        val v = ensure(act)
        activity = act
        wrap?.baseContext = act
        (v.parent as? ViewGroup)?.takeIf { it !== parent }?.removeView(v)
        if (v.parent == null) parent.addView(v, 0, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        main.removeCallbacks(releaseCheck)
    }

    fun detach(act: MainActivity) {
        if (activity !== act) return
        activity = null
        val v = web ?: return
        (v.parent as? ViewGroup)?.removeView(v)
        wrap?.baseContext = appCtx
    }

    /** the app left the screen, or the music stopped while it is away */
    fun activityChanged() {
        if (activity?.onScreen == true || web == null) return
        releaseSoon(IDLE_MS)
    }

    fun releaseSoon(delay: Long) {
        if (web == null) return
        main.removeCallbacks(releaseCheck)
        main.postDelayed(releaseCheck, delay)
    }

    private val releaseCheck = object : Runnable {
        override fun run() {
            val v = web ?: return
            val busyFor = NET_MS - (SystemClock.elapsedRealtime() - Now.lastNet)
            when {
                activity?.onScreen == true -> return
                Now.sounding || Now.state == "playing" || pending != null -> main.postDelayed(this, IDLE_MS)
                busyFor > 0 -> main.postDelayed(this, busyFor + 1000)
                activity?.inFullscreen == true -> main.postDelayed(this, IDLE_MS)
                else -> release(v)
            }
        }
    }

    private fun release(v: WebView) {
        Log.i(TAG, "letting go of the screen part (#$generation)")
        generation++ // the old page can't change anything any more
        web = null
        handlers = emptySet()
        Now.sounding = false
        if (Now.state == "playing") Now.state = "paused"
        Now.positionMs = Now.positionNow(); Now.positionAt = 0
        Now.saveText()
        (v.parent as? ViewGroup)?.removeView(v)
        try {
            v.stopLoading()
            v.loadUrl("about:blank")
            v.onPause()
            v.removeAllViews()
            v.destroy()
        } catch (e: Throwable) { Log.w(TAG, "destroy", e) }
        wrap = null
        setPageFull(false)
        activity?.webGone()
        PlayerService.refresh()
        PlayerService.soundChanged()
    }

    // ---------- from the notification / headset ----------
    fun act(name: String, arg: Double = 0.0) {
        main.post {
            if (web == null) {
                if (name == "pause") return@post
                pending = name; pendingSince = SystemClock.elapsedRealtime()
                ensure(appCtx)
                main.postDelayed(pendingTimeout, 45_000)
                return@post
            }
            if (pending != null && !ready()) { pending = name; return@post } // still opening: the newest press wins
            run(name, arg)
        }
    }

    private val pendingTimeout = Runnable { if (pending != null) { Log.w(TAG, "page did not open in time for '$pending'"); pending = null; activityChanged() } }

    private fun ready() = Now.title.isNotEmpty() && handlers.contains("play")

    /** the page told us something: if it has opened on the song now, do what was waiting */
    fun pageReadyCheck() {
        val p = pending ?: return
        if (!ready()) return
        pending = null
        main.removeCallbacks(pendingTimeout)
        // a moment for the page to finish opening the song before pressing Play
        main.postDelayed({ run(p, 0.0) }, 300)
    }

    private fun run(name: String, arg: Double) {
        val js = "window.__mhd&&window.__mhd.act(" + quote(name) + "," + (if (arg.isFinite()) arg else 0.0) + ")"
        web?.evaluateJavascript(js, null)
    }

    /** the page asked for full screen (its player's button); the open screen hides the phone's bars */
    var pageFull = false
        private set

    fun setPageFull(on: Boolean) {
        if (on == pageFull) return
        pageFull = on
        Log.i(TAG, "full screen " + (if (on) "on" else "off"))
        activity?.pageFullChanged()
    }

    /** Back while the page is full screen: the page leaves full screen itself (its player shrinks back too) */
    fun exitPageFull() {
        val v = web
        if (v == null) { setPageFull(false); return }
        v.evaluateJavascript("!!(window.__mhd&&window.__mhd.exitFull&&window.__mhd.exitFull())") { r -> Log.i(TAG, "page left full screen: $r"); if (r != "true") setPageFull(false) }
    }

    fun back(done: (Boolean) -> Unit) {
        val v = web ?: return done(false)
        v.evaluateJavascript("!!(window.__mhd&&window.__mhd.back())") { r -> done(r == "true") }
    }

    /** the answer from Google's sign-in, handed to the page as if Google's own page had sent it back */
    fun authResult(fragment: String) {
        main.post {
            val v = web ?: return@post
            val target = home + "#" + fragment
            // Only the part after # differs from the open page, so a plain load would not reload it: put the answer in the
            // address and reload, like coming back from Google's page.
            if ((v.url ?: "").startsWith(home)) v.evaluateJavascript("history.replaceState(null,'',${quote(target)});location.reload()", null)
            else v.loadUrl(target)
            v.postDelayed({ v.clearHistory() }, 3000)
        }
    }

    private fun quote(s: String) = "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"") + "\""

    private class Client : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            val u = request.url
            if (Auth.isGoogleSignIn(u)) { Auth.start(appCtx, u); return true }
            if (!request.isForMainFrame) return false
            val s = u.toString()
            if (s.startsWith(home) || s.startsWith("about:")) return false
            openOutside(u)
            return true
        }

        override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
            // a new page (reload, sign-in answer) starts out of full screen
            if (view === web) setPageFull(false)
            // older WebViews without document-start scripts: add it as early as we can
            if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT) && url != null && url.startsWith(home)) view.evaluateJavascript(shimJs, null)
        }

        override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail): Boolean {
            // the page's process died (Android took its memory): start over cleanly instead of closing the app
            Log.w(TAG, "page process gone, crash=${detail.didCrash()}")
            if (view === web) {
                generation++
                web = null
                handlers = emptySet()
                Now.sounding = false
                if (Now.state == "playing") Now.state = "paused"
                (view.parent as? ViewGroup)?.removeView(view)
                try { view.destroy() } catch (_: Throwable) {}
                setPageFull(false)
                activity?.webGone()
                PlayerService.refresh(); PlayerService.soundChanged()
            }
            return true
        }
    }

    private class Chrome : WebChromeClient() {
        override fun onShowFileChooser(view: WebView, cb: ValueCallback<Array<Uri>>, params: FileChooserParams): Boolean {
            val a = activity ?: return false
            return a.pickFiles(cb, params)
        }
        override fun onShowCustomView(view: View, callback: CustomViewCallback) {
            val a = activity
            if (a == null) { callback.onCustomViewHidden(); return }
            a.showFullscreen(view, callback)
        }
        override fun onHideCustomView() { activity?.hideFullscreen() }
        override fun getDefaultVideoPoster(): Bitmap = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888)
    }

    fun openOutside(u: Uri) {
        // only ordinary web and mail links leave the app (never intent:, file:, content: or other app-internal kinds)
        if (u.scheme !in setOf("https", "http", "mailto")) { Log.w(TAG, "not opened: ${u.scheme} link"); return }
        try {
            val i = Intent(Intent.ACTION_VIEW, u).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            (activity ?: appCtx).startActivity(i)
        } catch (e: ActivityNotFoundException) { Log.w(TAG, "no app for $u") }
    }
}
