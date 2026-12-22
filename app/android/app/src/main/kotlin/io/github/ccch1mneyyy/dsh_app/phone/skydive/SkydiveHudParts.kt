package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.InsetDrawable
import android.graphics.drawable.RippleDrawable
import android.text.TextPaint
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.widget.Button
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.graphics.ColorUtils
import io.github.ccch1mneyyy.dsh_app.phone.a11y.Glyph
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayMotion
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayPalette
import io.github.ccch1mneyyy.dsh_app.phone.a11y.dp
import io.github.ccch1mneyyy.dsh_app.phone.a11y.dpf
import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.sin

/**
 * The capsule's state in one small figure: the same four strokes gather into a dot (live), stand
 * up as a voice, drop to points when muted, pair into a pause, or run while it connects.
 */
internal class HudStatusIndicator(context: Context, palette: OverlayPalette) : View(context) {
    enum class Mode { LIVE, VOICE, MUTED, BUSY, RETRY, PAUSED, ASK }

    private class Pose(val x: FloatArray, val w: Float, val h: Float, val color: Int, val moves: Boolean)

    private val spread = floatArrayOf(-6.3f, -2.1f, 2.1f, 6.3f)
    private val centre = FloatArray(4)
    private val poses = mapOf(
        Mode.LIVE to Pose(centre, 8f, 8f, palette.accent, false),
        Mode.VOICE to Pose(spread, 2.4f, 0f, palette.accent, true),
        Mode.MUTED to Pose(spread, 2.4f, 2.4f, palette.faint, false),
        Mode.BUSY to Pose(spread, 3f, 3f, palette.muted, true),
        Mode.RETRY to Pose(spread, 3f, 3f, AMBER, true),
        Mode.PAUSED to Pose(floatArrayOf(-2.8f, -2.8f, 2.8f, 2.8f), 3f, 10f, AMBER, false),
        Mode.ASK to Pose(centre, 8f, 8f, palette.accent, true),
    )
    private val density = resources.displayMetrics.density
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val born = now()
    private var from = poses.getValue(Mode.BUSY)
    private var fromMode = Mode.BUSY
    private var changedAt = Long.MIN_VALUE / 2

    var mode: Mode = Mode.BUSY
        set(value) {
            if (field == value) return
            from = poses.getValue(field)
            fromMode = field
            changedAt = now()
            field = value
            invalidate()
        }

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun now() = System.nanoTime() / 1_000_000L

    /** How tall stroke [i] stands: a voice never holds one height, the rest of the figure does. */
    private fun height(m: Mode, p: Pose, i: Int, s: Float) = if (m != Mode.VOICE) p.h else
        3.2f + 9f * (0.5f + 0.5f * sin(s * 2.6f + i * 1.9f)) * (0.62f + 0.38f * sin(s * 1.7f + i * 2.7f))

    private fun lift(m: Mode, i: Int, s: Float): Float =
        if (m == Mode.BUSY || m == Mode.RETRY) 2.6f * sin(s * 2f * PI.toFloat() / 1.5f - i * 0.75f) else 0f

    override fun onDraw(canvas: Canvas) {
        val animate = OverlayMotion.on()
        val now = now()
        val s = if (animate) (now - born) / 1000f else 0.9f
        val t = if (animate) SkydiveLook.out(SkydiveLook.ramp(now, changedAt, SkydiveLook.ENTER_MS)) else 1f
        val to = poses.getValue(mode)
        fun mix(a: Float, b: Float) = a + (b - a) * t

        canvas.save()
        canvas.translate(width / 2f, height / 2f)
        canvas.scale(density, density)
        paint.color = ColorUtils.blendARGB(from.color, to.color, t)
        if (mode == Mode.ASK && animate) {
            // One slow ring, leaving and fading: it waits, it doesn't alarm.
            val ring = (now - changedAt) % OverlayMotion.BREATH_MS / OverlayMotion.BREATH_MS.toFloat()
            val solid = paint.color
            paint.color = SkydiveLook.fade(solid, 0.34f * (1f - ring) * t)
            canvas.drawCircle(0f, 0f, 4f + 5.5f * SkydiveLook.out(ring), paint)
            paint.color = solid
        }
        for (i in 0 until 4) {
            val x = mix(from.x[i], to.x[i])
            val y = -mix(lift(fromMode, i, s), lift(mode, i, s))
            val w = mix(from.w, to.w)
            val h = mix(height(fromMode, from, i, s), height(mode, to, i, s))
            canvas.drawRoundRect(x - w / 2, y - h / 2, x + w / 2, y + h / 2, w / 2, w / 2, paint)
        }
        canvas.restore()
        if (!animate) return
        if (t < 1f) postInvalidateOnAnimation()
        // These move under a pixel a frame: 30 a second look the same as 120 and cost a quarter.
        else if (to.moves && isShown) postInvalidateDelayed(32L)
    }

