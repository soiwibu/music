package io.github.soiwibu.mayhat

import android.app.AlertDialog
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.widget.Toast
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/**
 * New versions of the app from inside the app (the user asked 2026-12-01: no more downloading APK files by hand).
 * A small file next to the newest signed app on GitHub (release "android-latest") says its number; when it is newer than
 * this app, a box offers it. "Cập nhật" downloads it and hands it to Android's installer, which asks the user to confirm
 * (the very first time Android also asks to allow MyFLAC to install apps).
 */
object Updater {
    private const val INFO = "https://github.com/soiwibu/music/releases/download/android-latest/latest.json"
    private const val EVERY_MS = 30 * 60 * 1000L
    const val ACTION_DONE = "io.github.soiwibu.mayhat.INSTALL_DONE"
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var busy = false
    /** waiting for the user to allow installing apps in Settings; carries on when they come back */
    private var waiting: JSONObject? = null
    private var shown: AlertDialog? = null

    private fun prefs(ctx: Context) = ctx.getSharedPreferences("update", Context.MODE_PRIVATE)
    private fun infoUrl(ctx: Context) = (if (BuildConfig.DEBUG) prefs(ctx).getString("url", null) else null) ?: INFO

    /** test builds: point the check somewhere else (CI's fake server) */
    fun setTestUrl(ctx: Context, url: String) { prefs(ctx).edit().putString("url", url).putLong("last", 0).apply() }

    /** the app came on screen: look for a new version now and then (at most every 30 minutes); or the page's
     *  "Kiểm tra cập nhật" button asked (force: now, even after "Để sau"). [told] hears "new", "latest", "busy" or "error". */
    fun check(act: MainActivity, force: Boolean = false, told: ((String, String) -> Unit)? = null) {
        testServer = BuildConfig.DEBUG && prefs(act).getString("url", null) != null
        waiting?.let { w -> waiting = null; if (act.packageManager.canRequestPackageInstalls()) { download(act, w); told?.invoke("new", w.optString("name", "")) }; return }
        val p = prefs(act)
        val now = System.currentTimeMillis()
        if (busy) { told?.invoke("busy", ""); return } // a check or a download is already on its way
        if (!force && now - p.getLong("last", 0) < EVERY_MS) return
        busy = true
        val url = infoUrl(act)
        Thread {
            try {
                val j = JSONObject(String(get(url).readBytes()))
                p.edit().putLong("last", now).apply()
                val vc = j.getLong("versionCode")
                Log.i(WebHost.TAG, "update check: newest $vc, this ${BuildConfig.VERSION_CODE}")
                val newer = vc > BuildConfig.VERSION_CODE
                if (newer && (force || p.getLong("later", 0) != vc)) main.post { offer(act, j) }
                told?.let { t -> main.post { t(if (newer) "new" else "latest", j.optString("name", "")) } }
            } catch (e: Throwable) {
                Log.w(WebHost.TAG, "update check", e)
                told?.let { t -> main.post { t("error", "") } }
            }
            finally { busy = false }
        }.start()
    }

    /** test builds pointed at CI's fake server may use it; everything else must be GitHub */
    @Volatile private var testServer = false

    /** new versions come only from GitHub, over https (every redirect is checked too) */
    private fun trusted(u: String): Boolean {
        if (BuildConfig.DEBUG && testServer) return true
        val x = try { URL(u) } catch (e: Throwable) { return false }
        val h = (x.host ?: "").lowercase()
        return x.protocol == "https" && (h == "github.com" || h.endsWith(".githubusercontent.com"))
    }

    private fun get(url: String): java.io.InputStream {
        var u = url
        repeat(5) {
            if (!trusted(u)) throw java.io.IOException("not a GitHub https address")
            val c = URL(u).openConnection() as HttpURLConnection
            c.connectTimeout = 15000; c.readTimeout = 30000
            c.instanceFollowRedirects = false
            c.setRequestProperty("Cache-Control", "no-cache")
            val code = c.responseCode
            if (code in 300..399) { u = URL(URL(u), c.getHeaderField("Location")).toString(); c.disconnect(); return@repeat }
            if (code != 200) { c.disconnect(); throw java.io.IOException("HTTP $code") }
            return c.inputStream
        }
        throw java.io.IOException("too many redirects")
    }

