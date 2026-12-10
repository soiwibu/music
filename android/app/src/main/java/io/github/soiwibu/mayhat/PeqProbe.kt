package io.github.soiwibu.mayhat

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.audiofx.AudioEffect
import android.media.audiofx.Visualizer
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import kotlin.math.PI
import kotlin.math.sin

/**
 * CI only (debug build, started by a test broadcast): measures the whole-phone PEQ for real. Pure tones play through
 * Android's mixer; Android's own level meter (Visualizer, on the output mix) reads their level with the PEQ off and on.
 * The difference at each tone must be what the web app's PEQ gives there (preamp + curve). Written to files/peqprobe.json.
 */
private class Tone { @Volatile var freq = 1000.0; @Volatile var go = true }

@SuppressLint("NewApi", "MissingPermission")
object PeqProbe {
    private const val TAG = "MayHat"
    private val FREQS = doubleArrayOf(30.0, 60.0, 100.0, 160.0, 250.0, 1000.0, 3000.0, 3880.0, 4310.0, 6000.0, 8960.0, 10570.0, 15000.0)
    // "HD560S → HD600 (Vocal Plus)", one of the user's built-in profiles
    private val PRE = -11.0
    private val BANDS = listOf(
        doubleArrayOf(21.0, -4.8, 0.47), doubleArrayOf(160.0, 1.3, 0.62), doubleArrayOf(1010.0, -0.8, 2.93), doubleArrayOf(1800.0, 1.2, 0.9),
        doubleArrayOf(2360.0, -1.1, 5.0), doubleArrayOf(3880.0, 2.7, 2.61), doubleArrayOf(4310.0, -6.0, 5.0), doubleArrayOf(8960.0, -2.8, 5.0),
        doubleArrayOf(10570.0, 4.8, 4.42))

    private fun cfg(on: Boolean, mode: String): String {
        val a = JSONArray()
        for (b in BANDS) a.put(JSONObject().put("type", "peaking").put("f", b[0]).put("g", b[1]).put("q", b[2]))
        return JSONObject().put("on", on).put("mode", mode).put("preamp", PRE).put("bands", a).toString()
    }

    private fun meter(): Visualizer = Visualizer(0).apply { setMeasurementMode(Visualizer.MEASUREMENT_MODE_PEAK_RMS); setEnabled(true) }

    fun start(ctx: Context) {
        Thread {
            val out = JSONObject()
            try { run(ctx.applicationContext, out) } catch (e: Throwable) { Log.w(TAG, "peq probe", e); out.put("error", e.toString()) }
            out.put("status", JSONObject(SysPeq.status))
            File(ctx.filesDir, "peqprobe.json").writeText(out.toString())
            Log.i(TAG, "PEQPROBE " + out.toString())
        }.start()
    }

    private fun run(ctx: Context, out: JSONObject) {
        val am = ctx.getSystemService(AudioManager::class.java)
        am.setStreamVolume(AudioManager.STREAM_MUSIC, am.getStreamMaxVolume(AudioManager.STREAM_MUSIC), 0)
        val fs = 48000
        val session = am.generateAudioSessionId()
        val track = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            .setAudioFormat(AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_FLOAT).setSampleRate(fs).setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build())
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setSessionId(session)
            .setBufferSizeInBytes(fs / 5 * 8)
            .build()
        val tone = Tone()
        val writer = Thread {
            val buf = FloatArray(960 * 2); var ph = 0.0
            while (tone.go) {
                val step = 2 * PI * tone.freq / fs
                for (i in 0 until 960) { val v = (0.1 * sin(ph)).toFloat(); buf[2 * i] = v; buf[2 * i + 1] = v; ph += step; if (ph > 2 * PI) ph -= 2 * PI }
                track.write(buf, 0, buf.size, AudioTrack.WRITE_BLOCKING)
            }
        }
        track.play(); writer.start()
        // a meter made after the PEQ effect, so that on the output mix it sits after it (Android keeps them in the order made)
        var vis = meter()
        val m = Visualizer.MeasurementPeakRms()
        fun level(f: Double): Double {
            tone.freq = f
            Thread.sleep(700)
            var sum = 0.0; var n = 0
            repeat(12) { if (vis.getMeasurementPeakRms(m) == Visualizer.SUCCESS) { sum += m.mRms / 100.0; n++ }; Thread.sleep(50) }
            return if (n > 0) sum / n else Double.NaN
        }
        fun pass(mode: String): JSONObject {
            val r = JSONObject()
            SysPeq.testSet(cfg(false, mode)); SysPeq.testWait()
            Thread.sleep(300)
            val off = FREQS.map { level(it) }
            SysPeq.testSet(cfg(true, mode)); SysPeq.testWait()
            try { vis.setEnabled(false); vis.release() } catch (_: Throwable) {}
            vis = meter()
            Thread.sleep(500)
            r.put("statusOn", JSONObject(SysPeq.status))
            val onL = FREQS.map { level(it) }
            val bands = BANDS.map { PeqBand("peaking", it[0], it[1], it[2]) }
            val rows = JSONArray()
            for (i in FREQS.indices) {
                val want = PRE + PeqDesign.curveDb(bands, FREQS[i], fs.toDouble())
                rows.put(JSONObject().put("f", FREQS[i]).put("off", off[i]).put("on", onL[i]).put("got", onL[i] - off[i]).put("want", want))
            }
            r.put("rows", rows)
            SysPeq.testSet(cfg(false, mode)); SysPeq.testWait()
            return r
        }
        // "apps": our tone player says it plays, like Spotify does; the PEQ then sits on its own sound only
        ctx.sendBroadcast(Intent(AudioEffect.ACTION_OPEN_AUDIO_EFFECT_CONTROL_SESSION)
            .putExtra(AudioEffect.EXTRA_AUDIO_SESSION, session).putExtra(AudioEffect.EXTRA_PACKAGE_NAME, ctx.packageName)
            .putExtra(AudioEffect.EXTRA_CONTENT_TYPE, AudioEffect.CONTENT_TYPE_MUSIC))
        Thread.sleep(800)
        out.put("apps", pass("apps"))
        out.put("global", pass("global"))
        ctx.sendBroadcast(Intent(AudioEffect.ACTION_CLOSE_AUDIO_EFFECT_CONTROL_SESSION)
            .putExtra(AudioEffect.EXTRA_AUDIO_SESSION, session).putExtra(AudioEffect.EXTRA_PACKAGE_NAME, ctx.packageName))
        tone.go = false; writer.join(2000)
        try { track.stop(); track.release() } catch (_: Throwable) {}
        try { vis.setEnabled(false); vis.release() } catch (_: Throwable) {}
    }
}
