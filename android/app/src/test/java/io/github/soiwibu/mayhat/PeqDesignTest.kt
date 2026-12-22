package io.github.soiwibu.mayhat

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The whole-phone PEQ's layout: the user's own profiles must land on the phone's bands with only a tiny error. */
class PeqDesignTest {
    private fun pk(vararg b: DoubleArray) = b.map { PeqBand("peaking", it[0], it[1], it[2]) }
    private val profiles = mapOf(
        "hd480" to pk(doubleArrayOf(24.0, 10.6, .55), doubleArrayOf(112.0, 1.5, 2.01), doubleArrayOf(210.0, -1.0, 1.29), doubleArrayOf(550.0, 1.1, 1.57), doubleArrayOf(1400.0, -1.0, 2.43), doubleArrayOf(4420.0, -4.0, 2.99), doubleArrayOf(5770.0, -1.7, 3.84)),
        "hd600" to pk(doubleArrayOf(21.0, -4.8, .47), doubleArrayOf(160.0, 1.3, .62), doubleArrayOf(1010.0, -.8, 2.93), doubleArrayOf(1800.0, 1.2, .9), doubleArrayOf(2360.0, -1.1, 5.0), doubleArrayOf(3880.0, 2.7, 2.61), doubleArrayOf(4310.0, -6.0, 5.0), doubleArrayOf(8960.0, -2.8, 5.0), doubleArrayOf(10570.0, 4.8, 4.42)),
        "hd660s2" to pk(doubleArrayOf(40.0, 1.0, .5), doubleArrayOf(240.0, 1.0, .79), doubleArrayOf(2440.0, -2.3, .74), doubleArrayOf(4520.0, -5.8, 5.0), doubleArrayOf(5420.0, 3.0, 4.85), doubleArrayOf(8360.0, -5.1, 2.05), doubleArrayOf(10360.0, 6.5, 3.54)),
        "hdb630" to pk(doubleArrayOf(26.0, 10.0, .5), doubleArrayOf(82.0, 2.0, 1.6), doubleArrayOf(410.0, .4, 2.0), doubleArrayOf(1500.0, 1.5, .8), doubleArrayOf(2730.0, -4.0, 2.5), doubleArrayOf(4000.0, 1.0, 1.5), doubleArrayOf(5600.0, -2.0, 3.0), doubleArrayOf(8230.0, -3.0, 3.0), doubleArrayOf(9500.0, 3.0, 1.07)),
        "ie600" to pk(doubleArrayOf(15.0, 4.8, .35), doubleArrayOf(120.0, .7, .5), doubleArrayOf(870.0, -.4, 1.3), doubleArrayOf(2220.0, .8, 2.1), doubleArrayOf(5700.0, 2.4, 2.6), doubleArrayOf(6020.0, -5.6, 5.0), doubleArrayOf(7980.0, -3.0, 5.0), doubleArrayOf(9110.0, 4.4, 2.0)),
        "shapes" to listOf(PeqBand("highpass", 30.0, 0.0, 0.71), PeqBand("lowshelf", 105.0, 6.0, 0.7), PeqBand("highshelf", 8000.0, 4.0, 0.7), PeqBand("notch", 3000.0, 0.0, 5.0), PeqBand("bandpass", 9000.0, 0.0, 0.3, off = true)))

    @Test fun fftIs4096At48k() {
        assertEquals(4096, PeqDesign.fftSize(48000.0, SysPeq.FRAME_MS))
        assertEquals(4096, PeqDesign.fftSize(44100.0, SysPeq.FRAME_MS))
        assertEquals(8192, PeqDesign.fftSize(96000.0, SysPeq.FRAME_MS))
    }

    @Test fun userProfilesLandClose() {
        for (fs in doubleArrayOf(44100.0, 48000.0, 96000.0)) for ((name, b) in profiles) {
            val n = PeqDesign.fftSize(fs, SysPeq.FRAME_MS)
            for ((count, limit) in listOf(128 to 0.15, 64 to 0.3, 32 to 1.0)) {
                val l = PeqDesign.layout(b, fs, n, count)
                assertEquals(count, l.cutHz.size)
                assertTrue("$name $fs $count: ${l.maxErrDb}", l.maxErrDb < limit)
                for (i in 1 until l.cutHz.size) assertTrue("$name order", l.cutHz[i] > l.cutHz[i - 1])
                assertEquals((fs / 2).toFloat(), l.cutHz.last(), 0.01f)
                // every cut-off lands exactly on a bin, the way Android rounds it
                for (c in l.cutHz) { val k = (0.5 + c * n / fs).toInt(); assertEquals(k * fs / n, c.toDouble(), 0.01) }
            }
        }
    }

    @Test fun limitsRespected() {
        val l = PeqDesign.layout(profiles.getValue("hd660s2"), 48000.0, 4096, 32, 220.0, 20000.0)
        assertTrue(l.cutHz.first() >= 220f)
        assertTrue(l.cutHz.last() <= 20000f)
        for (i in 1 until l.cutHz.size) assertTrue(l.cutHz[i] > l.cutHz[i - 1])
    }

    @Test fun flatIsFlat() {
        val l = PeqDesign.layout(emptyList(), 48000.0, 4096, 128)
        for (g in l.gainDb) assertEquals(0f, g, 1e-6f)
    }

    @Test fun validatorLikeTheWebApp() {
        assertNull(PeqDesign.coef(PeqBand("peaking", 30000.0, 3.0, 1.0), 48000.0)) // at or over half the rate
        assertNull(PeqDesign.coef(PeqBand("peaking", 1000.0, 3.0, -1.0), 48000.0)) // Q under 0
        assertNull(PeqDesign.coef(PeqBand("peaking", 1000.0, 3.0, 1.0, off = true), 48000.0))
        // a Parametric at its own frequency gives exactly its gain
        assertEquals(6.0, PeqDesign.curveDb(listOf(PeqBand("peaking", 1000.0, 6.0, 1.41)), 1000.0, 48000.0), 1e-9)
    }
}
