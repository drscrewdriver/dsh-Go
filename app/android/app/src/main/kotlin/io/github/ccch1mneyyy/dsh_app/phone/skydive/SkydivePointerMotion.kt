package io.github.ccch1mneyyy.dsh_app.phone.skydive

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * Takes the pointer from place to place the way a hand does: a minimum-jerk run that gathers speed
 * and gives it back, bent a little off the straight line, longer for further but never by much. A
 * new target met on the way is taken up from the speed it already has. All in pixels.
 */
internal class SkydivePointerMotion(private val dp: Float) {
    var x = 0f
        private set
    var y = 0f
        private set

    /** Pixels a millisecond. */
    var vx = 0f
        private set
    var vy = 0f
        private set
    var targetX = 0f
        private set
    var targetY = 0f
        private set
    var moving = false
        private set

    private var fromX = 0f
    private var fromY = 0f
    private var fromVx = 0f
    private var fromVy = 0f
    private var bowX = 0f
    private var bowY = 0f
    private var start = 0L
    private var span = 0f

    /** Along with a finger, at its pace: 1 for an even one, 3 for one that slows down to a stop. */
    private var pace = 0

    fun snap(toX: Float, toY: Float) {
        x = toX
        y = toY
        vx = 0f
        vy = 0f
        targetX = toX
        targetY = toY
        moving = false
    }

    /** Heads for ([toX], [toY]), taking [ms] or as long as the distance calls for. */
    fun glide(now: Long, toX: Float, toY: Float, ms: Long? = null, straight: Boolean = false) {
        if (moving) sample(now)
        val dx = toX - x
        val dy = toY - y
        val far = hypot(dx, dy)
        val rested = hypot(vx, vy) < 0.1f
        fromX = x
        fromY = y
        fromVx = vx
        fromVy = vy
        targetX = toX
        targetY = toY
        start = now
        span = (ms ?: duration(far)).toFloat()
        pace = 0
        // The wrist swings up and over; a hand already moving, or dragging something, does not.
        val bow = if (straight || !rested || far < 1f) 0f else min(far * 0.07f, 24f * dp)
        val up = if (dx >= 0f) 1f else -1f
        bowX = if (bow == 0f) 0f else dy / far * bow * up
        bowY = if (bow == 0f) 0f else -abs(dx) / far * bow
        moving = far > 0.5f || !rested
        if (!moving) snap(toX, toY)
    }

    /** Goes to ([toX], [toY]) under a finger that is on the glass for [ms], where the finger is. */
    fun carry(now: Long, toX: Float, toY: Float, ms: Long, slowing: Boolean) {
        glide(now, toX, toY, ms, straight = true)
        pace = if (slowing) 3 else 1
    }

    private fun headingFor(toX: Float, toY: Float): Boolean = moving && hypot(toX - targetX, toY - targetY) < 12f * dp

    fun remaining(): Float = hypot(targetX - x, targetY - y)

    /** Where it is at [now]. True while it is still on its way. */
    fun sample(now: Long): Boolean {
        if (!moving) return false
        val t = ((now - start) / span).coerceIn(0f, 1f)
        if (t >= 1f) {
            snap(targetX, targetY)
            return false
        }
        if (pace != 0) {
            val still = (1f - t).pow(pace - 1)
            val gone = 1f - (1f - t) * still
            x = fromX + (targetX - fromX) * gone
            y = fromY + (targetY - fromY) * gone
            vx = (targetX - fromX) * pace * still / span
            vy = (targetY - fromY) * pace * still / span
            return true
        }
        // The bend is a bump that starts and ends flat, so it never shows as a corner.
        val bump = 16f * t * t * (1f - t) * (1f - t)
        val lean = 32f * t * (1f - t) * (1f - 2f * t) / span
        x = place(fromX, targetX, fromVx, t) + bowX * bump
        y = place(fromY, targetY, fromVy, t) + bowY * bump
        vx = speed(fromX, targetX, fromVx, t) + bowX * lean
        vy = speed(fromY, targetY, fromVy, t) + bowY * lean
        return true
    }

    /** The least jerky way from [a], already moving at [v], to rest at [b]. */
    private fun place(a: Float, b: Float, v: Float, t: Float): Float {
        val d = b - a
        val s = v * span
        return a + t * (s + t * t * (10f * d - 6f * s + t * (8f * s - 15f * d + t * (6f * d - 3f * s))))
    }

    private fun speed(a: Float, b: Float, v: Float, t: Float): Float {
        val d = b - a
        val s = v * span
        return (s + t * t * (30f * d - 18f * s + t * (32f * s - 60f * d + t * (30f * d - 15f * s)))) / span
    }

    /** How long a touch is kept waiting for the pointer to come to ([toX], [toY]): not very. */
    fun reach(now: Long, toX: Float, toY: Float): Long {
        val quick = (90f + 6f * sqrt(hypot(toX - x, toY - y) / dp)).coerceAtMost(220f)
        // A small change of mind on the way does not make it any later.
        return (if (headingFor(toX, toY)) min(quick, start + span - now) else quick).coerceAtLeast(40f).toLong()
    }

    /** With nothing waiting for it. */
    private fun duration(far: Float): Long = (150f + 11f * sqrt(far / dp)).coerceAtMost(430f).toLong()
}
