package io.github.soiwibu.mayhat

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/** One PEQ band, as the web app keeps it (type names as in the web app and the Equaliser app). */
data class PeqBand(val type: String, val f: Double, val g: Double, val q: Double, val off: Boolean = false)

/**
 * The PEQ for the whole phone. Android only lets an app shape the sound of other apps with its own "DynamicsProcessing"
 * effect, which is not a row of filters: it cuts the sound into FFT bins and gives every bin of a band one gain (a band
 * reaches from the end of the band before it up to its own cut-off). So the curve the user's profile makes (worked out
 * exactly as in the web app: RBJ cookbook, Equaliser's checks) is laid onto those bands: the bands are placed where the
 * curve changes, so that no bin is off by more than needed (the smallest possible worst error for that many bands).
 * Pure Kotlin (no Android parts), so the tests run it on a computer too.
 */
object PeqDesign {
    private val NO_GAIN = setOf("lowpass", "highpass", "bandpass", "notch")

    /** [b0, b1, b2, a1, a2] (divided by a0), the very numbers of the web app's bqCoef, or null where its bandCoef lets the sound pass */
    fun coef(b: PeqBand, fs: Double): DoubleArray? {
        val q0 = if (b.q.isNaN() || b.q == 0.0) 0.71 else b.q
        if (b.off || !(fs > 0) || !(b.f > 0) || b.f >= fs / 2 || !(q0 > 0)) return null
        val f = max(1.0, min(fs * 0.499, b.f))
        val q = max(0.1, q0)
        val w = 2 * PI * f / fs
        val c = cos(w)
        val al = sin(w) / (2 * q)
        val a = 10.0.pow((if (b.type in NO_GAIN) 0.0 else b.g) / 40)
        val sa = 2 * sqrt(a) * al
        val k = when (b.type) {
            "lowpass" -> doubleArrayOf((1 - c) / 2, 1 - c, (1 - c) / 2, 1 + al, -2 * c, 1 - al)
            "highpass" -> doubleArrayOf((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + al, -2 * c, 1 - al)
            "bandpass" -> doubleArrayOf(al, 0.0, -al, 1 + al, -2 * c, 1 - al)
            "notch" -> doubleArrayOf(1.0, -2 * c, 1.0, 1 + al, -2 * c, 1 - al)
            "lowshelf" -> doubleArrayOf(a * ((a + 1) - (a - 1) * c + sa), 2 * a * ((a - 1) - (a + 1) * c), a * ((a + 1) - (a - 1) * c - sa),
                (a + 1) + (a - 1) * c + sa, -2 * ((a - 1) + (a + 1) * c), (a + 1) + (a - 1) * c - sa)
            "highshelf" -> doubleArrayOf(a * ((a + 1) + (a - 1) * c + sa), -2 * a * ((a - 1) + (a + 1) * c), a * ((a + 1) + (a - 1) * c - sa),
                (a + 1) - (a - 1) * c + sa, 2 * ((a - 1) - (a + 1) * c), (a + 1) - (a - 1) * c - sa)
            else -> doubleArrayOf(1 + al * a, -2 * c, 1 - al * a, 1 + al / a, -2 * c, 1 - al / a) // Parametric (peaking)
        }
        val a0 = k[3]
        val r = doubleArrayOf(k[0] / a0, k[1] / a0, k[2] / a0, k[4] / a0, k[5] / a0)
        if (!r.all { it.isFinite() } || !(abs(r[4]) < 1) || !(abs(r[3]) < 1 + r[4])) return null
        return r
    }

    /** the bands' sum in dB at frequency f (preamp not included), as the web app's eqTotalAt */
    fun curveDb(bands: List<PeqBand>, f: Double, fs: Double): Double {
        var t = 0.0
        val w = 2 * PI * f / fs
        val cs = cos(w); val sn = sin(w); val c2 = cos(2 * w); val s2 = sin(2 * w)
        for (b in bands) {
            val k = coef(b, fs) ?: continue
            val nr = k[0] + k[1] * cs + k[2] * c2; val ni = k[1] * sn + k[2] * s2
            val dr = 1 + k[3] * cs + k[4] * c2; val di = k[3] * sn + k[4] * s2
            t += 10 * log10(max(1e-12, (nr * nr + ni * ni) / max(1e-24, dr * dr + di * di)))
        }
        return t
    }

    /** FFT size the effect will use for a frame of frameMs at fs (Android: frameMs * fs / 1000, rounded up to a power of 2) */
    fun fftSize(fs: Double, frameMs: Float): Int {
        val want = (frameMs * fs / 1000.0).toInt()
        var n = 8
        while (n < want) n *= 2
        return n
    }

    class Layout(val cutHz: FloatArray, val gainDb: FloatArray, val maxErrDb: Double)

    /**
     * Lays the curve onto [count] bands for an FFT of [n] points at [fs]. [minCutHz]: some phones refuse a cut-off under it
     * (the first band then covers everything below); [maxCutHz]: the highest cut-off the phone takes (bins above it get 0 dB).
     */
    fun layout(bands: List<PeqBand>, fs: Double, n: Int, count: Int, minCutHz: Double = 0.0, maxCutHz: Double = fs / 2): Layout {
        val half = n / 2
        val top = max(0, min(half, (maxCutHz * n / fs + 1e-9).toInt()))
        val t = DoubleArray(top + 1) { k -> curveDb(bands, k * fs / n, fs).coerceIn(-60.0, 40.0) }
        var firstEnd = 0
        while (firstEnd < top && firstEnd * fs / n < minCutHz - 1e-6) firstEnd++
        val cnt = max(1, min(count, top + 1 - firstEnd))

        fun run(e: Double, out: MutableList<IntArray>?): Int {
            var segs = 0
            var s = 0
            var lo = t[0]; var hi = t[0]
            for (k in 1..firstEnd) { lo = min(lo, t[k]); hi = max(hi, t[k]) }
            var k = firstEnd + 1
            while (k <= top) {
                val nlo = min(lo, t[k]); val nhi = max(hi, t[k])
                if ((nhi - nlo) / 2 > e) { out?.add(intArrayOf(s, k - 1)); segs++; s = k; lo = t[k]; hi = t[k] }
                else { lo = nlo; hi = nhi }
                k++
            }
            out?.add(intArrayOf(s, top)); segs++
            return segs
        }
        var lo = 0.0; var hi = 100.0
        repeat(50) { val m = (lo + hi) / 2; if (run(m, null) <= cnt) hi = m else lo = m }
        val segs = ArrayList<IntArray>(); run(hi, segs)
        // exactly [cnt] bands: split the widest pieces (both halves keep the gain the piece needs)
        while (segs.size < cnt) {
            var wi = -1; var ww = 1
            for (i in segs.indices) { val w = segs[i][1] - segs[i][0] + 1; if (w > ww && !(i == 0 && segs[i][1] <= firstEnd)) { ww = w; wi = i } }
            if (wi < 0) break
            val sg = segs[wi]
            var mid = (sg[0] + sg[1]) / 2
            if (wi == 0) mid = max(mid, firstEnd)
            if (mid >= sg[1]) break
            segs[wi] = intArrayOf(sg[0], mid); segs.add(wi + 1, intArrayOf(mid + 1, sg[1]))
        }
        val cut = FloatArray(segs.size); val gain = FloatArray(segs.size)
        var worst = 0.0
        for (i in segs.indices) {
            val (a, b) = segs[i]
            var l = t[a]; var h = t[a]
            for (k in a..b) { l = min(l, t[k]); h = max(h, t[k]) }
            cut[i] = (b * fs / n).toFloat()
            gain[i] = ((l + h) / 2).toFloat()
            worst = max(worst, (h - l) / 2)
        }
        return Layout(cut, gain, worst)
    }
}
