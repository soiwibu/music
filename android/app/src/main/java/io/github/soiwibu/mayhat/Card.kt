package io.github.soiwibu.mayhat

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.os.Build
import android.util.Log

/**
 * The picture for Android's player card (quick settings and lock screen, Android 13+).
 * Android always uses the song picture as the whole card's background and lays out the card itself (we can't move the
 * title or the buttons). So instead of the bare cover it gets a wide picture: a gradient in the cover's own colours, with
 * the cover drawn small at the top left, next to the app icon. Older Android shows the picture as a small square: there it
 * stays the plain cover.
 */
object Card {
    private const val W = 1024
    private const val H = 320
    private var from: Bitmap? = null
    private var made: Bitmap? = null

    /** test builds only: "white" / "black" give a plain picture, to measure how much Android tints the card */
    var test = ""
        set(v) { field = v; version++ }
    var version = 0
        private set

    fun of(art: Bitmap?): Bitmap? {
        if (BuildConfig.DEBUG && test.isNotEmpty()) return Bitmap.createBitmap(W, H, Bitmap.Config.ARGB_8888).apply { eraseColor(if (test == "white") Color.WHITE else Color.BLACK) }
        if (art == null || Build.VERSION.SDK_INT < 33) return art
        if (art === from) made?.let { return it }
        val b = try { make(art) } catch (e: Throwable) { Log.w(WebHost.TAG, "card", e); art }
        from = art; made = b
        return b
    }

    private fun make(art: Bitmap): Bitmap {
        val (c1, c2) = colours(art)
        val out = Bitmap.createBitmap(W, H, Bitmap.Config.ARGB_8888)
        val cv = Canvas(out)
        val p = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        // the gradient: lighter cover colour at the top left, the deeper one at the bottom right
        p.shader = LinearGradient(0f, 0f, W.toFloat(), H.toFloat(), c1, c2, Shader.TileMode.CLAMP)
        cv.drawRect(0f, 0f, W.toFloat(), H.toFloat(), p)
        // Android cuts the card's shape from the middle of the picture. Cards are about 2.1 (phone) to 3.2 (wide tablet
        // panel) times as wide as tall: the picture is 3.2 wide, so narrower cards lose up to a sixth at each side and
        // nothing at the top. The cover sits right of the app icon and above the title on all of them.
        val s = H * 0.32f
        val x = W * 0.256f
        val y = H * 0.09f
        // a soft glow of the cover's colour behind it
        p.shader = RadialGradient(x + s / 2, y + s / 2, H * 0.9f, intArrayOf(withAlpha(lighter(c1), 110), withAlpha(c1, 0)), null, Shader.TileMode.CLAMP)
        cv.drawRect(0f, 0f, W.toFloat(), H.toFloat(), p)
        p.shader = null
        val r = s * 0.12f
        val box = RectF(x, y, x + s, y + s)
        // shadow under the cover
        val sh = Paint(Paint.ANTI_ALIAS_FLAG)
        sh.color = Color.BLACK
        sh.setShadowLayer(s * 0.10f, 0f, s * 0.04f, Color.argb(120, 0, 0, 0))
        cv.drawRoundRect(box, r, r, sh)
        // the cover itself, cut to a square from its middle, with rounded corners
        val side = minOf(art.width, art.height)
        val srcR = Rect((art.width - side) / 2, (art.height - side) / 2, (art.width - side) / 2 + side, (art.height - side) / 2 + side)
        cv.save()
        val path = Path().apply { addRoundRect(box, r, r, Path.Direction.CW) }
        cv.clipPath(path)
        // Android lays a dark tint over the whole card: the cover goes in a little brighter so it still looks like itself
        val cp = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        cp.colorFilter = ColorMatrixColorFilter(ColorMatrix().apply {
            setSaturation(1.08f)
            postConcat(ColorMatrix().apply { setScale(1.14f, 1.14f, 1.14f, 1f) })
        })
        cv.drawBitmap(art, srcR, box, cp)
        cv.restore()
        return out
    }

    /** two colours from the cover: its top-left part and its bottom-right part, kept dark enough for white text */
    private fun colours(art: Bitmap): Pair<Int, Int> {
        val n = 12
        val small = Bitmap.createScaledBitmap(art, n, n, true)
        fun avg(x0: Int, y0: Int, x1: Int, y1: Int): Int {
            var r = 0L; var g = 0L; var b = 0L; var k = 0
            for (yy in y0 until y1) for (xx in x0 until x1) { val c = small.getPixel(xx, yy); r += Color.red(c); g += Color.green(c); b += Color.blue(c); k++ }
            return Color.rgb((r / k).toInt(), (g / k).toInt(), (b / k).toInt())
        }
        // the most colourful corner region leads; the opposite corner gives the second colour
        val parts = listOf(avg(0, 0, n / 2, n / 2), avg(n / 2, 0, n, n / 2), avg(0, n / 2, n / 2, n), avg(n / 2, n / 2, n, n))
        if (small !== art) small.recycle()
        val lead = parts.indices.maxByOrNull { sat(parts[it]) } ?: 0
        var a = parts[lead]
        var b = parts[3 - lead]
        if (dist(a, b) < 40) b = shiftHue(a, 28f) // one-colour covers: a near neighbour so it is still a gradient
        a = tone(a, 0.58f)
        b = tone(b, 0.30f)
        return a to b
    }

    private fun hsv(c: Int) = FloatArray(3).also { Color.colorToHSV(c, it) }
    private fun sat(c: Int) = hsv(c).let { it[1] * it[2] }
    private fun dist(a: Int, b: Int) = Math.abs(Color.red(a) - Color.red(b)) + Math.abs(Color.green(a) - Color.green(b)) + Math.abs(Color.blue(a) - Color.blue(b))
    private fun shiftHue(c: Int, d: Float) = hsv(c).let { it[0] = (it[0] + d) % 360f; Color.HSVToColor(it) }
    /** at most this bright, a little more colourful (grey covers stay grey) */
    private fun tone(c: Int, maxV: Float) = hsv(c).let { it[2] = minOf(it[2], maxV); if (it[1] > 0.12f) it[1] = minOf(1f, it[1] * 1.15f); Color.HSVToColor(it) }
    private fun lighter(c: Int) = hsv(c).let { it[2] = minOf(1f, it[2] * 1.5f + 0.08f); Color.HSVToColor(it) }
    private fun withAlpha(c: Int, a: Int) = Color.argb(a, Color.red(c), Color.green(c), Color.blue(c))
}
