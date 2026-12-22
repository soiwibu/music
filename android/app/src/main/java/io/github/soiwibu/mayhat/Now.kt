package io.github.soiwibu.mayhat

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.SystemClock
import java.io.File

/** What is playing, as the web app last told it. Kept on disk too, so the notification still shows the song after the
 *  screen part is let go, after an app update and after the phone restarts. */
object Now {
    var title = ""
    var artist = ""
    var album = ""
    var art: Bitmap? = null
    /** "playing" / "paused" / "none", as the web app says */
    var state = "none"
    /** sound is really coming out of the page */
    var sounding = false
    var durationMs = -1L
    var positionMs = 0L
    var rate = 1f
    /** when positionMs was true (elapsedRealtime) */
    var positionAt = 0L
    /** a song download (alt=media) started at this time (elapsedRealtime) */
    var lastNet = 0L
    /** a song download started this recently counts as busy (offline saving runs in the page) */
    private const val NET_MS = 180_000L

    private lateinit var appCtx: Context
    private val artFile get() = File(appCtx.filesDir, "now-art.jpg")

    val playing get() = if (state == "none") sounding else state == "playing"

    /** how much longer (ms) a song download counts as going on; 0 or less: none */
    fun netBusyMs() = NET_MS - (SystemClock.elapsedRealtime() - lastNet)

    fun positionNow(): Long {
        if (!playing || positionAt == 0L) return positionMs
        val p = positionMs + ((SystemClock.elapsedRealtime() - positionAt) * rate).toLong()
        return if (durationMs > 0) p.coerceAtMost(durationMs) else p
    }

    fun load(ctx: Context) {
        appCtx = ctx.applicationContext
        val p = appCtx.getSharedPreferences("now", Context.MODE_PRIVATE)
        title = p.getString("title", "") ?: ""
        artist = p.getString("artist", "") ?: ""
        album = p.getString("album", "") ?: ""
        durationMs = p.getLong("dur", -1L)
        positionMs = p.getLong("pos", 0L)
        state = if (title.isEmpty()) "none" else "paused"
        art = try { if (artFile.exists()) BitmapFactory.decodeFile(artFile.path) else null } catch (e: Throwable) { null }
    }

    fun saveText() {
        if (!::appCtx.isInitialized) return
        appCtx.getSharedPreferences("now", Context.MODE_PRIVATE).edit()
            .putString("title", title).putString("artist", artist).putString("album", album)
            .putLong("dur", durationMs).putLong("pos", positionNow()).apply()
    }

    fun saveArt(jpeg: ByteArray?) {
        if (!::appCtx.isInitialized) return
        Thread {
            try { if (jpeg == null || jpeg.isEmpty()) artFile.delete() else artFile.writeBytes(jpeg) } catch (_: Throwable) {}
        }.start()
    }
}
