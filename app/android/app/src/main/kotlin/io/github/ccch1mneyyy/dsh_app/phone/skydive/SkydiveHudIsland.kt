package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.content.Context
import android.graphics.Canvas
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.view.Choreographer
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import io.github.ccch1mneyyy.dsh_app.phone.a11y.IslandSteps
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayMotion
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayPalette
import io.github.ccch1mneyyy.dsh_app.phone.a11y.dp
import io.github.ccch1mneyyy.dsh_app.phone.a11y.dpf
import io.github.ccch1mneyyy.dsh_app.phone.a11y.softShadow
import kotlin.math.ceil
import kotlin.math.min

/**
 * The capsule's one surface. It hugs its line, widens and shortens with it, and for a question or a
 * reply goes out to both sides and then down into a panel; whatever is inside rides its edges. The view is as big as the
 * surface needs ([frameWidth] and the measured height); [onSettled] tells the owner when it may
 * shrink back.
 */
internal open class HudIsland(context: Context, palette: OverlayPalette) : ViewGroup(context) {
    val indicator = HudStatusIndicator(context, palette)
    val title = HudTitle(context, palette)
    private val keys = ArrayList<View>()
    private val panels = ArrayList<View>()
    private var open: View? = null

    /** The widest it may be; an open panel is exactly this wide. */
    var cap = 0
        set(value) {
            if (field == value) return
            field = value
            requestLayout()
        }

    /** Which way it grows: 0 from the left edge, 0.5 from the middle, 1 from the right. */
    var dock = 0.5f
        set(value) {
            field = value
            sync()
        }

    /** Resting on the lower edge of the screen, it grows upward. */
    var fromBottom = false
        set(value) {
            field = value
            sync()
        }
    var onSettled: () -> Unit = {}

