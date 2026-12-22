package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.view.View

/** A line while the model is still writing it, drawn with the same pen [SkydiveInk] finishes it with. */
internal class SkydiveStrokePreview(private val host: View, private val theme: Int) {
    private val dp = host.resources.displayMetrics.density
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val outline = Path()
    private val xs = ArrayList<Float>()
    private val ys = ArrayList<Float>()
    private var pen: PenStroke? = null
    private var id: String? = null
    private var start = 0L
    private var from = 0f
    private var visible = 0f
    private val expire = Runnable { clear() }

    /** What the line covers so far, for the caption to keep clear of. */
    val box: PlacementBox?
        get() = if (pen == null) null else PlacementBox(xs.min(), ys.min(), xs.max(), ys.max())

    fun append(update: SkydivePreviewUpdate, ww: Int, wh: Int, now: Long) {
        if (update.commandId != id || update.op == "begin") {
            clear()
            id = update.commandId
            paint.color = SkydiveLook.tone(SkydiveAnnotationStore.parseDrawingColor(update.color), theme)
        }
        val normalized = update.appendPoints.all { SkydiveAnnotationStore.isNormalized(it) }
        val sx = host.width.toFloat() / if (normalized) 1 else ww
        val sy = host.height.toFloat() / if (normalized) 1 else wh
        for (pt in update.appendPoints) {
            xs += pt.x.toFloat() * sx
            ys += pt.y.toFloat() * sy
        }
        if (xs.size > 1) {
            pen = PenStroke(PenStroke.through(xs.toFloatArray(), ys.toFloatArray()), 2.5f * dp, dp, taperOut = false)
        }
        from = visible
        start = now
        host.removeCallbacks(expire)
        host.postDelayed(expire, 7_000L)
        host.postInvalidateOnAnimation()
    }

    fun draw(canvas: Canvas, now: Long, animate: Boolean): Boolean {
        val pen = pen ?: return false
        val t = if (animate) SkydiveLook.ramp(now, start, CATCH_UP_MS) else 1f
        visible = from + (pen.length - from) * SkydiveLook.out(t)
        outline.rewind()
        pen.trace(outline, 0f, visible)
        canvas.drawPath(outline, paint)
        return t < 1f
    }

    fun clear(commandId: String? = null): Boolean {
        if (id == null || commandId != null && commandId != id) return false
        host.removeCallbacks(expire)
        id = null
        pen = null
        xs.clear()
        ys.clear()
        visible = 0f
        host.invalidate()
        return true
    }

    private companion object {
        /** Points come in every tenth of a second or so; the line spends about that long getting to each. */
        const val CATCH_UP_MS = 120L
    }
}
