package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.content.Context
import android.graphics.Canvas
import android.view.View
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayMotion
import io.github.ccch1mneyyy.dsh_app.phone.skydive.SkydiveAnnotationStore.DrawableItem
import io.github.ccch1mneyyy.dsh_app.theme.ThemeAccent
import kotlin.math.min

/**
 * The sheet laid over the page: the shapes in [store], and the stroke being written now.
 * It draws only while something on it moves and otherwise sleeps until the next thing is due to go.
 */
internal class SkydiveAnnotationCanvas(
    context: Context,
    private val store: SkydiveAnnotationStore,
    private val stream: () -> Pair<Int, Int>,
    private val onExpired: () -> Unit,
) : View(context) {
    /** Told what is drawn, and where the pen is still writing, whenever that changes. */
    var onMarks: (List<SkydiveMark>, PlacementBox?) -> Unit = { _, _ -> }

    private val theme = SkydiveLook.mark(ThemeAccent.notificationColor(context))
    val stroke = SkydiveStrokePreview(this, theme)
    val ink = SkydiveInk(resources.displayMetrics.density, theme)
    private var source = 0 to 0
    private var told: Pair<List<SkydiveMark>, PlacementBox?> = emptyList<SkydiveMark>() to null
    private val wake = Runnable { invalidate() }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        ink.reset()
        stroke.clear()
    }

    override fun onDetachedFromWindow() {
        removeCallbacks(wake)
        stroke.clear()
        super.onDetachedFromWindow()
    }

    override fun onDraw(canvas: Canvas) {
        val now = drawingTime
        val animate = OverlayMotion.on()
        val size = stream()
        val (ww, wh) = size
        if (size != source) {
            source = size
            ink.reset()
        }
        var due = Long.MAX_VALUE
        for (item in store.snapshot().first) {
            if (item is DrawableItem.Label) due = min(due, item.end)
            if (item is DrawableItem.Polyline) item.expiresAtMs?.let { due = min(due, it) }
        }
        if (due <= now && store.expire(now)) onExpired()
        val items = store.snapshot().first

        var moving = ink.draw(canvas, items, ww, wh, width, height, now, animate)
        if (stroke.draw(canvas, now, animate)) moving = true
        val drawn = ink.marks to stroke.box
        if (drawn != told) {
            told = drawn
            onMarks(drawn.first, drawn.second)
        }
        removeCallbacks(wake)
        setHighRefreshHint(moving)
        if (moving) postInvalidateOnAnimation() else sleep(items, now, animate)
    }

    private fun sleep(items: List<DrawableItem>, now: Long, animate: Boolean) {
        val due = items.minOfOrNull {
            when (it) {
                is DrawableItem.Label -> it.end
                is DrawableItem.Polyline -> (it.expiresAtMs ?: Long.MAX_VALUE) - if (animate) SkydiveInk.TAIL_MS else 0L
                else -> Long.MAX_VALUE
            }
        } ?: return
        if (due < Long.MAX_VALUE / 2) postDelayed(wake, (due - now).coerceAtLeast(1L))
    }
}
