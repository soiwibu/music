package io.github.soiwibu.mayhat

import android.app.Application
import android.content.ComponentCallbacks2

class App : Application() {
    override fun onCreate() {
        super.onCreate()
        WebHost.init(this)
        Now.load(this)
        SysPeq.init(this) // the whole-phone PEQ, if it was on: back on right away
        if (BuildConfig.DEBUG) {
            // CI: adb shell am broadcast -a io.github.soiwibu.mayhat.CARD_TEST --es mode white|black|""
            val r = object : android.content.BroadcastReceiver() {
                override fun onReceive(c: android.content.Context, i: android.content.Intent) { Card.test = i.getStringExtra("mode") ?: ""; PlayerService.refresh() }
            }
            val f = android.content.IntentFilter("io.github.soiwibu.mayhat.CARD_TEST")
            if (android.os.Build.VERSION.SDK_INT >= 33) registerReceiver(r, f, android.content.Context.RECEIVER_EXPORTED) else registerReceiver(r, f)
            // CI: adb shell am broadcast -a io.github.soiwibu.mayhat.EARS_TEST  -> as if headphones were just plugged in
            val re = object : android.content.BroadcastReceiver() {
                override fun onReceive(c: android.content.Context, i: android.content.Intent) {
                    val am = c.getSystemService(android.media.AudioManager::class.java)
                    val set = i.getIntExtra("set", -1)
                    if (set >= 0) am.setStreamVolume(android.media.AudioManager.STREAM_MUSIC, minOf(set, am.getStreamMaxVolume(android.media.AudioManager.STREAM_MUSIC)), 0)
                    if (i.getBooleanExtra("plug", true)) PlayerService.me?.earsOn()
                    // what the volume is after the app's own checks (they run right away and 0.8 s, 2.5 s later)
                    android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                        android.util.Log.i(WebHost.TAG, "volume now ${am.getStreamVolume(android.media.AudioManager.STREAM_MUSIC)} of ${am.getStreamMaxVolume(android.media.AudioManager.STREAM_MUSIC)} (set $set)")
                    }, 3000)
                }
            }
            val fe = android.content.IntentFilter("io.github.soiwibu.mayhat.EARS_TEST")
            if (android.os.Build.VERSION.SDK_INT >= 33) registerReceiver(re, fe, android.content.Context.RECEIVER_EXPORTED) else registerReceiver(re, fe)
            // CI: adb shell am broadcast -a io.github.soiwibu.mayhat.COUNTS  -> logs how often the notification was re-posted
            val rc = object : android.content.BroadcastReceiver() {
                override fun onReceive(c: android.content.Context, i: android.content.Intent) {
                    android.util.Log.i(WebHost.TAG, "counts updates=${PlayerService.updates} notifies=${PlayerService.notifies}")
                }
            }
            val fc = android.content.IntentFilter("io.github.soiwibu.mayhat.COUNTS")
            if (android.os.Build.VERSION.SDK_INT >= 33) registerReceiver(rc, fc, android.content.Context.RECEIVER_EXPORTED) else registerReceiver(rc, fc)
            // CI: adb shell am broadcast -a io.github.soiwibu.mayhat.PEQ_PROBE  (measures the whole-phone PEQ, files/peqprobe.json)
            val pr = object : android.content.BroadcastReceiver() {
                override fun onReceive(c: android.content.Context, i: android.content.Intent) { PeqProbe.start(c) }
            }
            val pf = android.content.IntentFilter("io.github.soiwibu.mayhat.PEQ_PROBE")
            if (android.os.Build.VERSION.SDK_INT >= 33) registerReceiver(pr, pf, android.content.Context.RECEIVER_EXPORTED) else registerReceiver(pr, pf)
        }
    }

    // Android asks for memory back: if the screen part sits unused in the background, let it go now instead of later.
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND) WebHost.releaseSoon(0)
        // the phone is short of memory while music plays: the page lets go of every song it keeps except the one playing
        // (so Android does not kill the page and stop the music). At most once every 30 s.
        val low = level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW || level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL ||
            level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND
        val now = android.os.SystemClock.elapsedRealtime()
        if (low && Now.playing && now - memLowAt > 30_000) {
            memLowAt = now
            android.util.Log.i(WebHost.TAG, "memory low ($level): page frees kept songs")
            WebHost.web?.evaluateJavascript("window.__mhdMemLow&&window.__mhdMemLow()", null)
        }
    }
    private var memLowAt = 0L
}