    private companion object {
        const val AMBER = 0xFFF2BE5C.toInt()
    }
}

/** The capsule's one line. When it changes only the letters that differ roll over; the rest hold still. */
internal class HudTitle(context: Context, palette: OverlayPalette) : View(context) {
    private val ink = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = palette.ink
        textSize = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 14f, resources.displayMetrics)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        fontFeatureSettings = "tnum"
    }
    private var old = ""
    private var full = ""
    private var shown = ""
    private var changedAt = Long.MIN_VALUE / 2

    /** What the line would take, unshortened. */
    val natural: Float get() = ink.measureText(full)

    /** Room for the letters; longer text ends in an ellipsis. */
    var room = Float.MAX_VALUE
        set(value) {
            if (field == value) return
            field = value
            shown = fit()
            invalidate()
        }

    /** Room there is this moment: while the surface is still widening, letters fade out at its edge. */
    var reach = Float.MAX_VALUE
        set(value) {
            if (field == value) return
            field = value
            invalidate()
        }
    private val edge = Matrix()
    private val veil = LinearGradient(0f, 0f, context.dpf(14f), 0f, palette.ink, palette.ink and 0xFFFFFF, Shader.TileMode.CLAMP)

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        isClickable = true
    }

    private fun fit() = if (natural <= room) full else TextUtils.ellipsize(full, ink, room, TextUtils.TruncateAt.END).toString()

    fun show(text: String): Boolean {
        if (text == full) return false
        old = shown
        full = text
        shown = fit()
        changedAt = System.nanoTime() / 1_000_000L
        invalidate()
        return true
    }

    override fun onDraw(canvas: Canvas) {
        val t = if (OverlayMotion.on()) SkydiveLook.ramp(System.nanoTime() / 1_000_000L, changedAt, SkydiveLook.ENTER_MS) else 1f
        val base = height / 2f - (ink.fontMetrics.ascent + ink.fontMetrics.descent) / 2f
        val x0 = paddingLeft.toFloat()
        ink.shader = if (reach + 1f >= ink.measureText(shown)) null else veil.also {
            edge.setTranslate(x0 + reach - context.dpf(14f), 0f)
            it.setLocalMatrix(edge)
        }
        if (t >= 1f) {
            ink.alpha = 255
            canvas.drawText(shown, x0, base, ink)
            return
        }
        val head = old.commonPrefixWith(shown)
        val tail = old.drop(head.length).commonSuffixWith(shown.drop(head.length))
        val outgoing = old.substring(head.length, old.length - tail.length)
        val incoming = shown.substring(head.length, shown.length - tail.length)
        val e = SkydiveLook.out(t)
        val x = x0 + ink.measureText(head)
        val rise = context.dpf(9f)
        fun word(text: String, at: Float, dy: Float, alpha: Float) {
            if (text.isEmpty() || alpha <= 0f) return
            ink.alpha = (255 * alpha).toInt()
            canvas.drawText(text, at, base + dy, ink)
        }
        word(head, x0, 0f, 1f)
        word(outgoing, x, -rise * e, 1f - t * 2.2f)
        word(incoming, x, rise * (1f - e), t * 1.6f - 0.2f)
        val oldEnd = ink.measureText(outgoing)
        word(tail, x + oldEnd + (ink.measureText(incoming) - oldEnd) * e, 0f, 1f)
        postInvalidateOnAnimation()
    }
}

