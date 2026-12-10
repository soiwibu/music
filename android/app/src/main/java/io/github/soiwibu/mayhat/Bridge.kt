package io.github.soiwibu.mayhat

import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Base64
import android.webkit.JavascriptInterface

/** window.MHDNative in the page. Called on a WebView thread; everything is handed to the main thread. */
class Bridge(private val gen: Int) {
    private val main = Handler(Looper.getMainLooper())

    // a page from a WebView that was let go must not change anything any more
    private fun post(f: () -> Unit) = main.post { if (WebHost.generation == gen) f() }

    @JavascriptInterface
    fun meta(title: String?, artist: String?, album: String?) = post {
        val t = title ?: ""; val a = artist ?: ""; val b = album ?: ""
        if (t != Now.title || a != Now.artist || b != Now.album) {
            Now.title = t; Now.artist = a; Now.album = b
            if (t.isEmpty()) Now.state = "none"
            Now.saveText()
            PlayerService.refresh()
        }
        WebHost.pageReadyCheck()
    }

    @JavascriptInterface
    fun art(b64: String?) {
        val bytes = try { if (b64.isNullOrEmpty()) null else Base64.decode(b64, Base64.DEFAULT) } catch (e: Throwable) { null }
        val bmp = try { bytes?.let { BitmapFactory.decodeByteArray(it, 0, it.size) } } catch (e: Throwable) { null }
        post {
            Now.art = bmp
            Now.saveArt(bytes)
            PlayerService.refresh()
        }
    }

    @JavascriptInterface
    fun state(s: String?) = post {
        val v = s ?: "none"
        if (v != Now.state) {
            if (Now.positionAt != 0L) { Now.positionMs = Now.positionNow(); Now.positionAt = SystemClock.elapsedRealtime() }
            Now.state = v
            PlayerService.refresh()
            WebHost.activityChanged()
        }
    }

    @JavascriptInterface
    fun pos(duration: Double, position: Double, rate: Double) = post {
        if (duration < 0) { Now.durationMs = -1; Now.positionMs = 0; Now.positionAt = 0 }
        else {
            Now.durationMs = if (duration.isFinite()) (duration * 1000).toLong() else -1L
            Now.positionMs = (position * 1000).toLong()
            Now.rate = if (rate.isFinite() && rate > 0) rate.toFloat() else 1f
            Now.positionAt = SystemClock.elapsedRealtime()
        }
        PlayerService.refresh()
    }

    @JavascriptInterface
    fun handlers(list: String?) = post { WebHost.handlers = (list ?: "").split(",").filter { it.isNotEmpty() }.toSet(); WebHost.pageReadyCheck() }

    @JavascriptInterface
    fun media(on: Boolean) = post {
        if (on != Now.sounding) {
            Now.sounding = on
            if (Now.state == "none") PlayerService.refresh()
            PlayerService.soundChanged()
            WebHost.activityChanged()
        }
    }

    /** the page's full screen button: hide or show the phone's status and navigation bars */
    @JavascriptInterface
    fun full(on: Boolean) = post { WebHost.setPageFull(on) }

    /** the page's "Kiểm tra cập nhật" button: look for a new app version now; the answer goes back to the page's log */
    @JavascriptInterface
    fun checkUpdate() = post {
        val tell = { st: String, name: String ->
            WebHost.web?.evaluateJavascript("window.__mhdUpdate&&window.__mhdUpdate(${org.json.JSONObject.quote(st)},${org.json.JSONObject.quote(name)})", null)
            Unit
        }
        val act = WebHost.activity
        if (act == null || act.isFinishing || act.isDestroyed) tell("error", "") else Updater.check(act, force = true, told = tell)
    }

    /** the PEQ for the whole phone: the page's PEQ state (JSON) each time it changes; answers with the effect's status (JSON) */
    @JavascriptInterface
    fun sysPeq(json: String?): String = if (WebHost.generation == gen) SysPeq.set(json) else SysPeq.status

    @JavascriptInterface
    fun sysPeqStatus(): String = SysPeq.status

    @JavascriptInterface
    fun net() { Now.lastNet = SystemClock.elapsedRealtime(); post { PlayerService.soundChanged() } }
}
