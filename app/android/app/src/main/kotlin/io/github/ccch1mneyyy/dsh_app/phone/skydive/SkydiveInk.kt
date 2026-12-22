package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.RectF
import android.graphics.Typeface
import androidx.core.graphics.ColorUtils
import io.github.ccch1mneyyy.dsh_app.phone.skydive.SkydiveAnnotationStore.DrawableItem
import java.util.IdentityHashMap
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * A shape on screen. A [frame] goes round something and text put on it is about that; the open
 * [ends] of a line are where text is put to say what the line is for.
 */
internal data class SkydiveMark(val box: PlacementBox, val readyAt: Long, val frame: Boolean, val ends: List<End>) {
    /** An end of a line and the way it points, away from the rest of the line. */
    data class End(val x: Float, val y: Float, val outX: Float, val outY: Float)
}

/**
 * Everything drawn on the page: boxes, circles, arrows and handwriting, each put down by one pen
 * that takes them in turn, speeds up and slows down as a hand would, and rests when it is done.
 */
internal class SkydiveInk(private val dp: Float, private val theme: Int) {
    /** The next stroke was watched while it was written; it isn't written again. */
    var settleNext = false

    private enum class Brush { PEN, HIGHLIGHTER, DASHED, LASER }

    private class Shape(val item: DrawableItem) {
        val strokes = ArrayList<PenStroke>()
        val body = Path()
        var color = 0
        var wash = 0
        var width = 0f
        var brush = Brush.PEN
        var arrow = false
        var badge: String? = null
        var badgeX = 0f
        var badgeY = 0f
        var start = 0L
        var removed = 0L
        var settled: Path? = null
        var ms = 0L
        lateinit var box: PlacementBox
        var frame = true
        var ends = emptyList<SkydiveMark.End>()
    }

    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        textSize = 12.5f * dp
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        textAlign = Paint.Align.CENTER
        fontFeatureSettings = "tnum"
    }
    private val dashes = DashPathEffect(floatArrayOf(7f * dp, 7f * dp), 0f)
    private val material = SkydiveSurface(dp)
    private val trace = Path()
    private val tip = FloatArray(4)
    private val shapes = ArrayList<Shape>()
    private var last: List<DrawableItem>? = null

    /**
     * A page may be drawn full. What has long dried is one picture, the first [dried] of [shapes],
     * so thousands of strokes cost no more to show than the few still being written.
     */
    private var sheet: Bitmap? = null
    private var dried = 0

    /** The latest of them: what is being written is about these, and has to find room beside them. */
    var marks = emptyList<SkydiveMark>()
        private set

    fun reset() {
        last = null
        shapes.clear()
        marks = emptyList()
        sheet = null
        dried = 0
    }

    /** Draws [items] as they are at [now]. True while the pen, or anything it left, is still moving. */
    fun draw(canvas: Canvas, items: List<DrawableItem>, ww: Int, wh: Int, w: Int, h: Int, now: Long, animate: Boolean): Boolean {
        if (last !== items) {
            take(items, ww, wh, w.toFloat(), h.toFloat(), now, animate)
            last = items
        }
        dry(w, h, now, animate)
        if (dried > 0) sheet?.let { canvas.drawBitmap(it, 0f, 0f, null) }
        var moving = false
        val each = shapes.listIterator(dried)
        while (each.hasNext()) {
            val shape = each.next()
            val left = if (shape.removed == 0L) 0f else SkydiveLook.ramp(now, shape.removed, SkydiveLook.LEAVE_MS)
            if (left >= 1f || !animate && shape.removed != 0L) {
                each.remove()
                continue
            }
            val age = if (animate) now - shape.start else Long.MAX_VALUE / 2
            if (shape.removed != 0L || age < shape.ms + SETTLE_MS) moving = true
            // A pointer trail is let go from where it began.
            val ends = (shape.item as? DrawableItem.Polyline)?.expiresAtMs
            val tail = if (ends == null || !animate) 0f else SkydiveLook.ramp(now, ends - TAIL_MS, TAIL_MS)
            if (tail > 0f) moving = true
            if (age >= 0) draw(canvas, shape, age, 1f - left, SkydiveLook.hand(tail))
        }
        return moving
    }

    private fun take(items: List<DrawableItem>, ww: Int, wh: Int, w: Float, h: Float, now: Long, animate: Boolean) {
        val before = IdentityHashMap<DrawableItem, Shape>()
        for (shape in shapes) before[shape.item] = shape
        val dry = shapes.take(dried)
        var writing = shapes.count { it.start + it.ms > now }
        // One hand: a shape waits for the one before it, though never so long that the page lags the voice.
        var free = shapes.filter { it.removed == 0L }.maxOfOrNull { it.start + it.ms } ?: 0L
        shapes.clear()
        for (item in items) {
            if (item is DrawableItem.Label) continue
            val shape = before.remove(item) ?: shape(item, ww, wh, w, h).also {
                // A whole picture at once isn't watched stroke by stroke: past a point it is simply there.
                it.start = if (settleNext && item is DrawableItem.Polyline || ++writing > WRITING) now - it.ms - SETTLE_MS
                else (free - HANDOVER_MS).coerceIn(now, now + QUEUE_MS)
                free = it.start + it.ms
            }
            shapes += shape
        }
        settleNext = false
        marks = shapes.takeLast(MARKS).filter { it.brush != Brush.LASER }.map { SkydiveMark(it.box, it.start + it.ms, it.frame, it.ends) }
        lift(dry.filter { before.containsKey(it.item) })
        if (!animate) return
        val replaced = HashSet<String>()
        if (before.isNotEmpty()) items.mapNotNullTo(replaced) { it.id }
        for (old in before.values.take(LEAVING)) {
            if (old.item.id in replaced) continue
            if (old.removed == 0L) old.removed = now
            shapes += old
        }
    }

    /** Puts what has dried since into the picture, a batch at a time: each time it is sent to the GPU anew. */
    private fun dry(w: Int, h: Int, now: Long, animate: Boolean) {
        var to = dried
        while (to < shapes.size) {
            val shape = shapes[to]
            if (shape.removed != 0L || shape.brush == Brush.LASER || animate && now - shape.start < shape.ms + 2 * SETTLE_MS) break
            to++
        }
        if (to - dried < BATCH || w <= 0 || h <= 0) return
        val page = Canvas(sheet ?: Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).also { sheet = it })
        for (i in dried until to) draw(page, shapes[i], DRY, 1f, 0f)
        dried = to
    }

    /** Takes [gone] out of the picture: clears where each was and draws again what else is there. */
    private fun lift(gone: List<Shape>) {
        if (gone.isEmpty()) return
        val picture = sheet ?: return
        dried -= gone.size
        if (gone.size > LEAVING) {
            picture.eraseColor(Color.TRANSPARENT)
            dried = 0
            return
        }
        val page = Canvas(picture)
        for (old in gone) {
            val hole = old.reach()
            val save = page.save()
            page.clipRect(hole.left, hole.top, hole.right, hole.bottom)
            page.drawColor(Color.TRANSPARENT, PorterDuff.Mode.CLEAR)
            for (i in 0 until dried) if (shapes[i].reach().overlapArea(hole) > 0f) draw(page, shapes[i], DRY, 1f, 0f)
            page.restoreToCount(save)
        }
    }

    /** Everything it covers, its arrow head, ink and number included. */
    private fun Shape.reach(): PlacementBox {
        val out = 5f * width + 4f * dp
        val all = box.shrink(-out)
        if (badge == null) return all
        return PlacementBox(min(all.left, badgeX - 90f * dp), min(all.top, badgeY - 30f * dp), max(all.right, badgeX + 90f * dp), max(all.bottom, badgeY + 40f * dp))
    }

    private fun draw(canvas: Canvas, shape: Shape, age: Long, alpha: Float, tail: Float) {
        val ms = shape.ms
        val drawn = if (ms == 0L) SkydiveLook.out(age / 160f) else min(1f, age / ms.toFloat())
        if (!shape.body.isEmpty) {
            fill.color = SkydiveLook.fade(shape.wash, alpha * drawn)
            canvas.drawPath(shape.body, fill)
        }
        if (shape.strokes.isEmpty() && shape.settled == null) return
        val rest = SkydiveLook.out((age - ms).toFloat() / SETTLE_MS)
        val path = shape.settled ?: trace.apply {
            rewind()
            var left = age
            for (pen in shape.strokes) {
                if (left <= 0) break
                val to = pen.reach(left.toFloat() / pen.ms)
                if (shape.brush == Brush.PEN || shape.brush == Brush.LASER) {
                    pen.trace(this, pen.length * tail, to, 1.16f - 0.16f * rest)
                } else {
                    pen.segment(this, to)
                }
                left -= pen.ms
            }
            if (age >= ms + SETTLE_MS && shape.brush != Brush.LASER) {
                shape.settled = Path(this)
                if (!shape.arrow) shape.strokes.clear()
            }
        }
        when (shape.brush) {
            Brush.PEN, Brush.LASER -> {
                fill.color = SkydiveLook.fade(shape.color, alpha)
                canvas.drawPath(path, fill)
            }
            Brush.HIGHLIGHTER -> {
                // Flat ink with a chisel end: wide enough to hold a line of text and never hide it.
                line.color = SkydiveLook.fade(shape.color, alpha * 0.34f)
                line.strokeWidth = shape.width
                line.strokeCap = Paint.Cap.BUTT
                canvas.drawPath(path, line)
            }
            Brush.DASHED -> {
                line.color = SkydiveLook.fade(shape.color, alpha)
                line.strokeWidth = shape.width
                line.strokeCap = Paint.Cap.ROUND
                line.pathEffect = dashes
                canvas.drawPath(path, line)
                line.pathEffect = null
            }
        }
        val after = age - ms
        if (shape.arrow && after > 0) arrowHead(canvas, shape, SkydiveLook.out(after / 180f), alpha)
        shape.badge?.let { if (after > 0) badge(canvas, shape, it, SkydiveLook.out(after / 220f) * alpha) }
    }

    /** Two flicks of the pen from the tip, once the line has got there. */
    private fun arrowHead(canvas: Canvas, shape: Shape, t: Float, alpha: Float) {
        val pen = shape.strokes.last()
        pen.point(pen.length, tip)
        val size = min(shape.width * 4.4f, pen.length * 0.4f) * t
        val angle = atan2(tip[3], tip[2])
        trace.rewind()
        for (side in WINGS) {
            val a = angle + side
            if (side < 0) trace.moveTo(tip[0] + cos(a) * size, tip[1] + sin(a) * size) else {
                trace.lineTo(tip[0], tip[1])
                trace.lineTo(tip[0] + cos(a) * size, tip[1] + sin(a) * size)
            }
        }
        line.color = SkydiveLook.fade(shape.color, alpha)
        line.strokeWidth = shape.width
        line.strokeCap = Paint.Cap.ROUND
        canvas.drawPath(trace, line)
    }

    private fun badge(canvas: Canvas, shape: Shape, label: String, alpha: Float) {
        val metrics = text.fontMetrics
        val halfW = text.measureText(label) / 2f + 9f * dp
        val halfH = (metrics.descent - metrics.ascent) / 2f + 4f * dp
        val save = canvas.save()
        val scale = 0.9f + 0.1f * alpha
        canvas.scale(scale, scale, shape.badgeX, shape.badgeY)
        material.draw(canvas, shape.badgeX - halfW, shape.badgeY - halfH, shape.badgeX + halfW, shape.badgeY + halfH, halfH, alpha)
        text.color = SkydiveLook.fade(SkydiveLook.INK, alpha)
        canvas.drawText(label, shape.badgeX, shape.badgeY - (metrics.ascent + metrics.descent) / 2f, text)
        canvas.restoreToCount(save)
    }

    private fun shape(item: DrawableItem, ww: Int, wh: Int, w: Float, h: Float): Shape = Shape(item).apply {
        fun at(p: SkydivePoint, norm: Boolean) = SkydiveAnnotationStore.mapToView(p, norm, ww, wh, w, h)
        fun radius(r: Double, norm: Boolean) =
            SkydiveAnnotationStore.mapRadiusToView(r, norm, ww, wh, w, h).coerceAtLeast(6 * dp)
        fun pen(path: Path, taperIn: Boolean = true, taperOut: Boolean = true) {
            strokes += PenStroke(path, width, dp, taperIn, taperOut)
        }
        when (item) {
            is DrawableItem.Rect -> {
                val (x, y) = at(item.origin, item.normalizedOrigin)
                val rw = item.width.toFloat() * if (item.normalizedSize) w else w / ww
                val rh = item.height.toFloat() * if (item.normalizedSize) h else h / wh
                ink(item.strokeColor, item.strokeWidth)
                // The line goes round the thing, not over its edge.
                val out = if (item.strokeColor == null) 0f else 3f * dp
                val path = PenStroke.box(x - out, y - out, x + rw + out, y + rh + out, dp)
                item.fillColor?.let {
                    val round = min(min(rw, rh) * 0.26f, 18f * dp)
                    body.addRoundRect(x - out, y - out, x + rw + out, y + rh + out, round, round, Path.Direction.CW)
                    wash = wash(it)
                }
                if (item.strokeColor != null) pen(path)
                box = PlacementBox(x - out, y - out, x + rw + out, y + rh + out)
            }
            is DrawableItem.Circle -> {
                val (x, y) = at(item.center, item.normalizedCenter)
                val r = radius(item.radius, item.normalizedRadius)
                ink(item.strokeColor, item.strokeWidth)
                item.fillColor?.let {
                    body.addCircle(x, y, r, Path.Direction.CW)
                    wash = wash(it)
                }
                if (item.strokeColor != null) pen(PenStroke.loop(x, y, r, dp))
                box = PlacementBox(x - r, y - r, x + r, y + r)
            }
            is DrawableItem.Arc -> {
                val (x, y) = at(item.center, item.normalizedCenter)
                val r = radius(item.radius, item.normalizedRadius)
                ink(item.strokeColor, item.strokeWidth)
                val path = Path().apply { addArc(x - r, y - r, x + r, y + r, item.startDegrees, item.sweepDegrees) }
                pen(path)
                box = bounds(path)
            }
            is DrawableItem.Angle -> angle(this, item, ::at, ::radius, w, h)
            is DrawableItem.Polyline -> {
                val sx = if (item.normalized) w else w / ww
                val sy = if (item.normalized) h else h / wh
                val xs = FloatArray(item.points.size) { item.points[it].x.toFloat() * sx }
                val ys = FloatArray(item.points.size) { item.points[it].y.toFloat() * sy }
                ink(item.color, item.strokeWidth)
                arrow = item.arrowEnd
                when (item.tool) {
                    "pen2" -> {
                        brush = Brush.HIGHLIGHTER
                        width = max(dp * item.strokeWidth * 2.2f, 15f * dp)
                    }
                    "pen3" -> brush = Brush.DASHED
                    "laser" -> brush = Brush.LASER
                }
                val path = if (item.tool == "line") bow(xs, ys) else PenStroke.through(xs, ys)
                if (xs.size == 1 || hypot(xs.max() - xs.min(), ys.max() - ys.min()) < 2f * dp) {
                    arrow = false
                    body.addCircle(xs[0], ys[0], max(width * 0.9f, 2.5f * dp), Path.Direction.CW)
                    wash = color
                } else {
                    pen(path, taperOut = !arrow)
                }
                box = PlacementBox(xs.min() - width, ys.min() - width, xs.max() + width, ys.max() + width)
                // A loop round something, a highlight over it and a line under it all single it out.
                val gap = hypot(xs.last() - xs.first(), ys.last() - ys.first())
                val span = hypot(box.width, box.height)
                frame = brush == Brush.HIGHLIGHTER || gap < span * 0.3f || !arrow && min(box.width, box.height) < 24f * dp
                if (!frame) ends = listOf(end(xs.first() - xs.last(), ys.first() - ys.last(), xs.first(), ys.first()), end(xs.last() - xs.first(), ys.last() - ys.first(), xs.last(), ys.last()))
            }
            is DrawableItem.Label -> error("Callouts draw themselves")
        }
        ms = strokes.sumOf { it.ms }
    }

    private fun Shape.ink(stroke: Int?, wide: Float) {
        color = SkydiveLook.tone(stroke ?: SkydiveAnnotationStore.DEFAULT_COLOR_ARGB, theme)
        width = dp * (wide * 0.64f).coerceIn(1.8f, 10f)
    }

    /** Fills keep the shade they were asked for; only what shouts is calmed. */
    private fun wash(color: Int): Int =
        if (ColorUtils.calculateLuminance(color or (0xFF shl 24)).let { it < 0.02 || it > 0.9 }) color else SkydiveLook.tone(color, theme)

    /** A pointing arrow bends a little; a line along the page, such as an underline, stays true. */
    private fun bow(xs: FloatArray, ys: FloatArray): Path {
        val dx = xs[1] - xs[0]
        val dy = ys[1] - ys[0]
        val length = hypot(dx, dy)
        val slant = min(abs(dx), abs(dy)) / max(length, 1f)
        val bend = if (slant < 0.2f) 0f else min(length * 0.1f, 18f * dp)
        val side = if (dx >= 0) 1f else -1f
        return Path().apply {
            moveTo(xs[0], ys[0])
            quadTo((xs[0] + xs[1]) / 2f + dy / max(length, 1f) * bend * side, (ys[0] + ys[1]) / 2f - dx / max(length, 1f) * bend * side, xs[1], ys[1])
        }
    }

    private fun angle(
        shape: Shape,
        item: DrawableItem.Angle,
        at: (SkydivePoint, Boolean) -> Pair<Float, Float>,
        radius: (Double, Boolean) -> Float,
        w: Float,
        h: Float,
    ) {
        val (vx, vy) = at(item.vertex, item.normalizedVertex)
        val from = item.from?.let { at(it, item.normalizedRays) }
        val to = item.to?.let { at(it, item.normalizedRays) }
        shape.ink(item.strokeColor, item.strokeWidth)
        val start: Float
        val sweep: Float
        val r: Float
        val rays: Pair<Pair<Float, Float>, Pair<Float, Float>>
        if (from != null && to != null) {
            start = degrees(from.second - vy, from.first - vx)
            var turn = (degrees(to.second - vy, to.first - vx) - start) % 360f
            if (turn > 180f) turn -= 360f
            if (turn < -180f) turn += 360f
            sweep = if (turn == 0f) 45f else turn
            val reach = min(hypot(from.first - vx, from.second - vy), hypot(to.first - vx, to.second - vy))
            r = item.radius?.let { radius(it, item.normalizedRadius) } ?: (reach * 0.42f).coerceIn(18f * dp, 72f * dp)
            rays = from to to
        } else {
            start = item.startDegrees
            sweep = item.sweepDegrees
            r = item.radius?.let { radius(it, item.normalizedRadius) } ?: (38f * dp)
            rays = ray(vx, vy, start, r * 1.55f) to ray(vx, vy, start + sweep, r * 1.55f)
        }
        val sides = Path().apply {
            moveTo(rays.first.first, rays.first.second)
            lineTo(vx, vy)
            lineTo(rays.second.first, rays.second.second)
        }
        shape.strokes += PenStroke(sides, shape.width, dp)
        shape.strokes += PenStroke(Path().apply { addArc(vx - r, vy - r, vx + r, vy + r, start, sweep) }, shape.width * 0.8f, dp)
        shape.box = bounds(sides)
        if (!item.label.isNullOrBlank()) {
            val (bx, by) = ray(vx, vy, start + sweep / 2f, r + 22f * dp)
            shape.badge = item.label
            shape.badgeX = inside(bx, 28f * dp, w - 28f * dp)
            shape.badgeY = inside(by, 24f * dp, h - 24f * dp)
        }
    }

    private fun end(dx: Float, dy: Float, x: Float, y: Float): SkydiveMark.End {
        val length = hypot(dx, dy)
        return SkydiveMark.End(x, y, dx / length, dy / length)
    }

    private fun ray(x: Float, y: Float, degrees: Float, length: Float): Pair<Float, Float> {
        val a = degrees * PI.toFloat() / 180f
        return x + cos(a) * length to y + sin(a) * length
    }

    private fun degrees(dy: Float, dx: Float): Float = atan2(dy, dx) * 180f / PI.toFloat()

    private fun bounds(path: Path): PlacementBox {
        val b = RectF()
        @Suppress("DEPRECATION")
        path.computeBounds(b, true)
        return PlacementBox(b.left, b.top, b.right, b.bottom)
    }

    companion object {
        /** How long a pointer trail takes to let go. */
        const val TAIL_MS = 460L
        private const val SETTLE_MS = 200L
        private const val QUEUE_MS = 480L

        /** The pen is already on its way to the next shape while it finishes this one. */
        private const val HANDOVER_MS = 60L

        /** An age past every movement. */
        private const val DRY = Long.MAX_VALUE / 2
        private const val BATCH = 24

        /** As many as are watched being written, or going, at once. */
        private const val WRITING = 40
        private const val LEAVING = 80
        private const val MARKS = 48
        private val WINGS = floatArrayOf(-2.6f, 2.6f)
    }
}
