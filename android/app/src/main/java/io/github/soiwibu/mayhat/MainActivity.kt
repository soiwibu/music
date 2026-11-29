package io.github.soiwibu.mayhat

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.DocumentsContract
import android.provider.Settings
import android.util.Log
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebView
import android.widget.FrameLayout

class MainActivity : Activity() {
    private lateinit var root: FrameLayout
    var onScreen = false
        private set
    private var fullView: View? = null
    private var fullCb: WebChromeClient.CustomViewCallback? = null
    val inFullscreen get() = fullView != null
    private var fileCb: ValueCallback<Array<Uri>>? = null

    companion object {
        private const val RC_FILES = 11
        private const val RC_TREE = 12
        private const val RC_NOTE = 13
        private val AUDIO_EXT = Regex("\\.(flac|opus|ogg|oga|mp3|m4a|aac|alac|wav|aif|aiff|webm|mka|wv|ape|dsf|jpg|jpeg|png|webp|lrc)$", RegexOption.IGNORE_CASE)
    }

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (BuildConfig.DEBUG) {
            WebView.setWebContentsDebuggingEnabled(true)
            intent?.getStringExtra("url")?.let { if (!WebHost.alive) WebHost.home = it }
        }
        root = FrameLayout(this)
        setContentView(root)
        barIcons()
        PlayerService.start(this)
        askOnce()
    }

    override fun onStart() {
        super.onStart()
        onScreen = true
        WebHost.attach(this, root)
        if (WebHost.pageFull) bars(false)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        // some phones bring the bars back after a dialog or the notification shade: hide them again
        if (hasFocus && (WebHost.pageFull || fullView != null)) bars(false)
    }

    override fun onStop() {
        onScreen = false
        super.onStop()
        WebHost.activityChanged()
    }

    override fun onDestroy() {
        hideFullscreen()
        fileCb?.onReceiveValue(null); fileCb = null
        WebHost.detach(this)
        super.onDestroy()
    }

    /** the screen part was let go while this screen still existed (only in the background) */
    fun webGone() {
        if (onScreen) WebHost.attach(this, root)
    }

    // Back while the player is full screen: caught before the page sees the key, so it always leaves full screen
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.keyCode == KeyEvent.KEYCODE_BACK && fullView == null && WebHost.pageFull) {
            if (event.action == KeyEvent.ACTION_UP && !event.isCanceled) { Log.i(WebHost.TAG, "back: leave full screen"); WebHost.exitPageFull() }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (fullView != null) { hideFullscreen(); return }
        if (WebHost.pageFull) { WebHost.exitPageFull(); return }
        WebHost.back { handled -> if (!handled && !isFinishing) moveTaskToBack(true) }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // light/dark switched while open: the bars follow (the page follows by itself)
        if ((newConfig.uiMode and Configuration.UI_MODE_NIGHT_MASK) != (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK)) recreate()
    }

    /** dark icons on the light bars, light icons in dark mode (the theme alone did not do it on Android 15) */
    private fun barIcons() {
        if (Build.VERSION.SDK_INT < 30) return
        val night = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        val mask = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
        window.insetsController?.setSystemBarsAppearance(if (night) 0 else mask, mask)
    }

    // ---------- first start: notifications (Android 13+) and running in the background ----------
    private fun askOnce() {
        val p = getSharedPreferences("app", MODE_PRIVATE)
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED && !p.getBoolean("askedNote", false)) {
            p.edit().putBoolean("askedNote", true).apply()
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), RC_NOTE)
            return
        }
        askBattery()
    }

    @SuppressLint("BatteryLife")
    private fun askBattery() {
        val p = getSharedPreferences("app", MODE_PRIVATE)
        if (p.getBoolean("askedBattery", false)) return
        p.edit().putBoolean("askedBattery", true).apply()
        val pm = getSystemService(PowerManager::class.java)
        if (pm.isIgnoringBatteryOptimizations(packageName)) return
        try { startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))) }
        catch (e: Throwable) { Log.w(WebHost.TAG, "battery ask", e) }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == RC_NOTE) { PlayerService.refresh(); askBattery() }
    }

    // ---------- full screen (the player's full screen button) ----------
    fun showFullscreen(v: View, cb: WebChromeClient.CustomViewCallback) {
        if (fullView != null) { cb.onCustomViewHidden(); return }
        fullView = v; fullCb = cb
        (window.decorView as ViewGroup).addView(v, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        bars(false)
    }

    /** the page's own full screen (the player's button) went on or off */
    fun pageFullChanged() {
        if (fullView == null) bars(!WebHost.pageFull)
    }

    fun hideFullscreen() {
        val v = fullView ?: return
        fullView = null
        (window.decorView as ViewGroup).removeView(v)
        bars(!WebHost.pageFull)
        val cb = fullCb; fullCb = null
        try { cb?.onCustomViewHidden() } catch (_: Throwable) {}
    }

    private fun bars(show: Boolean) {
        // full screen also draws next to the camera cut-out (no black strip); the page keeps its buttons clear of it
        // itself (viewport-fit=cover + safe-area insets)
        if (Build.VERSION.SDK_INT >= 28) {
            val mode = if (show) WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_DEFAULT else WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            val lp = window.attributes
            if (lp.layoutInDisplayCutoutMode != mode) { lp.layoutInDisplayCutoutMode = mode; window.attributes = lp }
        }
        if (Build.VERSION.SDK_INT >= 30) {
            val c = window.insetsController ?: return
            if (show) c.show(WindowInsets.Type.systemBars())
            else { c.hide(WindowInsets.Type.systemBars()); c.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE }
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = if (show) 0 else
                (View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or View.SYSTEM_UI_FLAG_LAYOUT_STABLE)
        }
    }

    // ---------- picking songs for the Local library ----------
    fun pickFiles(cb: ValueCallback<Array<Uri>>, params: WebChromeClient.FileChooserParams): Boolean {
        fileCb?.onReceiveValue(null)
        fileCb = cb
        return try {
            if (params.mode == 2 /* folder: <input webkitdirectory> */) {
                startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), RC_TREE)
            } else {
                val i = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                if (params.mode == WebChromeClient.FileChooserParams.MODE_OPEN_MULTIPLE) i.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                startActivityForResult(i, RC_FILES)
            }
            true
        } catch (e: ActivityNotFoundException) { fileCb = null; false }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            Auth.RC -> Auth.onResult(this, resultCode, data)
            RC_FILES -> {
                val cb = fileCb; fileCb = null
                if (resultCode != RESULT_OK || data == null) { cb?.onReceiveValue(null); return }
                val out = ArrayList<Uri>()
                data.clipData?.let { c -> for (k in 0 until c.itemCount) out.add(c.getItemAt(k).uri) }
                if (out.isEmpty()) data.data?.let { out.add(it) }
                cb?.onReceiveValue(out.toTypedArray())
            }
            RC_TREE -> {
                val cb = fileCb; fileCb = null
                val tree = data?.data
                if (resultCode != RESULT_OK || tree == null) { cb?.onReceiveValue(null); return }
                // every song and picture inside the folder (and its folders)
                Thread {
                    val out = ArrayList<Uri>()
                    try { walk(tree, DocumentsContract.getTreeDocumentId(tree), out, 0) } catch (e: Throwable) { Log.w(WebHost.TAG, "folder", e) }
                    runOnUiThread { cb?.onReceiveValue(out.toTypedArray()) }
                }.start()
            }
        }
    }

    private fun walk(tree: Uri, docId: String, out: ArrayList<Uri>, depth: Int) {
        if (depth > 10 || out.size > 20000) return
        val kids = DocumentsContract.buildChildDocumentsUriUsingTree(tree, docId)
        contentResolver.query(kids, arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_MIME_TYPE), null, null, null)?.use { c ->
            while (c.moveToNext()) {
                val id = c.getString(0) ?: continue
                val name = c.getString(1) ?: ""
                val mime = c.getString(2) ?: ""
                if (mime == DocumentsContract.Document.MIME_TYPE_DIR) walk(tree, id, out, depth + 1)
                else if (AUDIO_EXT.containsMatchIn(name) || mime.startsWith("audio/")) out.add(DocumentsContract.buildDocumentUriUsingTree(tree, id))
            }
        }
    }
}
