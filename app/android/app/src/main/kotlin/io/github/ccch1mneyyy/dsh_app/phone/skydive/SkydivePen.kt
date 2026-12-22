package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.graphics.Path
import android.graphics.PathMeasure
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.PI

/**
 * How a hand goes along a line: it gathers speed, slows into bends (the two-thirds power law) and
 * eases off at the end, pressing a little harder where it is slow.
 */
internal object PenPace {
    /** When the pen passes each of the evenly spaced points, from zero to one. */
    fun times(speed: FloatArray): FloatArray {
        val out = FloatArray(speed.size)
        for (i in 1 until speed.size) out[i] = out[i - 1] + 2f / (speed[i - 1] + speed[i])
        val total = out.last()
        for (i in out.indices) out[i] /= total
        return out
    }

    /** Speed at each point, one being a straight run, given how far the line turns there per [step]. */
    fun speeds(x: FloatArray, y: FloatArray, step: Float, dp: Float): FloatArray {
        val n = x.size
        val turn = FloatArray(n)
        for (i in 1 until n - 1) {
            var a = atan2(y[i + 1] - y[i], x[i + 1] - x[i]) - atan2(y[i] - y[i - 1], x[i] - x[i - 1])
            if (a > PI) a -= (2 * PI).toFloat()
            if (a < -PI) a += (2 * PI).toFloat()
            turn[i] = abs(a)
        }
        return FloatArray(n) { i ->
            var bend = 0f
            for (j in max(0, i - REACH)..min(n - 1, i + REACH)) bend += turn[j]
            val curve = bend / ((2 * REACH + 1) * step) * 48f * dp
            val ends = min(i, n - 1 - i) / (n * 0.2f)
            (1f + curve).pow(-0.45f) * (0.3f + 0.7f * sin(min(1f, ends) * PI.toFloat() / 2f))
        }
    }

    fun duration(length: Float, dp: Float): Long = (220f + 0.55f * length / dp).coerceIn(260f, 640f).toLong()

    private const val REACH = 3
}

/** One movement of the pen, as a filled shape whose width breathes with the speed of the hand. */
internal class PenStroke(path: Path, width: Float, dp: Float, taperIn: Boolean = true, taperOut: Boolean = true) {
    val length: Float
    val ms: Long
    private val x: FloatArray
    private val y: FloatArray
    private val nx: FloatArray
    private val ny: FloatArray
    private val half: FloatArray
    private val time: FloatArray
    private val step: Float
    private val measure = PathMeasure(path, false)

    init {
        length = measure.length
        ms = PenPace.duration(length, dp)
        val n = (length / (2.4f * dp)).toInt().coerceIn(3, 24_000) + 1
        step = length / (n - 1)
        val pos = FloatArray(2)
        val tan = FloatArray(2)
        x = FloatArray(n)
        y = FloatArray(n)
        nx = FloatArray(n)
        ny = FloatArray(n)
        for (i in 0 until n) {
            measure.getPosTan(i * step, pos, tan)
            x[i] = pos[0]
            y[i] = pos[1]
            nx[i] = -tan[1]
            ny[i] = tan[0]
        }
        val speed = PenPace.speeds(x, y, step, dp)
        time = PenPace.times(speed)
        val inLength = min(9f * dp, length * 0.3f)
        val outLength = min(20f * dp, length * 0.4f)
        half = FloatArray(n) { i ->
            val press = 1.14f - 0.26f * speed[i]
            val start = if (taperIn) 0.5f + 0.5f * SkydiveLook.out(i * step / inLength) else 1f
            val end = if (taperOut) 0.28f + 0.72f * SkydiveLook.out((length - i * step) / outLength) else 1f
            width / 2f * press * start * end
        }
    }

    /** How far along the pen is when [t] of its time has gone. */
    fun reach(t: Float): Float {
        if (t >= 1f) return length
        var i = time.binarySearch(t)
        if (i >= 0) return i * step
        i = -i - 1
        if (i == 0) return 0f
        return (i - 1 + (t - time[i - 1]) / (time[i] - time[i - 1])) * step
    }

    /** Adds the bare line up to [to], for brushes that keep one width. */
    fun segment(out: Path, to: Float) {
        measure.getSegment(0f, to, out, true)
    }

