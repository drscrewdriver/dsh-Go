package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PathMeasure
import androidx.core.graphics.ColorUtils
import io.github.ccch1mneyyy.dsh_app.phone.skydive.SkydiveAnnotationStore.DrawableItem.Label
import io.github.ccch1mneyyy.dsh_app.phone.skydive.SkydiveLabelArea.Side
import java.util.Locale
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/** An axis-aligned box in view pixels. */
internal data class PlacementBox(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float,
) {
    val width get() = right - left
    val height get() = bottom - top
    val centerX get() = (left + right) * 0.5f
    val centerY get() = (top + bottom) * 0.5f

    fun overlapArea(other: PlacementBox, clearance: Float = 0f): Float {
        val ox = min(right + clearance, other.right) - max(left - clearance, other.left)
        if (ox <= 0f) return 0f
        val oy = min(bottom + clearance, other.bottom) - max(top - clearance, other.top)
        if (oy <= 0f) return 0f
        return ox * oy
    }

    fun contains(x: Float, y: Float, pad: Float = 0f): Boolean =
        x in (left - pad)..(right + pad) && y in (top - pad)..(bottom + pad)

    fun shrink(by: Float) = PlacementBox(left + by, top + by, right - by, bottom - by)
}

internal enum class CalloutTypography { DEFAULT, TITLE, MONO, CAPTION }

internal fun classifyCalloutTypography(rawStyle: String?): CalloutTypography {
    val s = rawStyle?.trim()?.lowercase(Locale.ROOT).orEmpty()
    if (s.isEmpty()) return CalloutTypography.DEFAULT
    return when {
        s.contains("title") || s.contains("head") || s.contains("large") || s == "h1" || s == "h2" ->
            CalloutTypography.TITLE
        s.contains("mono") || s.contains("code") || s.contains("pre") ->
            CalloutTypography.MONO
        s.contains("caption") || s.contains("foot") || s.contains("small") || s.contains("sub") ->
            CalloutTypography.CAPTION
        else -> CalloutTypography.DEFAULT
    }
}

/**
 * [x] kept between [from] and [to]. When there is no room between them the two only differ by how
 * they were rounded, either way round, which [coerceIn] answers with an exception.
 */
internal fun inside(x: Float, from: Float, to: Float): Float = if (from < to) x.coerceIn(from, to) else (from + to) / 2f

/** The part of the screen text may stand on. */
internal data class SkydiveLabelArea(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float,
) {
    val width get() = right - left
    val height get() = bottom - top
    val centerX get() = (left + right) * 0.5f

    /** Which side of what it points at a callout is on. */
    enum class Side { ABOVE, BELOW, RIGHT, LEFT }

    data class Seat(val box: PlacementBox, val side: Side)

    /** A box of [w] by [h] centred on the point it was given, moved only as far as the screen's edge asks. */
    fun centred(x: Float, y: Float, w: Float, h: Float): PlacementBox {
        val l = (x - w / 2f).coerceIn(left, max(left, right - w))
        val t = (y - h / 2f).coerceIn(top, max(top, bottom - h))
        return PlacementBox(l, t, l + w, t + h)
    }

    /**
     * A seat of [w] by [h] outside [target], lined up with [x], clear of everything [taken]. Above
     * first, then below, then beside; when all of those are occupied it moves further out. [keep]
     * is the side it is on already, which it leaves only for a real reason.
     */
    fun seat(
        target: PlacementBox,
        x: Float,
        w: Float,
        h: Float,
        gap: Float,
        taken: List<PlacementBox>,
        clearance: Float,
        keep: Side? = null,
    ): Seat {
        var best = Seat(PlacementBox(left, top, left + w, top + h), Side.ABOVE)
        var least = Float.MAX_VALUE
        fun offer(l: Float, t: Float, side: Side, rank: Int) {
            val cl = l.coerceIn(left, max(left, right - w))
            val ct = t.coerceIn(top, max(top, bottom - h))
            val box = PlacementBox(cl, ct, cl + w, ct + h)
            val hidden = box.overlapArea(target, gap * 0.4f) * 6f + taken.sumOf { box.overlapArea(it, clearance).toDouble() }.toFloat()
            val away = hypot(
                max(0f, max(target.left - box.right, box.left - target.right)),
                max(0f, max(target.top - box.bottom, box.top - target.bottom)),
            )
            val cost = hidden * 100f + away + abs(box.centerX - x) * 0.3f + rank * 2f * clearance - if (side == keep) 7f * clearance else 0f
            if (cost < least) {
                least = cost
                best = Seat(box, side)
            }
        }
        offer(x - w / 2f, target.top - gap - h, Side.ABOVE, 0)
        offer(x - w / 2f, target.bottom + gap, Side.BELOW, 1)
        offer(target.right + gap, target.centerY - h / 2f, Side.RIGHT, 2)
        offer(target.left - gap - w, target.centerY - h / 2f, Side.LEFT, 2)
        for (box in taken) {
            for (l in floatArrayOf(x - w / 2f, box.left, box.right + clearance, box.left - clearance - w)) {
                val above = box.top - clearance - h
                val below = box.bottom + clearance
                offer(l, above, if (above + h <= target.centerY) Side.ABOVE else Side.BELOW, 3)
                offer(l, below, if (below >= target.centerY) Side.BELOW else Side.ABOVE, 3)
                offer(l, box.top, if (box.top >= target.centerY) Side.BELOW else Side.ABOVE, 3)
            }
        }
        return best
    }
}

