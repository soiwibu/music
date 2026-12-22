package io.github.soiwibu.mayhat

import android.app.Application
import android.content.BroadcastReceiver
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log

class App : Application() {
    override fun onCreate() {
        super.onCreate()
        WebHost.init(this)
        Now.load(this)
        SysPeq.init(this) // the whole-phone PEQ, if it was on: back on right away
        if (BuildConfig.DEBUG) tests()
    }

    /** test builds only: CI steers the app with "adb shell am broadcast -a io.github.soiwibu.mayhat.<name>" */
    private fun tests() {
        // --es mode white|black|"": a plain picture on the player card
        onTest("CARD_TEST") { _, i -> Card.test = i.getStringExtra("mode") ?: ""; PlayerService.refresh() }
        // [--ei set <volume>] [--ez plug false]: as if headphones were just plugged in
        onTest("EARS_TEST") { c, i ->
            val am = c.getSystemService(AudioManager::class.java)
            val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
            val set = i.getIntExtra("set", -1)
            if (set >= 0) am.setStreamVolume(AudioManager.STREAM_MUSIC, minOf(set, max), 0)
            if (i.getBooleanExtra("plug", true)) PlayerService.me?.earsOn()
            // what the volume is after the app's own checks (they run right away and 0.8 s, 2.5 s later)
            Handler(Looper.getMainLooper()).postDelayed({
                Log.i(WebHost.TAG, "volume now ${am.getStreamVolume(AudioManager.STREAM_MUSIC)} of $max (set $set)")
            }, 3000)
        }
        // logs how often the notification was re-posted
        onTest("COUNTS") { _, _ -> Log.i(WebHost.TAG, "counts updates=${PlayerService.updates} notifies=${PlayerService.notifies}") }
        // measures the whole-phone PEQ (files/peqprobe.json)
        onTest("PEQ_PROBE") { c, _ -> PeqProbe.start(c) }
    }

    private fun onTest(name: String, f: (Context, Intent) -> Unit) {
        val r = object : BroadcastReceiver() { override fun onReceive(c: Context, i: Intent) = f(c, i) }
        val on = IntentFilter("io.github.soiwibu.mayhat.$name")
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(r, on, RECEIVER_EXPORTED) else registerReceiver(r, on)
    }

    // Android asks for memory back: if the screen part sits unused in the background, let it go now instead of later.
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND) WebHost.releaseSoon(0)
        // the phone is short of memory while music plays: the page lets go of every song it keeps except the one playing
        // (so Android does not kill the page and stop the music). At most once every 30 s.
        val low = level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW || level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL ||
            level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND
        val now = SystemClock.elapsedRealtime()
        if (low && Now.playing && now - memLowAt > 30_000) {
            memLowAt = now
            Log.i(WebHost.TAG, "memory low ($level): page frees kept songs")
            WebHost.web?.evaluateJavascript("window.__mhdMemLow&&window.__mhdMemLow()", null)
        }
    }
    private var memLowAt = 0L
}