    private val header = context.dp(44)
    private val lead = context.dp(40)
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = SkydiveLook.SURFACE }
    private val surface = RectF()
    private val near = context.dpf(IslandSteps.NEAR_DP.toFloat())
    private val size = IslandGrowth(near)
    private var primed = false
    private var arriving = false
    private var leaving = false
    private var lastNanos = 0L
    private var stepping = false
    private val frame = Choreographer.FrameCallback(::step)

    init {
        setWillNotDraw(false)
        clipChildren = false
        clipToPadding = false
        title.setPadding(lead, 0, 0, 0)
        addView(title)
        addView(indicator)
        clipToOutline = true
        outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) {
                outline.setRoundRect(
                    surface.left.toInt(), surface.top.toInt(), ceil(surface.right).toInt(), ceil(surface.bottom).toInt(), radius(),
                )
            }
        }
        softShadow(palette, 10f)
    }

    fun addKey(view: View, widthDp: Int) {
        view.layoutParams = LayoutParams(context.dp(widthDp), header)
        keys += view
        addView(view)
    }

    fun addPanel(view: View) {
        view.visibility = GONE
        panels += view
        addView(view)
    }

    /** Opens [panel] under the line, swaps it for the one that is open, or closes (null). */
    fun show(panel: View?) {
        if (open === panel) return
        val old = open
        open = panel
        val animate = primed && OverlayMotion.on()
        old?.animate()?.cancel()
        if (old != null) {
            if (animate) old.animate().alpha(0f).setStartDelay(0L).setDuration(110L).start() else old.visibility = GONE
        }
        if (panel != null) {
            panel.animate().cancel()
            panel.visibility = VISIBLE
            panel.alpha = if (animate) 0f else 1f
            // The words come in as it opens, not while it is still going out to the sides.
            val wait = if (old == null && cap - size.width > near) 170L else 70L
            if (animate) panel.animate().alpha(1f).setStartDelay(wait).setDuration(SkydiveLook.ENTER_MS).start()
        }
        requestLayout()
    }

    /** The width it is on its way to; the line gets whatever the keys leave. */
    private fun fitWidth(): Int {
        title.room = (cap - keysWidth() - lead - context.dpf(6f)).coerceAtLeast(0f)
        if (open != null) return cap
        return min(cap, ceil(lead + min(title.natural, title.room) + context.dpf(6f)).toInt() + keysWidth())
    }

    /** What the window has to be to hold it both now and where it is going. */
    fun frameWidth(): Int = maxOf(fitWidth(), if (primed) min(cap, ceil(size.width).toInt()) else 0)

    /** What takes touches: the surface where it is going, or still is if that is more. */
    fun touchBounds(out: Rect) {
        val w = frameWidth()
        val left = ((width - w) * dock).toInt()
        out.set(left, 0, left + w, height)
    }

    private fun keysWidth() = keys.sumOf { if (it.visibility == GONE) 0 else it.layoutParams.width }

    fun enter() {
        if (!OverlayMotion.on()) return
        arriving = true
        alpha = 0f
        translationY = -context.dpf(10f)
        animate().alpha(1f).setDuration(120L).start()
        animate().translationY(0f).setDuration(OverlayMotion.MORPH_MS).setInterpolator(OverlayMotion.emphasized).start()
    }

    /** Draws itself back to a dot and is gone. */
    fun leave(done: Runnable) {
        leaving = true
        size.drawIn(header.toFloat())
        start()
        animate().alpha(0f).translationY(-context.dpf(6f)).setStartDelay(70L).setDuration(SkydiveLook.LEAVE_MS)
            .setInterpolator(OverlayMotion.glide).withEndAction(done).start()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        fun exactly(px: Int) = MeasureSpec.makeMeasureSpec(px, MeasureSpec.EXACTLY)
        val target = fitWidth()
        indicator.measure(exactly(context.dp(24)), exactly(header))
        title.measure(exactly((target - keysWidth()).coerceAtLeast(0)), exactly(header))
        for (key in keys) if (key.visibility != GONE) key.measure(exactly(key.layoutParams.width), exactly(header))
        for (panel in panels) {
            if (panel.visibility != GONE) panel.measure(exactly(cap), MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
        }
        val height = header + (open?.measuredHeight ?: 0)
        aim(target.toFloat(), height.toFloat())
        setMeasuredDimension(width, maxOf(height, if (stepping) ceil(size.height).toInt() else 0))
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val width = r - l
        indicator.layout(context.dp(11), 0, context.dp(11) + indicator.measuredWidth, header)
        title.layout(0, 0, title.measuredWidth, header)
        var x = width
        for (key in keys.asReversed()) {
            if (key.visibility == GONE) continue
            key.layout(x - key.measuredWidth, 0, x, header)
            x -= key.measuredWidth
        }
        for (panel in panels) {
            if (panel.visibility != GONE) panel.layout(0, header, panel.measuredWidth, header + panel.measuredHeight)
        }
        sync()
    }

    private fun aim(width: Float, height: Float) {
        if (leaving) return
        if (!primed || !OverlayMotion.on()) {
            if (arriving) size.snapTo(header.toFloat(), header.toFloat()) else size.snapTo(width, height)
            primed = true
        }
        size.aim(width, height)
        if (!size.isSettled) start()
    }

    private fun start() {
        if (stepping || !isAttachedToWindow) return
        stepping = true
        lastNanos = 0L
        setHighRefreshHint(true)
        Choreographer.getInstance().postFrameCallback(frame)
    }

    private fun step(nanos: Long) {
        val dt = if (lastNanos > 0L) ((nanos - lastNanos).coerceIn(1_000_000L, 50_000_000L)) / 1e9f else 0.0083f
        lastNanos = nanos
        val moving = size.step(dt)
        sync()
        if (moving && isAttachedToWindow) {
            Choreographer.getInstance().postFrameCallback(frame)
            return
        }
        stepping = false
        arriving = false
        setHighRefreshHint(false)
        if (leaving) return
        for (panel in panels) if (panel !== open && panel.visibility != GONE) panel.visibility = GONE
        requestLayout()
        onSettled()
    }

    private fun radius() = min(surface.height() / 2f, context.dpf(28f))

    /** Puts the surface and everything on it where the springs are. */
    private fun sync() {
        if (!primed || width == 0) return
        val w = min(size.width, width.toFloat())
        val h = min(size.height, height.toFloat())
        val left = (width - w) * dock
        val top = if (fromBottom) height - h else 0f
        surface.set(left, top, left + w, top + h)
        indicator.translationX = left
        title.translationX = left
        title.reach = w - keysWidth() - lead
        for (key in keys) key.translationX = left + w - width
        for (panel in panels) panel.translationX = left + (w - cap) / 2f
        for (i in 0 until childCount) getChildAt(i).translationY = top
        if (arriving || leaving) {
            // The dot comes first and goes last; the words live in between.
            val shown = ((w - keysWidth() - lead * 0.8f) / (header * 0.8f)).coerceIn(0f, 1f)
            title.alpha = shown
            for (key in keys) key.alpha = shown
        } else {
            title.alpha = 1f
            for (key in keys) key.alpha = 1f
        }
        invalidateOutline()
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val r = radius()
        canvas.drawRoundRect(surface, r, r, fill)
    }

    override fun onDetachedFromWindow() {
        if (stepping) Choreographer.getInstance().removeFrameCallback(frame)
        stepping = false
        super.onDetachedFromWindow()
    }
}
