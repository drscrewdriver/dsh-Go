package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.CornerPathEffect
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Shader
import android.view.View
import android.view.animation.AnimationUtils
import android.widget.FrameLayout
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayMotion
import io.github.ccch1mneyyy.dsh_app.theme.ThemeAccent
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Shows where Skydive touches the screen. The arrow is a sprite moved by the compositor; under it,
 * [Touches] draws what the finger is doing — a tap is one ring, a hold fills one, a swipe leaves a
 * short tail, two fingers are two — and nothing at all once it has been done.
 *
 * A touch either waits for the pointer, which is then seen on its way, or it does not, and then the
 * pointer is simply there with it. It never comes after.
 */
internal class SkydivePointerView(context: Context) : FrameLayout(context) {
    private val dp = resources.displayMetrics.density
    private val color = SkydiveLook.mark(ThemeAccent.notificationColor(context))
    private val motion = SkydivePointerMotion(dp)
    private val touches = Touches(context)
    private val arrow = Arrow(context)

    /** Squeezed under a press, leaning into a run. */
    private val press = SpringValue(1f, SpringSpec(520f, 0.62f), positionEpsilon = 0.002f, velocityEpsilon = 0.02f)
    private val lean = SpringValue(0f, SpringSpec(260f, 0.8f), positionEpsilon = 0.05f, velocityEpsilon = 0.5f)
    private var present = false

    /** Has been somewhere on this screen, and comes from there. */
    private var placed = false

    /** What to do once the pointer has got to where it is going. */
    private var onArrival: ((Long) -> Unit)? = null
    private var leaveAt = 0L
    private var last = 0L
    private var ticking = false
    private val tick = Runnable {
        ticking = false
        step(AnimationUtils.currentAnimationTimeMillis())
    }

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        clipChildren = false
        addView(touches, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        val size = (ARROW_DP * dp).roundToInt()
        addView(arrow, LayoutParams(size, size))
        arrow.pivotX = TIP_DP * dp
        arrow.pivotY = TIP_DP * dp
        arrow.alpha = 0f
    }

    /** Shows [action]. A touch that waits for the pointer has [arrived], called when it is there. */
    fun show(action: ResolvedAction, widthPx: Int, heightPx: Int, arrived: (() -> Unit)? = null) {
        if (widthPx <= 0 || heightPx <= 0 || width == 0) {
            arrived?.invoke()
            return
        }
        val sx = width / widthPx.toFloat()
        val sy = height / heightPx.toFloat()
        val now = AnimationUtils.currentAnimationTimeMillis()
        val animate = OverlayMotion.on()
        when (action) {
            is ResolvedAction.Hover -> {
                touches.drop()
                onArrival = null
                travel(now, action.x * sx, action.y * sy, animate, null)
            }
            is ResolvedAction.Tap -> land(now, action.x * sx, action.y * sy, animate, arrived) { at ->
                touches.tap(motion.x, motion.y, at)
            }
            is ResolvedAction.LongPress -> land(now, action.x * sx, action.y * sy, animate, arrived) { at ->
                touches.hold(motion.x, motion.y, at, action.durationMs)
                leaveAt = at + action.durationMs + STAY_MS
            }
            is ResolvedAction.TouchDown -> land(now, action.x * sx, action.y * sy, animate, arrived, touches::down)
            is ResolvedAction.TouchMove -> {
                onArrival?.invoke(now)
                onArrival = null
                if (animate) motion.glide(now, action.x * sx, action.y * sy, FOLLOW_MS, straight = true) else motion.snap(action.x * sx, action.y * sy)
            }
            is ResolvedAction.TouchUp -> {
                if (animate) motion.glide(now, action.x * sx, action.y * sy, FOLLOW_MS, straight = true) else motion.snap(action.x * sx, action.y * sy)
                onArrival = { at -> touches.up(motion.x, motion.y, at) }
            }
            is ResolvedAction.Swipe -> {
                val run = action.durationMs.coerceAtLeast(60L)
                land(now, action.x0 * sx, action.y0 * sy, animate, arrived) { at ->
                    touches.down(at)
                    if (animate) motion.carry(at, action.x1 * sx, action.y1 * sy, run, slowing = action.easeOut) else {
                        touches.streak(action.x0 * sx, action.y0 * sy, action.x1 * sx, action.y1 * sy)
                        motion.snap(action.x1 * sx, action.y1 * sy)
                    }
                    onArrival = { end -> touches.up(motion.x, motion.y, end) }
                    leaveAt = at + run + STAY_MS
                }
            }
            is ResolvedAction.Pinch -> {
                onArrival = null
                motion.snap(action.cx * sx, action.cy * sy)
                touches.pinch(motion.x, motion.y, action.startHalfSpan * sx, action.endHalfSpan * sx, now, action.durationMs)
                leaveAt = now + action.durationMs + STAY_MS
            }
            else -> return
        }
        leaveAt = max(leaveAt, now + STAY_MS)
        present = true
        placed = true
        last = now
        run()
    }

