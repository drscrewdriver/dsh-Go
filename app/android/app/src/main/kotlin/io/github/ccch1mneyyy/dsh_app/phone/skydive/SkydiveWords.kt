package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.content.Context
import android.graphics.Canvas
import android.os.Build
import android.view.View
import android.view.WindowInsets
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayMotion
import io.github.ccch1mneyyy.dsh_app.phone.skydive.SkydiveAnnotationStore.DrawableItem.Label
import io.github.ccch1mneyyy.dsh_app.theme.ThemeAccent
import kotlin.math.max
import kotlin.math.min

/** Where words nobody gave a place rest: at the bottom, or just above whatever there needs to be seen. */
internal object CaptionSeat {
    /**
     * The bottom edge for a caption [height] tall that would rest at [rest] and must stay under
     * [ceiling]. When everything up to there is busy it stays where it was.
     */
    fun bottom(rest: Float, height: Float, left: Float, right: Float, ceiling: Float, busy: List<PlacementBox>, gap: Float): Float {
        var at = rest
        repeat(busy.size) {
            val seat = PlacementBox(left, at - height, right, at)
            val top = busy.filter { it.overlapArea(seat, gap) > 0f }.minOfOrNull { it.top } ?: return at
            at = min(at - 1f, top - gap)
            if (at - height < ceiling) return rest
        }
        return at
    }
}

/**
 * Everything Skydive writes on the screen. Words with a place appear at that place, as many at once
 * as there are; words without one run on in a single caption at the bottom. When a place turns up
 * for something the caption is already saying, it leaves the caption and goes there, mid-sentence.
 */