/**
 * Everything Skydive writes at a place of its choosing. Text put down on an open part of the page
 * stays right there, centred on the point it was given. Text put on something Skydive has drawn or
 * is touching is about that thing, so it stands just beside it, tied to it by a short pin.
 */
internal class SkydiveCallouts(
    private val dp: Float,
    private val theme: Int,
    private val type: SpeechType,
    private val lift: (Label, SpeechStyle, Long) -> Lifted?,
) {
    /** A bubble that was already saying a label somewhere else, and where its top left was. */
    class Lifted(val bubble: SpeechBubble, val left: Float, val top: Float)

    /** What a note is about, the side of it the note was put on, and what else must stay in sight. */
    private class Tie(
        val box: PlacementBox,
        val side: Side?,
        val readyAt: Long,
        val line: List<PlacementBox> = emptyList(),
    ) {
        /** An arrow does its own pointing. */
        val pinned get() = line.isEmpty()
    }

    private class Note(var item: Label, var bubble: SpeechBubble) {
        var tie: Tie? = null
        var openAt = 0L
        var box: PlacementBox? = null
        var side = Side.ABOVE

        /** The point the bubble grows from, and how much of it lies left of and above that point. */
        val x = SpringValue(spec = SpringSpec.CRITICALLY_DAMPED, positionEpsilon = 0.4f, velocityEpsilon = 2f)
        val y = SpringValue(spec = SpringSpec.CRITICALLY_DAMPED, positionEpsilon = 0.4f, velocityEpsilon = 2f)
        val before = SpringValue(spec = SpringSpec.CRITICALLY_DAMPED, positionEpsilon = 0.002f, velocityEpsilon = 0.01f)
        val above = SpringValue(spec = SpringSpec.CRITICALLY_DAMPED, positionEpsilon = 0.002f, velocityEpsilon = 0.01f)
        val springs = listOf(x, y, before, above)
        var placed = false
        var atX = 0f
        var atY = 0f
        var pin = 0f
        var here = true

        fun same(other: Label) = other.commandId != null && other.commandId == item.commandId ||
            other.id != null && other.id == item.id || other.at == item.at
    }

    private val material = SkydiveSurface(dp)
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeWidth = 1.75f * dp
    }
    private val wire = Path()
    private val drawn = Path()
    private val measure = PathMeasure()
    private val notes = ArrayList<Note>()
    private var about = emptyList<SkydiveMark>()
    private var last = 0L
    var area = SkydiveLabelArea(0f, 0f, 0f, 0f)

    /** Where notes are, or are about to be. */
    val boxes: List<PlacementBox> get() = notes.mapNotNull { if (it.here) it.box else null }

    fun has(commandId: String?): Boolean = commandId != null && notes.any { it.here && it.item.commandId == commandId }

    fun reset() = notes.clear()

    /**
     * Draws [labels], newest last, with [at] saying where in the view each one was put and [sizeOf]
     * how big it was asked to be. A label no longer among them folds away. True while anything moves.
     */
    fun draw(
        canvas: Canvas,
        labels: List<Label>,
        at: (Label) -> Pair<Float, Float>,
        sizeOf: (Label) -> Pair<Float, Float>?,
        marks: List<SkydiveMark>,
        touched: List<PlacementBox>,
        now: Long,
        animate: Boolean,
    ): Boolean {
        if (area.width <= 40f * dp || area.height <= 24f * dp) return false
        val dt = (now - last).coerceIn(0L, 50L) / 1000f
        last = now
        val drew = marks != about
        about = marks
        for (note in notes) note.here = false
        for (label in labels) {
            var note = notes.firstOrNull { it.same(label) }
            if (note == null) {
                note = open(label, at(label), sizeOf(label), marks, touched, now)
                notes += note
            } else if (label !== note.item) {
                change(note, label, at(label), sizeOf(label), marks, touched, now)
            } else if (drew && note.tie == null) {
                // Written first and framed afterwards: it was about the frame all along.
                note.tie = tie(note, marks, emptyList())
            }
            note.here = true
            if (now >= note.openAt || !animate) note.bubble.say(speaker(label), label.text, label.streaming, now)
        }
        for (note in notes.asReversed()) if (note.here && note.bubble.speech.text.isNotEmpty()) place(note, marks, animate)

        var moving = false
        val each = notes.iterator()
        while (each.hasNext()) {
            val note = each.next()
            if (step(note, dt, now, animate)) moving = true
            if (!note.here && note.bubble.shown == 0f && note.pin == 0f) each.remove() else draw(canvas, note, now)
        }
        return moving
    }

    private fun speaker(label: Label): String? = label.id ?: label.commandId

    private fun open(
        label: Label,
        at: Pair<Float, Float>,
        asked: Pair<Float, Float>?,
        marks: List<SkydiveMark>,
        touched: List<PlacementBox>,
        now: Long,
    ): Note {
        val style = style(label, asked)
        val lifted = lift(label, style, now)
        val note = Note(label, lifted?.bubble ?: SpeechBubble(dp, style, type))
        paint(note, label)
        note.atX = at.first
        note.atY = at.second
        note.tie = tie(note, marks, touched)
        note.openAt = now
        if (lifted != null) {
            // Off it goes from where it was being said, still talking.
            note.placed = true
            note.x.snapTo(lifted.left)
            note.y.snapTo(lifted.top)
        } else note.tie?.let {
            // The pen finishes before the note speaks about what it drew, and the pin leads the bubble.
            note.openAt = max(now + if (it.pinned) PIN_MS / 2 else 0L, it.readyAt)
        }
        return note
    }

    private fun change(
        note: Note,
        label: Label,
        at: Pair<Float, Float>,
        asked: Pair<Float, Float>?,
        marks: List<SkydiveMark>,
        touched: List<PlacementBox>,
        now: Long,
    ) {
        note.item = label
        val style = style(label, asked)
        if (label.isPlatter && note.bubble.style != style || note.bubble.style.kind != style.kind) {
            note.bubble = SpeechBubble(dp, style, type).also { it.carryOn(note.bubble, null, now) }
        }
        paint(note, label)
        if (at.first == note.atX && at.second == note.atY) return
        note.atX = at.first
        note.atY = at.second
        note.tie = tie(note, marks, touched)
    }

    private fun style(label: Label, asked: Pair<Float, Float>?): SpeechStyle {
        val kind = classifyCalloutTypography(label.textStyle)
        if (!label.isPlatter) return type.line(kind, min(area.width, 268f * dp), 4)
        val most = min(area.width, 336f * dp)
        return type.card(kind, most, asked?.let { (w, h) -> w.coerceIn(min(110f * dp, most), area.width) to min(h, area.height * 0.56f) })
    }

    private fun paint(note: Note, label: Label) {
        // On a tinted card the words stay plain; the tint already says it.
        val color = label.accentColor.takeIf { it != SkydiveAnnotationStore.DEFAULT_COLOR_ARGB && it != label.fillColor }
        note.bubble.tone = color?.let { SkydiveLook.tone(it, theme) }
        note.bubble.surface = label.fillColor?.let {
            ColorUtils.blendARGB(SkydiveLook.SURFACE, SkydiveLook.tone(it, theme), 0.26f)
        } ?: SkydiveLook.SURFACE
    }

    /** What a note put at this point is about, if it is about anything. */
    private fun tie(note: Note, marks: List<SkydiveMark>, touched: List<PlacementBox>): Tie? {
        if (note.item.written) return null
        val x = note.atX
        val y = note.atY
        for (mark in marks) for (end in mark.ends) {
            // At the end of an arrow the arrow does the pointing; the words just stand clear of it.
            if (hypot(x - end.x, y - end.y) > 36f * dp) continue
            val r = 4f * dp
            val side = if (abs(end.outX) > abs(end.outY)) { if (end.outX > 0) Side.RIGHT else Side.LEFT } else if (end.outY > 0) Side.BELOW else Side.ABOVE
            val far = mark.ends.first { it !== end }
            val line = List(12) { i ->
                val px = end.x + (far.x - end.x) * i / 11f
                val py = end.y + (far.y - end.y) * i / 11f
                PlacementBox(px - r, py - r, px + r, py + r)
            }
            return Tie(line.first(), side, mark.readyAt, line)
        }
        val frame = marks
            .filter { it.frame && it.box.height < area.height * 0.6f && it.box.contains(x, y, 24f * dp) }
            .minByOrNull { it.box.width * it.box.height }
        val box = frame?.box ?: touched.firstOrNull { it.contains(x, y, 14f * dp) }?.shrink(10f * dp) ?: return null
        val side = when {
            y > box.bottom -> Side.BELOW
            y < box.top -> Side.ABOVE
            x > box.right -> Side.RIGHT
            x < box.left -> Side.LEFT
            else -> null
        }
        return Tie(box, side, frame?.readyAt ?: 0L)
    }

    private fun place(note: Note, marks: List<SkydiveMark>, animate: Boolean) {
        val w = note.bubble.fullWidth
        val h = note.bubble.fullHeight
        val tie = note.tie
        val box: PlacementBox
        if (tie == null) {
            box = area.centred(note.atX, note.atY, w, h)
            aim(note, box, within(note.atX, box.left, box.width), within(note.atY, box.top, box.height))
        } else {
            val taken = notes.mapNotNull { if (it !== note && it.here) it.box else null } +
                marks.map { it.box }.filter { it.overlapArea(tie.box) == 0f } + tie.line
            val x = inside(note.atX, tie.box.left, tie.box.right)
            val seat = area.seat(tie.box, x, w, h, 11f * dp, taken, 8f * dp, if (note.box == null) tie.side else note.side)
            box = seat.box
            note.side = seat.side
            aim(
                note, box,
                when (seat.side) {
                    Side.RIGHT -> 0f
                    Side.LEFT -> 1f
                    else -> within(x, box.left, box.width)
                },
                when (seat.side) {
                    Side.BELOW -> 0f
                    Side.ABOVE -> 1f
                    else -> 0.5f
                },
            )
        }
        note.box = box
        if (!note.placed || !animate) note.springs.forEach { it.snapTo(it.target) }
        note.placed = true
    }

    private fun aim(note: Note, box: PlacementBox, before: Float, above: Float) {
        note.before.setTarget(before)
        note.above.setTarget(above)
        note.x.setTarget(box.left + box.width * before)
        note.y.setTarget(box.top + box.height * above)
    }

    private fun within(at: Float, from: Float, size: Float) = ((at - from) / size).coerceIn(0f, 1f)

    private fun step(note: Note, dt: Float, now: Long, animate: Boolean): Boolean {
        val gliding = note.springs.count { it.step(dt) } > 0
        val pinned = note.here && note.tie?.pinned == true && now >= note.openAt - PIN_MS / 2
        val pace = if (animate) dt * 1000f / PIN_MS else 1f
        // On the way out the bubble folds first and the pin follows it home.
        if (pinned) note.pin = min(1f, note.pin + pace) else if (note.here || note.bubble.shown < 0.4f) note.pin = max(0f, note.pin - pace * 1.6f)
        val talking = note.bubble.speech.text.isNotEmpty() && note.bubble.step(now, animate, leaving = !note.here)
        return gliding || talking || pinned && note.pin < 1f || now < note.openAt || !note.here
    }

    private fun draw(canvas: Canvas, note: Note, now: Long) {
        val bubble = note.bubble
        val w = bubble.width
        val h = bubble.height
        val left = note.x.value - w * note.before.value
        val top = note.y.value - h * note.above.value
        val inset = min(18f * dp, w / 2f)
        val keep = if (note.before.value in 0.01f..0.99f) inset else 0f
        val rootX = if (note.tie == null) left + w / 2f else inside(note.x.value, left + keep, left + w - keep)
        if (note.pin > 0f) note.tie?.let { pin(canvas, note, it, rootX, note.y.value) }
        if (note.placed && bubble.speech.text.isNotEmpty()) {
            bubble.draw(canvas, material, left, top, rootX, if (note.tie == null) top + h / 2f else note.y.value, now)
        }
    }

    private fun pin(canvas: Canvas, note: Note, tie: Tie, toX: Float, toY: Float) {
        val box = tie.box
        val color = SkydiveLook.tone(note.item.accentColor, theme)
        // Before it speaks the pin already points the way the bubble is most likely to open.
        val side = if (note.placed) note.side else tie.side ?: if (box.top - area.top > 80f * dp) Side.ABOVE else Side.BELOW
        val round = min(18f * dp, box.width / 2f)
        val x = if (note.placed) toX else note.atX
        val fromX = when (side) {
            Side.RIGHT -> box.right
            Side.LEFT -> box.left
            else -> inside(x, box.left + round, box.right - round)
        }
        val fromY = when (side) {
            Side.ABOVE -> box.top
            Side.BELOW -> box.bottom
            else -> box.centerY
        }
        val out = 11f * dp
        val endX = if (note.placed) toX else fromX + if (side == Side.RIGHT) out else if (side == Side.LEFT) -out else 0f
        val endY = if (note.placed) toY else fromY + if (side == Side.BELOW) out else if (side == Side.ABOVE) -out else 0f
        wire.rewind()
        wire.moveTo(fromX, fromY)
        if (side == Side.RIGHT || side == Side.LEFT) wire.quadTo((fromX + endX) / 2f, fromY, endX, endY)
        else wire.quadTo(fromX, (fromY + endY) / 2f, endX, endY)
        measure.setPath(wire, false)
        drawn.rewind()
        measure.getSegment(0f, measure.length * SkydiveLook.out(note.pin), drawn, true)
        val alpha = min(1f, note.pin * 3f)
        line.color = SkydiveLook.fade(color, alpha)
        canvas.drawPath(drawn, line)
        fill.color = SkydiveLook.fade(color, alpha)
        canvas.drawCircle(fromX, fromY, 2.75f * dp * SkydiveLook.out(note.pin * 1.6f), fill)
    }

    private companion object {
        const val PIN_MS = 200L
    }
}