/** The capsule's keys. Mute and reply are bare glyphs; only stop and send sit on a disc. */
internal class HudKey(
    context: Context,
    kind: Kind,
    private val palette: OverlayPalette,
    onClick: () -> Unit,
) : View(context) {
    enum class Kind(val discDp: Float) { MIC(0f), REPLY(0f), STOP(28f), SEND(30f) }

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private var toggledAt = Long.MIN_VALUE / 2

    var kind = kind
        set(value) {
            if (field == value) return
            field = value
            invalidate()
        }

    init {
        isFocusable = true
        setOnClickListener {
            it.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
            onClick()
        }
    }

    override fun getAccessibilityClassName(): CharSequence = Button::class.java.name

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        val r = context.dp(17)
        val mask = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(Color.WHITE)
        }
        foreground = RippleDrawable(
            ColorStateList.valueOf(palette.ripple), null, InsetDrawable(mask, w / 2 - r, h / 2 - r, w / 2 - r, h / 2 - r),
        )
    }

    override fun setPressed(pressed: Boolean) {
        super.setPressed(pressed)
        press(pressed)
    }

    override fun setSelected(selected: Boolean) {
        if (selected != isSelected) toggledAt = System.nanoTime() / 1_000_000L
        super.setSelected(selected)
    }

    override fun onDraw(canvas: Canvas) {
        val cx = width / 2f
        val cy = height / 2f
        if (kind.discDp > 0f) {
            val stop = kind == Kind.STOP
            paint.style = Paint.Style.FILL
            paint.color = if (stop) palette.danger else palette.accent
            canvas.drawCircle(cx, cy, context.dpf(kind.discDp / 2f), paint)
            paint.color = palette.onAccent
            Glyph.draw(canvas, if (stop) Glyph.STOP else Glyph.SEND, cx, cy, context.dpf(if (stop) 20f else 18f), paint)
            return
        }
        val off = kind == Kind.MIC && isSelected
        val t = if (OverlayMotion.on()) SkydiveLook.ramp(System.nanoTime() / 1_000_000L, toggledAt, SkydiveLook.ENTER_MS) else 1f
        val slash = SkydiveLook.out(t).let { if (off) it else 1f - it }
        val scale = context.dpf(20f) / 24f
        canvas.save()
        canvas.translate(cx, cy)
        canvas.scale(scale, scale)
        canvas.translate(-12f, -12f)
        paint.style = Paint.Style.STROKE
        paint.strokeCap = Paint.Cap.ROUND
        paint.strokeJoin = Paint.Join.ROUND
        paint.strokeWidth = 1.75f
        paint.color = if (off) palette.danger else if (isSelected) palette.accent else palette.ink
        canvas.drawPath(if (kind == Kind.MIC) MIC else REPLY, paint)
        if (kind == Kind.MIC && slash > 0f) {
            // The stroke that crosses it out is cut free of the glyph, then drawn.
            val end = 4f + 16f * slash
            paint.color = SkydiveLook.SURFACE
            paint.strokeWidth = 5f
            canvas.drawLine(4f, 4f, end, end, paint)
            paint.color = palette.danger
            paint.strokeWidth = 1.75f
            canvas.drawLine(4f, 4f, end, end, paint)
        }
        canvas.restore()
        if (t < 1f) postInvalidateOnAnimation()
    }

    private companion object {
        val MIC = Path().apply {
            addRoundRect(9f, 2.5f, 15f, 14f, 3f, 3f, Path.Direction.CW)
            addArc(5.5f, 5f, 18.5f, 18f, 0f, 180f)
            moveTo(12f, 18f)
            lineTo(12f, 21f)
        }
        val REPLY = Path().apply {
            moveTo(9f, 17.5f)
            lineTo(4f, 20.5f)
            quadTo(3f, 21f, 3f, 20f)
            lineTo(3f, 7.5f)
            quadTo(3f, 4f, 6.5f, 4f)
            lineTo(17.5f, 4f)
            quadTo(21f, 4f, 21f, 7.5f)
            lineTo(21f, 14f)
            quadTo(21f, 17.5f, 17.5f, 17.5f)
            close()
        }
    }
}

/** One of the two answers to a question. */
internal class HudButton(context: Context, label: CharSequence, fill: Int, ink: Int, ripple: Int) : TextView(context) {
    init {
        text = label
        setTextColor(ink)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        gravity = Gravity.CENTER
        includeFontPadding = false
        minimumHeight = context.dp(44)
        background = RippleDrawable(ColorStateList.valueOf(ripple), GradientDrawable().apply {
            cornerRadius = context.dpf(18f)
            setColor(fill)
        }, null)
    }

    override fun getAccessibilityClassName(): CharSequence = Button::class.java.name

    override fun setPressed(pressed: Boolean) {
        super.setPressed(pressed)
        press(pressed, 0.97f)
    }
}

/** The question itself, scrollable when long, so its two answers always stay in reach below. */
internal class HudPrompt(context: Context, palette: OverlayPalette) : ScrollView(context) {
    private val body = TextView(context).apply {
        setTextColor(palette.ink)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
        setLineSpacing(context.dpf(3f), 1f)
        includeFontPadding = false
    }
    var availableHeight: Int = Int.MAX_VALUE
        set(value) {
            if (field == value) return
            field = value
            requestLayout()
        }

    init {
        addView(body)
        isVerticalFadingEdgeEnabled = true
        setFadingEdgeLength(context.dp(14))
        isVerticalScrollBarEnabled = false
    }

    fun show(text: String) {
        if (body.text.toString() == text) return
        body.text = text
        scrollTo(0, 0)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val limit = minOf(ceil(body.lineHeight * 5.5f).toInt(), availableHeight)
        super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(limit, MeasureSpec.AT_MOST))
    }
}

internal fun View.press(down: Boolean, depth: Float = 0.9f) {
    val s = if (down) depth else 1f
    if (OverlayMotion.on()) {
        animate().scaleX(s).scaleY(s).setDuration(if (down) 90L else 220L).setInterpolator(OverlayMotion.glide).start()
    } else {
        scaleX = s
        scaleY = s
    }
}