    private fun travel(now: Long, x: Float, y: Float, animate: Boolean, ms: Long?) {
        if (placed && animate) motion.glide(now, x, y, ms) else motion.snap(x, y)
    }

    /** Comes down on a point, doing [then] there: once it has got there if the touch waits for it. */
    private fun land(now: Long, x: Float, y: Float, animate: Boolean, arrived: (() -> Unit)?, then: (Long) -> Unit) {
        touches.drop()
        onArrival = null
        val down = { at: Long ->
            if (animate) press.setTarget(1f, initialVelocity = -7f)
            then(at)
        }
        if (arrived != null) {
            travel(now, x, y, animate, motion.reach(now, x, y))
            onArrival = { at ->
                arrived()
                down(at)
            }
        } else {
            motion.snap(x, y)
            lean.snapTo(0f)
            arrow.alpha = 1f
            down(now)
        }
    }

    fun clear() {
        removeCallbacks(tick)
        ticking = false
        present = false
        onArrival = null
        leaveAt = 0L
        motion.snap(motion.x, motion.y)
        press.snapTo(1f)
        lean.snapTo(0f)
        arrow.alpha = 0f
        touches.clear()
        setHighRefreshHint(false)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        placed = false
    }

    override fun onDetachedFromWindow() {
        clear()
        super.onDetachedFromWindow()
    }

    private fun run() {
        if (ticking || !isAttachedToWindow) return
        removeCallbacks(tick)
        ticking = true
        setHighRefreshHint(true)
        postOnAnimation(tick)
    }

    private fun step(now: Long) {
        if (!present) return
        val animate = OverlayMotion.on()
        val dt = (now - last).coerceIn(0L, 50L) / 1000f
        last = now
        val going = motion.sample(now)
        val gone = ((now - leaveAt).toFloat() / SkydiveLook.ENTER_MS).coerceIn(0f, 1f)
        val seen = arrow.alpha
        val wanted = if (touches.pinching(now)) 0f else 1f - gone
        // Comes up over a few frames, and steps aside while two fingers are at work.
        arrow.alpha = if (animate && gone == 0f) seen + (wanted - seen).coerceIn(-dt * 8f, dt * 14f) else wanted
        // There once it can be seen there. The last few pixels of a gentle stop are not worth
        // keeping a touch waiting for.
        if (arrow.alpha >= SEEN && (!going || motion.remaining() < 2.5f * dp)) onArrival?.let {
            onArrival = null
            it(now)
        }
        lean.setTarget((motion.vx * 2.4f / dp).coerceIn(-MAX_LEAN, MAX_LEAN))
        val leaning = lean.step(dt)
        val pressing = press.step(dt)
        if (gone >= 1f) {
            clear()
            return
        }
        arrow.translationX = motion.x - TIP_DP * dp
        arrow.translationY = motion.y - TIP_DP * dp
        arrow.rotation = lean.value
        arrow.scaleX = press.value
        arrow.scaleY = press.value
        val touching = touches.step(motion.x, motion.y, now, animate)

        if (going || leaning || pressing || touching || onArrival != null || arrow.alpha != wanted || gone > 0f) run() else {
            setHighRefreshHint(false)
            postDelayed(tick, (leaveAt - now).coerceAtLeast(1L))
        }
    }