    /** The point [dist] along it and the way it is heading there. */
    fun point(dist: Float, out: FloatArray) {
        val (i, f) = place(dist)
        out[0] = x[i] + (x[i + 1] - x[i]) * f
        out[1] = y[i] + (y[i + 1] - y[i]) * f
        out[2] = ny[i]
        out[3] = -nx[i]
    }

    /** Adds to [out] what is drawn between [from] and [to], [weight] times as wide as it will settle. */
    fun trace(out: Path, from: Float, to: Float, weight: Float = 1f) {
        if (to - from < 0.5f) return
        val (a, fa) = place(from)
        val (b, fb) = place(to)
        fun lx(i: Int, f: Float, side: Float) = mix(x, i, f) + mix(nx, i, f) * mix(half, i, f) * weight * side
        fun ly(i: Int, f: Float, side: Float) = mix(y, i, f) + mix(ny, i, f) * mix(half, i, f) * weight * side
        out.moveTo(lx(a, fa, 1f), ly(a, fa, 1f))
        for (i in a + 1..b) out.lineTo(lx(i, 0f, 1f), ly(i, 0f, 1f))
        out.lineTo(lx(b, fb, 1f), ly(b, fb, 1f))
        out.lineTo(lx(b, fb, -1f), ly(b, fb, -1f))
        for (i in b downTo a + 1) out.lineTo(lx(i, 0f, -1f), ly(i, 0f, -1f))
        out.lineTo(lx(a, fa, -1f), ly(a, fa, -1f))
        out.close()
        out.addCircle(mix(x, a, fa), mix(y, a, fa), mix(half, a, fa) * weight, Path.Direction.CCW)
        out.addCircle(mix(x, b, fb), mix(y, b, fb), mix(half, b, fb) * weight, Path.Direction.CCW)
        // The outside of a sharp corner is open between two square ends; a dot of ink rounds it off.
        for (i in a + 1..b) {
            if (nx[i] * nx[i - 1] + ny[i] * ny[i - 1] < 0.8f) out.addCircle(x[i], y[i], half[i] * weight, Path.Direction.CCW)
        }
    }

    private fun place(dist: Float): Pair<Int, Float> {
        val at = (dist / step).coerceIn(0f, x.size - 1.001f)
        return at.toInt() to at - at.toInt()
    }

    private fun mix(v: FloatArray, i: Int, f: Float) = v[i] + (v[i + 1] - v[i]) * f

    companion object {
        /** A line through [xs], [ys] that rounds its way past each point instead of cornering at it. */
        fun through(xs: FloatArray, ys: FloatArray, path: Path = Path()): Path {
            path.moveTo(xs[0], ys[0])
            for (i in 1 until xs.size - 1) path.quadTo(xs[i], ys[i], (xs[i] + xs[i + 1]) / 2f, (ys[i] + ys[i + 1]) / 2f)
            path.lineTo(xs.last(), ys.last())
            return path
        }

        /** Once round a circle, closing just past and just outside where it began, as a hand does. */
        fun loop(cx: Float, cy: Float, r: Float, dp: Float): Path {
            val n = 96
            val sweep = 2.0 * PI + 0.24
            val from = -0.72 * PI
            return Path().apply {
                for (i in 0..n) {
                    val t = i / n.toFloat()
                    val a = from + sweep * t
                    val radius = r + (t - 0.5f) * 2.2f * dp
                    val px = cx + radius * kotlin.math.cos(a).toFloat()
                    val py = cy + radius * sin(a).toFloat()
                    if (i == 0) moveTo(px, py) else lineTo(px, py)
                }
            }
        }

        /** Once round a box from its top left, running a little way over its own beginning. */
        fun box(l: Float, t: Float, r: Float, b: Float, dp: Float): Path {
            val round = min(min(r - l, b - t) * 0.26f, 18f * dp)
            val start = l + round + min(6f * dp, (r - l - 2f * round) * 0.3f)
            val over = min(16f * dp, r - round - start)
            return Path().apply {
                moveTo(start, t)
                lineTo(r - round, t)
                arcTo(r - 2f * round, t, r, t + 2f * round, -90f, 90f, false)
                lineTo(r, b - round)
                arcTo(r - 2f * round, b - 2f * round, r, b, 0f, 90f, false)
                lineTo(l + round, b)
                arcTo(l, b - 2f * round, l + 2f * round, b, 90f, 90f, false)
                lineTo(l, t + round)
                arcTo(l, t, l + 2f * round, t + 2f * round, 180f, 90f, false)
                lineTo(start + over, t)
            }
        }
    }
}
