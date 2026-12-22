package io.github.soiwibu.mayhat

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.audiofx.AudioEffect
import android.media.audiofx.DynamicsProcessing
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs

/**
 * PEQ for the whole phone ("Áp dụng cho cả máy" in the PEQ tab). The page sends the PEQ's state (on/off, the current
 * profile's preamp and bands) every time it changes; this keeps it (so it also works while the page is gone, and after
 * the app restarts) and puts it on Android's DynamicsProcessing effect:
 *  - "global": on the phone's output mix (session 0): everything that plays goes through it, MyFLAC too. Android calls
 *    this old, and some phones (their own audio paths) skip it.
 *  - "apps": on each player that tells Android it plays (Spotify, YouTube Music, most music players do), one effect each.
 * All the effect work runs on one background thread; a change waiting there is replaced by a newer one (dragging a slider).
 */
@SuppressLint("NewApi") // DynamicsProcessing is Android 9+: init() does nothing on older phones
object SysPeq {
    private const val TAG = "MayHat"
    /** frame length asked of the effect: an FFT of 4096 points at 44.1/48 kHz (11.7 Hz per bin, so the bass is shaped finely) */
    const val FRAME_MS = 85f
    private val TRY_BANDS = intArrayOf(128, 64, 32, 16)
    private const val PRIORITY = 1000

    private lateinit var app: Context
    private val th = HandlerThread("syspeq").apply { start() }
    private val h = Handler(th.looper)
    private val main = Handler(Looper.getMainLooper())
    private var started = false

    // what the page asked for (kept in the app's settings)
    @Volatile private var on = false
    @Volatile private var mode = "global"
    @Volatile private var preamp = 0.0
    @Volatile private var bands: List<PeqBand> = emptyList()

    private class Fx(val dp: DynamicsProcessing, val count: Int, val session: Int, val pkg: String) {
        var cut = FloatArray(count) { -1f }
        var gain = FloatArray(count) { Float.NaN }
        var pre = Float.NaN
    }
    private var global: Fx? = null
    private val apps = HashMap<Int, Fx>()
    /** players that said they play (session -> package), kept also while "global" is used, for a switch to "apps" */
    private val open = LinkedHashMap<Int, String>()
    // what this phone's effect takes (found out once)
    private var bandsGot = 0
    private var minCut = -1.0
    private var maxCut = -1.0
    private var fs = 48000.0
    private var err = ""
    private var globalFailAt = 0L
    private var worst = 0.0
    @Volatile var status = "{\"mode\":\"off\"}"
        private set

    fun init(ctx: Context) {
        if (started) return
        started = true
        app = ctx.applicationContext
        if (Build.VERSION.SDK_INT < 28) { status = "{\"mode\":\"off\",\"unsupported\":true}"; return }
        val p = app.getSharedPreferences("syspeq", Context.MODE_PRIVATE)
        try { parse(JSONObject(p.getString("cfg", "{}") ?: "{}")) } catch (_: Throwable) {}
        val f = IntentFilter().apply {
            addAction(AudioEffect.ACTION_OPEN_AUDIO_EFFECT_CONTROL_SESSION)
            addAction(AudioEffect.ACTION_CLOSE_AUDIO_EFFECT_CONTROL_SESSION)
        }
        // other apps send these (that is the point), so the receiver must be open to them; it only reads two numbers/names
        try {
            if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(sessions, f, Context.RECEIVER_EXPORTED) else app.registerReceiver(sessions, f)
        } catch (e: Throwable) { Log.w(TAG, "peq sessions", e) }
        try { app.getSystemService(AudioManager::class.java).registerAudioDeviceCallback(devices, h) } catch (e: Throwable) { Log.w(TAG, "peq devices", e) }
        h.post { apply() }
    }

    /** from the page: {on, mode, preamp, bands:[{type,f,g,q,off}]}; answers with the current status */
    fun set(json: String?): String {
        if (!started || Build.VERSION.SDK_INT < 28) return status
        try {
            val o = JSONObject(json ?: "{}")
            parse(o)
            app.getSharedPreferences("syspeq", Context.MODE_PRIVATE).edit().putString("cfg", o.toString()).apply()
        } catch (e: Throwable) { Log.w(TAG, "peq set", e) }
        h.removeCallbacks(applyRun)
        h.post(applyRun)
        return status
    }