    private fun offer(act: MainActivity, j: JSONObject) {
        if (act.isFinishing || act.isDestroyed || shown?.isShowing == true) return
        val name = j.optString("name", "")
        val notes = j.optString("notes", "")
        val msg = (if (notes.isNotEmpty()) "$notes\n\n" else "") +
            "Bấm Cập nhật: app tự tải về và cài. Android sẽ hỏi xác nhận, nhạc dừng vài giây trong lúc cài."
        shown = AlertDialog.Builder(act)
            .setTitle("Có bản MyFLAC mới" + if (name.isNotEmpty()) " ($name)" else "")
            .setMessage(msg)
            .setPositiveButton("Cập nhật") { _, _ -> start(act, j) }
            .setNegativeButton("Để sau") { _, _ -> prefs(act).edit().putLong("later", j.getLong("versionCode")).apply() }
            .show()
    }

    private fun start(act: MainActivity, j: JSONObject) {
        if (!act.packageManager.canRequestPackageInstalls()) {
            // first time: Android wants the user to allow MyFLAC to install apps
            waiting = j
            Toast.makeText(act, "Bật \"Cho phép từ nguồn này\" rồi quay lại app nha", Toast.LENGTH_LONG).show()
            try { act.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + act.packageName))) }
            catch (e: Throwable) { waiting = null; Log.w(WebHost.TAG, "install permission", e) }
            return
        }
        download(act, j)
    }

    private fun download(act: MainActivity, j: JSONObject) {
        if (busy) return
        busy = true
        val app = act.applicationContext
        val box = AlertDialog.Builder(act).setTitle("Đang tải bản mới…").setMessage("0%").setCancelable(false).show()
        shown = box
        Thread {
            val f = File(app.cacheDir, "update.apk")
            try {
                val c = get(j.getString("url"))
                val total = j.optLong("size", -1)
                val md = MessageDigest.getInstance("SHA-256")
                var got = 0L; var lastPct = -1
                c.use { inp -> f.outputStream().use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = inp.read(buf); if (n < 0) break
                        out.write(buf, 0, n); md.update(buf, 0, n); got += n
                        if (total > 0) { val pct = (got * 100 / total).toInt(); if (pct != lastPct) { lastPct = pct; main.post { box.setMessage("$pct%") } } }
                    }
                } }
                val sha = md.digest().joinToString("") { "%02x".format(it) }
                // the file must be exactly the one latest.json describes (Android itself also refuses an app signed with another key)
                val want = j.optString("sha256", "").lowercase()
                if (!Regex("[0-9a-f]{64}").matches(want) || want != sha) throw java.io.IOException("file check failed")
                if (total > 0 && got != total) throw java.io.IOException("file size wrong")
                main.post { box.setMessage("Đang mở trình cài đặt của Android…") }
                install(app, f)
                main.postDelayed({ try { box.dismiss() } catch (_: Throwable) {} }, 1500)
            } catch (e: Throwable) {
                Log.w(WebHost.TAG, "update download", e)
                f.delete()
                main.post {
                    try { box.dismiss() } catch (_: Throwable) {}
                    Toast.makeText(app, "Tải bản mới không được, thử lại sau nha", Toast.LENGTH_LONG).show()
                }
            } finally { busy = false }
        }.start()
    }

    private fun install(ctx: Context, f: File) {
        val pi = ctx.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(ctx.packageName)
        // after the first update the app itself is the installer, and Android 12+ may then skip the question
        if (Build.VERSION.SDK_INT >= 31) params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        val id = pi.createSession(params)
        pi.openSession(id).use { s ->
            s.openWrite("base.apk", 0, f.length()).use { out -> f.inputStream().use { it.copyTo(out) }; s.fsync(out) }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            val done = PendingIntent.getBroadcast(ctx, id, Intent(ctx, Done::class.java).setAction(ACTION_DONE), flags)
            s.commit(done.intentSender)
        }
        Log.i(WebHost.TAG, "update handed to the installer")
    }

    /** Android's installer answers here: show its question, or say what went wrong */
    class Done : BroadcastReceiver() {
        override fun onReceive(ctx: Context, i: Intent) {
            when (val st = i.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
                PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                    @Suppress("DEPRECATION")
                    val ask = i.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: return
                    ask.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    try { ctx.startActivity(ask) } catch (e: Throwable) { Log.w(WebHost.TAG, "installer question", e) }
                }
                PackageInstaller.STATUS_SUCCESS -> Log.i(WebHost.TAG, "update installed")
                else -> {
                    Log.w(WebHost.TAG, "update not installed: $st ${i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)}")
                    if (st != PackageInstaller.STATUS_FAILURE_ABORTED) Toast.makeText(ctx, "Cài bản mới không được (mã $st)", Toast.LENGTH_LONG).show()
                }
            }
        }
    }
}