    /** Tip up and to the left, sides slightly hollow: drawn once, then only moved. */
    private inner class Arrow(context: Context) : View(context) {
        private val shape = Path().apply {
            val o = TIP_DP * dp
            moveTo(o, o)
            lineTo(o + 6.2f * dp, o + 19.4f * dp)
            lineTo(o + 9.9f * dp, o + 11.6f * dp)
            lineTo(o + 18f * dp, o + 8.4f * dp)
            close()
        }
        private val round = CornerPathEffect(3.2f * dp)
        private val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL_AND_STROKE
            strokeWidth = 4.2f * dp
            strokeJoin = Paint.Join.ROUND
            pathEffect = round
            color = Color.WHITE
            setShadowLayer(5f * dp, 0f, 2f * dp, 0x4D000000)
        }
        private val body = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            pathEffect = round
            color = this@SkydivePointerView.color
        }

        init {
            setLayerType(LAYER_TYPE_HARDWARE, null)
        }

        override fun onDraw(canvas: Canvas) {
            canvas.drawPath(shape, edge)
            canvas.drawPath(shape, body)
        }
    }

    /** What the finger under the arrow is doing. */
    private inner class Touches(context: Context) : View(context) {
        private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
        private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
        }
        private val shape = Path()

        /** Rings spreading from a finger that has just let go. */
        private val rings = ArrayList<FloatArray>()
        private val ringAt = ArrayList<Long>()
        private var downAt = 0L
        private var x = 0f
        private var y = 0f
        private var holdMs = 0L
        private var pinchAt = 0L
        private var pinchMs = 0L
        private var spanFrom = 0f
        private var spanTo = 0f
        private val trailX = ArrayDeque<Float>()
        private val trailY = ArrayDeque<Float>()
        private val trailAt = ArrayDeque<Long>()
        private var still = false
        private var now = 0L
        private var drew = false

        fun tap(x: Float, y: Float, at: Long) = up(x, y, at)

        fun down(at: Long) {
            downAt = at
            holdMs = 0L
        }

        fun hold(x: Float, y: Float, at: Long, ms: Long) {
            this.x = x
            this.y = y
            downAt = at
            holdMs = ms.coerceAtLeast(200L)
        }

        fun up(x: Float, y: Float, at: Long) {
            downAt = 0L
            holdMs = 0L
            rings += floatArrayOf(x, y)
            ringAt += at
        }

        fun pinch(x: Float, y: Float, from: Float, to: Float, at: Long, ms: Long) {
            drop()
            this.x = x
            this.y = y
            spanFrom = from
            spanTo = to
            pinchAt = at
            pinchMs = ms.coerceAtLeast(200L)
        }

        fun pinching(now: Long) = pinchAt != 0L && now < pinchAt + pinchMs

        /** With motion off a swipe is a line from one end to the other. */
        fun streak(x0: Float, y0: Float, x1: Float, y1: Float) {
            trailX.clear()
            trailY.clear()
            trailAt.clear()
            for ((px, py) in listOf(x0 to y0, x1 to y1)) {
                trailX += px
                trailY += py
                trailAt += 0L
            }
            still = true
        }

        /** Whatever was held down is no longer. */
        fun drop() {
            downAt = 0L
            holdMs = 0L
            pinchAt = 0L
        }

        fun clear() {
            drop()
            rings.clear()
            ringAt.clear()
            trailX.clear()
            trailY.clear()
            trailAt.clear()
            still = false
            if (drew) invalidate()
        }

        /** True while there is something here that will look different in the next frame. */
        fun step(px: Float, py: Float, now: Long, animate: Boolean): Boolean {
            this.now = now
            if (downAt != 0L && holdMs == 0L) {
                x = px
                y = py
                trailX += px
                trailY += py
                trailAt += now
            }
            while (!still && trailAt.isNotEmpty() && now - trailAt.first() > TAIL_MS) {
                trailX.removeFirst()
                trailY.removeFirst()
                trailAt.removeFirst()
            }
            if (holdMs != 0L && now >= downAt + holdMs) up(x, y, now)
            if (pinchAt != 0L && now >= pinchAt + pinchMs) {
                pinchAt = 0L
                for (side in SIDES) up(x + spanTo * side, y, now)
            }
            while (ringAt.isNotEmpty() && now - ringAt.first() > RING_MS) {
                ringAt.removeAt(0)
                rings.removeAt(0)
                if (still) clear()
            }
            val busy = downAt != 0L || pinchAt != 0L || rings.isNotEmpty() || trailAt.isNotEmpty()
            if (busy || drew) invalidate()
            return busy && (animate || rings.isNotEmpty() || holdMs != 0L || pinchAt != 0L)
        }

        override fun onDraw(canvas: Canvas) {
            drew = downAt != 0L || pinchAt != 0L || rings.isNotEmpty() || trailAt.isNotEmpty()
            if (trailAt.size > 1) tail(canvas)
            if (downAt != 0L) {
                finger(canvas, x, y, SkydiveLook.out(SkydiveLook.ramp(now, downAt, 160L)))
                if (holdMs != 0L) filling(canvas, SkydiveLook.ramp(now, downAt, holdMs))
            }
            if (pinchAt != 0L) {
                val t = SkydiveLook.hand(SkydiveLook.ramp(now, pinchAt, pinchMs))
                val span = spanFrom + (spanTo - spanFrom) * t
                val seen = SkydiveLook.out(SkydiveLook.ramp(now, pinchAt, 160L))
                for (side in SIDES) {
                    band(canvas, span, side, seen)
                    finger(canvas, x + span * side, y, seen)
                }
            }
            for (i in rings.indices) spread(canvas, rings[i][0], rings[i][1], SkydiveLook.ramp(now, ringAt[i], RING_MS))
        }

        /** A fingertip resting on the glass. */
        private fun finger(canvas: Canvas, x: Float, y: Float, t: Float) {
            fill.shader = null
            fill.color = SkydiveLook.fade(color, 0.26f * t)
            canvas.drawCircle(x, y, FINGER_DP * dp * (0.6f + 0.4f * t), fill)
            ring.color = SkydiveLook.fade(color, 0.7f * t)
            ring.strokeWidth = 1.5f * dp
            canvas.drawCircle(x, y, FINGER_DP * dp * (0.6f + 0.4f * t), ring)
        }

        /** A hold, going round as it lasts. */
        private fun filling(canvas: Canvas, t: Float) {
            val r = (FINGER_DP + 8f) * dp
            ring.strokeWidth = 3f * dp
            ring.color = SkydiveLook.fade(color, 0.2f)
            canvas.drawCircle(x, y, r, ring)
            ring.color = color
            canvas.drawArc(x - r, y - r, x + r, y + r, -90f, 360f * t, false, ring)
        }

        /** One ring, thinning out as it goes. */
        private fun spread(canvas: Canvas, x: Float, y: Float, t: Float) {
            val out = SkydiveLook.out(t)
            fill.shader = null
            fill.color = SkydiveLook.fade(color, 0.3f * (1f - out))
            canvas.drawCircle(x, y, FINGER_DP * dp, fill)
            ring.color = SkydiveLook.fade(color, 0.9f * (1f - t) * (1f - t))
            ring.strokeWidth = (2.6f - 1.6f * out) * dp
            canvas.drawCircle(x, y, (8f + 20f * out) * dp, ring)
        }

        /** Where the finger has just been: as wide as it at one end, nothing at the other. */
        private fun tail(canvas: Canvas) {
            shape.rewind()
            val n = trailAt.size
            val fromX = trailX.first()
            val fromY = trailY.first()
            if (hypot(trailX.last() - fromX, trailY.last() - fromY) < 4f * dp) return
            for (side in SIDES) {
                val order = if (side > 0) 0 until n else (n - 1 downTo 0)
                for (i in order) {
                    val a = max(0, i - 1)
                    val b = min(n - 1, i + 1)
                    val dx = trailX[b] - trailX[a]
                    val dy = trailY[b] - trailY[a]
                    val length = max(hypot(dx, dy), 0.01f)
                    val half = FINGER_DP * 0.72f * dp * i / (n - 1f)
                    val px = trailX[i] - dy / length * half * side
                    val py = trailY[i] + dx / length * half * side
                    if (side > 0 && i == 0) shape.moveTo(px, py) else shape.lineTo(px, py)
                }
            }
            shape.close()
            fill.shader = LinearGradient(fromX, fromY, trailX.last(), trailY.last(), SkydiveLook.fade(color, 0f), SkydiveLook.fade(color, 0.42f), Shader.TileMode.CLAMP)
            fill.color = Color.BLACK
            canvas.drawPath(shape, fill)
            fill.shader = null
        }

        /** How far one of two fingers has come, widening up to it from nothing. */
        private fun band(canvas: Canvas, span: Float, side: Float, alpha: Float) {
            val way = if (spanTo > spanFrom) side else -side
            val from = x + spanFrom * side
            val to = x + span * side - FINGER_DP * dp * way
            // Nothing until the finger is clear of where it began.
            if ((to - from) * way < 2f * dp) return
            val half = FINGER_DP * 0.6f * dp
            shape.rewind()
            shape.moveTo(from, y)
            shape.lineTo(to, y - half)
            shape.lineTo(to, y + half)
            shape.close()
            fill.shader = LinearGradient(from, y, to, y, SkydiveLook.fade(color, 0f), SkydiveLook.fade(color, 0.36f * alpha), Shader.TileMode.CLAMP)
            fill.color = Color.BLACK
            canvas.drawPath(shape, fill)
            fill.shader = null
        }
    }

    private companion object {
        const val ARROW_DP = 40f
        const val TIP_DP = 9f
        const val FINGER_DP = 12f
        const val MAX_LEAN = 7f

        /** How long the pointer stays after the last thing it did. */
        const val STAY_MS = 3_200L

        /** Opaque enough to have been noticed. */
        const val SEEN = 0.7f

        /** Moves come in every few frames; each is reached just as the next arrives. */
        const val FOLLOW_MS = 70L
        const val RING_MS = 420L
        const val TAIL_MS = 190L
        val SIDES = floatArrayOf(1f, -1f)
    }
}