internal class SkydiveWords(
    context: Context,
    private val store: SkydiveAnnotationStore,
    private val stream: () -> Pair<Int, Int>,
) : View(context) {
    private val dp = resources.displayMetrics.density
    private val theme = SkydiveLook.mark(ThemeAccent.notificationColor(context))
    private val type = SpeechType(context)
    private val material = SkydiveSurface(dp)
    private val notes = SkydiveCallouts(dp, theme, type, ::lift)
    private var caption: SpeechBubble? = null

    /** The one before, folding away under a new one of a different kind. */
    private var old: SpeechBubble? = null
    private val seat = SpringValue(spec = SpringSpec.CRITICALLY_DAMPED, positionEpsilon = 0.5f, velocityEpsilon = 2.5f)
    private var area = SkydiveLabelArea(0f, 0f, 0f, 0f)
    private var marks = emptyList<SkydiveMark>()
    private var written = emptyList<PlacementBox>()
    private var touched = emptyList<PlacementBox>()
    private var last = 0L

    /** Said before the view had a size to lay it out in. */
    private val early = ArrayList<() -> Unit>()
    private val wake = Runnable { invalidate() }
    private val release = Runnable {
        touched = emptyList()
        invalidate()
    }

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    /** Says [text] in the caption. [color] and [textStyle] are what it was asked to look like. */
    fun caption(commandId: String?, text: String, streaming: Boolean, color: Int? = null, textStyle: String? = null) {
        val words = text.trim().replace(SPACES, " ").take(SkydiveEvents.MAX_TEXT_CHARS)
        if (words.isEmpty()) return
        if (width == 0) {
            early += { caption(commandId, text, streaming, color, textStyle) }
            return
        }
        val now = clock()
        val id = commandId?.ifBlank { null }
        // It has found its place on the page since this was sent.
        if (notes.has(id)) return
        val tone = color?.let { SkydiveLook.tone(it, theme) }
        val style = type.line(classifyCalloutTypography(textStyle), min(area.width, 348f * dp), 3)
        val current = caption?.takeUnless { it.speech.gone(now) }
        val next = when {
            current == null -> null
            current.speech.has(id) -> current
            current.tone == tone && current.style == style -> current
            else -> null
        } ?: SpeechBubble(dp, style, type).also {
            current?.speech?.dismiss(now)
            old = current
            caption = it
        }
        // The colour may only be known once the sentence is finished.
        if (next.speech.parts.all { it.id == id }) next.tone = tone ?: next.tone
        next.say(id, words, streaming, now)
        invalidate()
    }

    fun cancelCaption(commandId: String? = null) {
        val bubble = caption ?: return
        if (commandId == null) bubble.speech.dismiss(clock()) else bubble.drop(commandId, clock())
        invalidate()
    }

    /** Shapes on the page; the caption never sits on them and notes put on one stand beside it. */
    fun marked(marks: List<SkydiveMark>, writing: PlacementBox?) {
        this.marks = marks
        written = listOfNotNull(writing)
        invalidate()
    }

    /** Where the phone is being touched right now. Kept clear for a while, as the next touch is often near. */
    fun touching(points: List<Pair<Float, Float>>) {
        val r = 30f * dp
        touched = points.map { (x, y) -> PlacementBox(x - r, y - r, x + r, y + r) }
        removeCallbacks(release)
        postDelayed(release, TOUCH_MS)
        invalidate()
    }

    override fun onApplyWindowInsets(insets: WindowInsets): WindowInsets {
        settle(insets)
        invalidate()
        return super.onApplyWindowInsets(insets)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        settle(rootWindowInsets)
        val before = caption
        caption = null
        old = null
        notes.reset()
        before?.speech?.parts?.forEach { caption(it.id, it.text, it.more, before.tone) }
        early.forEach { it() }
        early.clear()
    }

    override fun onDetachedFromWindow() {
        removeCallbacks(wake)
        removeCallbacks(release)
        super.onDetachedFromWindow()
    }

    @Suppress("DEPRECATION")
    private fun settle(insets: WindowInsets?) {
        val m = 12f * dp
        area = when {
            insets == null -> SkydiveLabelArea(m, m, width - m, height - m)
            Build.VERSION.SDK_INT >= 30 -> insets.getInsets(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime(),
            ).let { SkydiveLabelArea(m + it.left, m + it.top, width - m - it.right, height - m - it.bottom) }
            else -> SkydiveLabelArea(
                m + insets.systemWindowInsetLeft, m + insets.systemWindowInsetTop,
                width - m - insets.systemWindowInsetRight, height - m - insets.systemWindowInsetBottom,
            )
        }
        notes.area = area
    }

    /** Takes [label] out of the caption, if the caption is what has been saying it. */
    private fun lift(label: Label, style: SpeechStyle, now: Long): SkydiveCallouts.Lifted? {
        val bubble = caption ?: return null
        val id = label.commandId ?: return null
        if (!bubble.speech.has(id) || bubble.shown == 0f) return null
        val left = area.centerX - bubble.width / 2f
        val top = seat.value - bubble.height
        val alone = bubble.speech.parts.size == 1
        if (alone) caption = null
        if (alone && !label.isPlatter && bubble.style.kind == style.kind) return SkydiveCallouts.Lifted(bubble, left, top)
        val (x, y) = if (alone) bubble.style.padH to bubble.style.padV else bubble.spot(id)
        val next = SpeechBubble(dp, style, type).also { it.carryOn(bubble, id, now) }
        if (!alone) bubble.drop(id, now)
        return SkydiveCallouts.Lifted(next, left + x - style.padH, top + y - style.padV)
    }

    override fun onDraw(canvas: Canvas) {
        val now = drawingTime
        val animate = OverlayMotion.on()
        val (ww, wh) = stream()
        val labels = store.snapshot().first.filterIsInstance<Label>().filter { it.end > now }
        val at = { label: Label -> SkydiveAnnotationStore.mapToView(label.at, label.normalized, ww, wh, width.toFloat(), height.toFloat()) }
        val asked = { label: Label -> label.preferredSize?.let {
                val (sx, sy) = if (label.normalizedSize) 1 to 1 else ww to wh
                it.width.toFloat() * width / sx to it.height.toFloat() * height / sy
            }
        }

        // Notes first: one of them may be taking its words out of the caption.
        var moving = notes.draw(canvas, labels, at, asked, marks, touched, now, animate)
        if (caption != null || old != null) {
            if (caption(canvas, now, animate)) moving = true
        }

        removeCallbacks(wake)
        setHighRefreshHint(moving)
        if (moving) {
            postInvalidateOnAnimation()
            return
        }
        val due = min(caption?.speech?.leavesAt() ?: Long.MAX_VALUE, labels.minOfOrNull { it.end } ?: Long.MAX_VALUE)
        if (due != Long.MAX_VALUE) postDelayed(wake, (due - now).coerceAtLeast(1L))
    }

    private fun caption(canvas: Canvas, now: Long, animate: Boolean): Boolean {
        val dt = (now - last).coerceIn(0L, 50L) / 1000f
        last = now
        var moving = false
        old?.let {
            moving = it.step(now, animate)
            if (it.shown == 0f) old = null
        }
        val said = caption
        if (said != null) {
            val fresh = said.shown == 0f && old == null
            // One bubble at a time: the next opens as the last is all but gone.
            if ((old?.shown ?: 0f) < 0.4f && said.step(now, animate)) moving = true
            if (said.shown == 0f && old == null && now >= said.speech.leavesAt()) {
                caption = null
                return moving
            }
            val half = max(said.fullWidth, width * 0.4f) / 2f
            val busy = marks.map { it.box } + written + touched + notes.boxes
            seat.setTarget(
                CaptionSeat.bottom(
                    area.bottom - 20f * dp, said.fullHeight, area.centerX - half, area.centerX + half,
                    area.top + 66f * dp, busy, 16f * dp,
                ),
            )
            if (fresh || !animate) seat.snapTo(seat.target)
        }
        if (seat.step(dt)) moving = true
        old?.let { put(canvas, it, now) }
        said?.let { put(canvas, it, now) }
        return moving
    }

    private fun put(canvas: Canvas, bubble: SpeechBubble, now: Long) {
        val x = area.centerX
        val bottom = seat.value + (1f - bubble.shown) * 8f * dp
        bubble.draw(canvas, material, x - bubble.width / 2f, bottom - bubble.height, x, bottom, now)
    }

    private fun clock() = System.nanoTime() / 1_000_000L

    private companion object {
        const val TOUCH_MS = 2_500L

        /** Runs of blanks close up; a line break is a line break. */
        val SPACES = Regex("""[^\S\n]+""")
    }
}