    private fun parse(o: JSONObject) {
        val list = ArrayList<PeqBand>()
        val a = o.optJSONArray("bands") ?: JSONArray()
        for (i in 0 until minOf(a.length(), 64)) {
            val b = a.optJSONObject(i) ?: continue
            list.add(PeqBand(b.optString("type", "peaking"), b.optDouble("f", 1000.0), b.optDouble("g", 0.0), b.optDouble("q", 0.71), b.optBoolean("off", false)))
        }
        bands = list
        preamp = o.optDouble("preamp", 0.0).let { if (it.isFinite()) it.coerceIn(-30.0, 12.0) else 0.0 }
        val m = if (o.optString("mode") == "apps") "apps" else "global"
        val o2 = o.optBoolean("on", false)
        if (m != mode || o2 != on) globalFailAt = 0L // (asked again: try again at once)
        mode = m; on = o2
    }

    private val applyRun = Runnable { apply() }

    private val sessions = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            val s = i.getIntExtra(AudioEffect.EXTRA_AUDIO_SESSION, AudioManager.ERROR)
            if (s <= 0) return
            val pkg = (i.getStringExtra(AudioEffect.EXTRA_PACKAGE_NAME) ?: "").take(120)
            val opening = i.action == AudioEffect.ACTION_OPEN_AUDIO_EFFECT_CONTROL_SESSION
            h.post {
                if (opening) { open.remove(s); open[s] = pkg; while (open.size > 32) open.remove(open.keys.first()) }
                else { open.remove(s); apps.remove(s)?.let { release(it) } }
                apply()
            }
        }
    }

    // a new output (headphones, Bluetooth, USB): some phones drop an effect on the output mix then, so it is made again
    private val devices = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) = again()
        override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) = again()
        private fun again() { h.removeCallbacks(remake); h.postDelayed(remake, 600) }
    }
    private val remake = Runnable { global?.let { release(it); global = null }; apply() }

    private fun release(fx: Fx) { try { fx.dp.setEnabled(false) } catch (_: Throwable) {}; try { fx.dp.release() } catch (_: Throwable) {} }

    private fun outRate(): Double = try {
        app.getSystemService(AudioManager::class.java).getProperty(AudioManager.PROPERTY_OUTPUT_SAMPLE_RATE)?.toDouble()?.takeIf { it >= 8000 } ?: 48000.0
    } catch (_: Throwable) { 48000.0 }

    private fun make(session: Int, pkg: String): Fx? {
        for (n in TRY_BANDS) {
            if (bandsGot in 1 until n) continue
            var dp: DynamicsProcessing? = null
            try {
                val cfg = DynamicsProcessing.Config.Builder(DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION, 2,
                    true, n, false, 0, false, 0, false).setPreferredFrameDuration(FRAME_MS).build()
                dp = DynamicsProcessing(PRIORITY, session, cfg)
                val got = try { dp.getPreEqByChannelIndex(0).bandCount } catch (_: Throwable) { n }
                val use = if (got in 1..n) got else n
                bandsGot = use
                dp.setEnabled(true)
                val fx = Fx(dp, use, session, pkg)
                if (minCut < 0) probe(fx)
                return fx
            } catch (e: Throwable) {
                Log.w(TAG, "peq effect ($n bands, session $session)", e)
                err = (e.javaClass.simpleName + ": " + (e.message ?: "")).take(160)
                try { dp?.release() } catch (_: Throwable) {}
            }
        }
        return null
    }

    /** some phones refuse cut-offs under 220 Hz or over 20 kHz: try once, so the layout uses what this phone takes */
    private fun probe(fx: Fx) {
        fun takes(hz: Float): Boolean = try {
            fx.dp.setPreEqBandAllChannelsTo(0, DynamicsProcessing.EqBand(true, hz, 0f))
            abs(fx.dp.getPreEqBandByChannelIndex(0, 0).cutoffFrequency - hz) < 0.5f
        } catch (_: Throwable) { false }
        fs = outRate()
        minCut = if (takes(5.859375f)) 0.0 else 220.0
        maxCut = if (takes((fs / 2).toFloat())) fs / 2 else 20000.0
        Log.i(TAG, "peq effect: ${fx.count} bands, cut-offs $minCut..$maxCut Hz, output $fs Hz")
    }

    private fun push(fx: Fx) {
        val n = PeqDesign.fftSize(fs, FRAME_MS)
        val l = PeqDesign.layout(bands, fs, n, fx.count, maxOf(0.0, minCut), if (maxCut > 0) maxCut else fs / 2)
        worst = l.maxErrDb
        val cnt = minOf(fx.count, l.cutHz.size)
        // the bands left over (only when the curve needs fewer) sit at the very top, flat
        for (i in 0 until fx.count) {
            val c = if (i < cnt) l.cutHz[i] else l.cutHz[cnt - 1]
            val g = if (i < cnt) l.gainDb[i] else 0f
            if (fx.cut[i] == c && abs(fx.gain[i] - g) < 0.005f) continue
            fx.dp.setPreEqBandAllChannelsTo(i, DynamicsProcessing.EqBand(true, c, g))
            fx.cut[i] = c; fx.gain[i] = g
        }
        val p = preamp.toFloat()
        if (fx.pre != p) { fx.dp.setInputGainAllChannelsTo(p); fx.pre = p }
        if (!fx.dp.getEnabled()) fx.dp.setEnabled(true)
    }

    private fun apply() {
        err = if (on) err else ""
        if (!on) {
            global?.let { release(it) }; global = null
            for (fx in apps.values) release(fx); apps.clear()
        } else if (mode == "global") {
            for (fx in apps.values) release(fx); apps.clear()
            if (global == null && System.currentTimeMillis() - globalFailAt > 5000) {
                global = make(0, "")
                if (global == null) globalFailAt = System.currentTimeMillis()
            }
            global?.let { fx -> try { push(fx); err = "" } catch (e: Throwable) { fail(fx, e); global = null } }
        } else {
            global?.let { release(it) }; global = null
            for ((s, pkg) in open) if (!apps.containsKey(s)) make(s, pkg)?.let { apps[s] = it }
            for (s in apps.keys.toList()) {
                val fx = apps[s] ?: continue
                try { push(fx) } catch (e: Throwable) { fail(fx, e); apps.remove(s) }
            }
        }
        report()
    }

    private fun fail(fx: Fx, e: Throwable) {
        Log.w(TAG, "peq push", e)
        err = (e.javaClass.simpleName + ": " + (e.message ?: "")).take(160)
        release(fx)
    }

    private fun report() {
        val active = if (!on) false else if (mode == "global") global != null else apps.isNotEmpty()
        val o = JSONObject()
            .put("mode", if (on) mode else "off")
            .put("active", active)
            .put("control", try { if (mode == "global") global?.dp?.hasControl() ?: false else apps.values.all { it.dp.hasControl() } } catch (_: Throwable) { false })
            .put("bands", bandsGot)
            .put("minCut", minCut).put("maxCut", maxCut).put("rate", fs)
            .put("fft", PeqDesign.fftSize(fs, FRAME_MS))
            .put("err", err)
            .put("worst", Math.round(worst * 100) / 100.0)
            .put("apps", JSONArray(apps.values.map { it.pkg.ifEmpty { "?" } }))
            .put("players", open.size)
        // (sent after every change, even when the same: the page's answer from set() was the status before this change)
        val s = o.toString()
        status = s
        main.post { WebHost.web?.evaluateJavascript("window.__mhdSysPeq&&window.__mhdSysPeq($s)", null) }
    }

    /** for the CI check (debug build only): settings straight from a test */
    fun testSet(json: String) { set(json) }
    fun testWait() { val l = java.util.concurrent.CountDownLatch(1); h.post { l.countDown() }; l.await(10, java.util.concurrent.TimeUnit.SECONDS) }
}
