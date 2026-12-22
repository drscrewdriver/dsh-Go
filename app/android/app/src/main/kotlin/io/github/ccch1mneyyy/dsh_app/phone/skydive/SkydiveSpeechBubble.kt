package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.text.TextPaint
import android.util.TypedValue
import androidx.core.graphics.ColorUtils
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/** How a bubble is set: its lettering, the width of a line and how many it shows at once. */
internal data class SpeechStyle(
    val kind: CalloutTypography,
    val room: Float,
    val maxLines: Int,
    val padH: Float,
    val padV: Float,
    val minWidth: Float = 0f,
    val minHeight: Float = 0f,
)

/** The lettering every bubble shares, wherever on the screen it is. */
internal class SpeechType(context: Context) {
    private val metrics = context.resources.displayMetrics
    private val dp = metrics.density
    private val paints = CalloutTypography.entries.associateWith { kind ->
        TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (kind == CalloutTypography.CAPTION) SkydiveLook.fade(SkydiveLook.INK, 0.82f) else SkydiveLook.INK
            typeface = when (kind) {
                CalloutTypography.TITLE -> Typeface.create("sans-serif", Typeface.BOLD)
                CalloutTypography.MONO -> Typeface.MONOSPACE
                CalloutTypography.CAPTION -> Typeface.create("sans-serif", Typeface.NORMAL)
                CalloutTypography.DEFAULT -> Typeface.create("sans-serif-medium", Typeface.NORMAL)
            }
            val sp = when (kind) {
                CalloutTypography.TITLE -> 18f
                CalloutTypography.MONO -> 14f
                CalloutTypography.CAPTION -> 13f
                CalloutTypography.DEFAULT -> 15.5f
            }
            textSize = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, metrics)
        }
    }

    fun paint(kind: CalloutTypography): TextPaint = paints.getValue(kind)

    /** A line of speech at most [width] wide. */
    fun line(kind: CalloutTypography, width: Float, maxLines: Int) =
        SpeechStyle(kind, width - 34f * dp, maxLines, 17f * dp, 10f * dp)

    /** A card of at least the size it was asked to be, or up to [width] wide when it wasn't. */
    fun card(kind: CalloutTypography, width: Float, asked: Pair<Float, Float>?) =
        SpeechStyle(kind, (asked?.first ?: width) - 36f * dp, 8, 18f * dp, 13f * dp, asked?.first ?: 0f, asked?.second ?: 0f)
}

/**
 * One bubble of running speech: the caption at the bottom and everything written elsewhere on the
 * screen are this. The bubble makes room ahead of the reading head and the head never enters room
 * that isn't there yet, so no frame shows half a character; words already out never change lines.
 */
internal class SpeechBubble(private val dp: Float, val style: SpeechStyle, type: SpeechType) {
    val speech = SkydiveSpeech()
    var tone: Int? = null
    var surface = SkydiveLook.SURFACE
    private val paint = type.paint(style.kind)
    private val plain = paint.color
    private val padH = style.padH
    private val padV = style.padV
    private val maxLines = style.maxLines
    private val flow = SpeechFlow()
    private val across = SpringValue(spec = SpringSpec.BUBBLE, positionEpsilon = 0.3f, velocityEpsilon = 4f)
    private val tall = SpringValue(spec = SpringSpec.BUBBLE, positionEpsilon = 0.3f, velocityEpsilon = 4f)
    private val lineHeight = ceil(paint.fontMetrics.run { descent - ascent } + 3f * dp)
    private val baseline = paint.fontMetrics.run { (lineHeight - (descent - ascent)) / 2f - ascent }
    private var version = 0
    private var widest = 0f
    private var opened = 0

    /** When each line was all out, and when each sentence gave way to the next. */
    private val litAt = ArrayList<Long>()
    private val turnedAt = ArrayList<Long>()
    private var presence = 0f
    private var fresh = true
    private var last = 0L

    val width: Float get() = across.value + 2f * padH
    val height: Float get() = max(textHeight + 2f * padV, style.minHeight)
    private val textHeight: Float get() = min(tall.value, maxLines * lineHeight)

    /** The size it is heading for once everything heard so far has been read out. */
    val fullWidth: Float
        get() = max(max(widest, (0 until flow.lines).maxOf { flow.width(it) }) + 2f * padH, style.minWidth)
    val fullHeight: Float get() = max(min(flow.lines, maxLines) * lineHeight + 2f * padV, style.minHeight)

    /** How much of it is there: nothing at zero, all of it at one. */
    val shown: Float get() = SkydiveLook.out(presence)

    fun say(id: String?, words: String, more: Boolean, now: Long): Boolean {
        if (!speech.say(id, words, more, now)) return false
        if (speech.version != version) relay(more)
        return true
    }

    /**
     * Goes on in this bubble with what [from] was saying, or only with [id] of it: what it had read
     * out is out here too, and nothing is said twice.
     */
    fun carryOn(from: SpeechBubble, id: String?, now: Long) {
        for (part in from.speech.parts) if (id == null || part.id == id) say(part.id, part.text, part.more, now)
        speech.head.skip(if (id == null) from.speech.head.at else from.speech.read(id))
        tone = from.tone
        presence = from.presence
    }

    /** Where the words of [id] are, from the top left of the bubble. */
    fun spot(id: String?): Pair<Float, Float> {
        val at = speech.starts[speech.parts.indexOfLast { it.id == id }]
        val line = flow.lineOf(at)
        return flow.x[at] - flow.x[flow.starts[line]] + padH to
            padV + line * lineHeight - max(0f, tall.value - maxLines * lineHeight)
    }

    /** [id] is said elsewhere, or not at all; the rest closes up. */
    fun drop(id: String, now: Long) {
        if (!speech.drop(id, now) || speech.version == version) return
        while (turnedAt.size >= speech.parts.size) turnedAt.removeAt(turnedAt.lastIndex)
        widest = 0f
        relay(more = false)
    }

    private fun relay(more: Boolean) {
        version = speech.version
        val text = speech.text
        val wide = FloatArray(text.length)
        paint.getTextWidths(text.replace('\n', ' '), wide)
        flow.lay(text, wide, style.room, min(charAt(speech.head.at), speech.kept), more)
    }

    /** The first character the front has not reached when it stands at [units]. */
    private fun charAt(units: Float): Int {
        val u = speech.units
        var lo = 0
        var hi = u.size - 1
        while (lo < hi) {
            val mid = (lo + hi) / 2
            if (u[mid] >= units) hi = mid else lo = mid + 1
        }
        return lo
    }

    /** Moves everything on to [now]. True while there is more to draw, false once it can rest. */
    fun step(now: Long, animate: Boolean, leaving: Boolean = now >= speech.leavesAt()): Boolean {
        val dt = (now - last).coerceIn(0L, 50L) / 1000f
        last = now
        val head = speech.head
        val lead = if (animate) charAt(head.at + max(LEAD, head.pace * LEAD_S)) else speech.text.length
        if (lead > 0) open(flow.lineOf(lead - 1) + 1, now, animate)
        for (line in 0 until opened) widest = max(widest, flow.width(line, lead))
        across.setTarget(max(widest, style.minWidth - 2f * padH))
        tall.setTarget(opened * lineHeight)
        if (fresh || !animate) {
            fresh = false
            across.snapTo(across.target)
            tall.snapTo(tall.target)
        }
        val growing = across.step(dt) or tall.step(dt)
        speech.tick(now, if (animate) limit(lead) else Float.MAX_VALUE, animate)
        for (line in litAt.size until opened) {
            if (head.at < speech.units[flow.end(line)] + SpeechHead.BAND * 0.6f) break
            litAt += now
        }
        while (turnedAt.size < speech.starts.size - 1 && head.at > speech.units[speech.starts[turnedAt.size + 1]]) {
            turnedAt += if (animate) now else now - DIM_MS
        }
        forget()

        val step = if (animate) dt * 1000f / (if (leaving) SkydiveLook.LEAVE_MS else SkydiveLook.ENTER_MS) else 1f
        presence = (presence + if (leaving) -step else step).coerceIn(0f, 1f)
        return growing || !head.done || presence > 0f && presence < 1f ||
            turnedAt.isNotEmpty() && now - turnedAt.last() < DIM_MS
    }

    /**
     * Lines open as the head nears them. Past [maxLines] each one pushes the oldest out, which
     * first gets a moment to be read: only a wall of text arriving at once ever waits for that.
     */
    private fun open(wanted: Int, now: Long, animate: Boolean) {
        while (opened < wanted) {
            if (animate && opened >= maxLines) {
                val lit = litAt.getOrNull(opened - maxLines) ?: return
                if (now < lit + READ_MS / (flow.lines - opened)) return
            }
            opened++
        }
        opened = min(opened, flow.lines)
    }

    /** As far as the head may go with the bubble the size it is now. */
    private fun limit(lead: Int): Float {
        for (i in charAt(speech.head.at) until lead) {
            val line = flow.lineOf(i)
            if ((line + 1) * lineHeight > tall.value + 0.1f * lineHeight) return speech.units[flow.starts[line]]
            if (!speech.text[i].isWhitespace() && flow.right(i, line) > across.value + 0.5f * dp) return speech.units[i]
        }
        return if (lead < speech.text.length) speech.units[lead] else Float.MAX_VALUE
    }

    /** Lets go of sentences that have scrolled away, so someone who never stops talking costs nothing. */
    private fun forget() {
        val gone = opened - maxLines - 1
        if (gone < 1 || !tall.isSettled) return
        val parts = speech.starts.indexOfLast { it <= flow.starts[gone] }
        if (parts < 1) return
        val lines = flow.lineOf(speech.starts[parts])
        flow.forget(speech.forget(parts))
        opened -= lines
        tall.snapTo(opened * lineHeight)
        repeat(min(lines, litAt.size)) { litAt.removeAt(0) }
        repeat(min(parts, turnedAt.size)) { turnedAt.removeAt(0) }
    }

    /** Draws it with its top left at [left], [top], growing out of ([fromX], [fromY]) as it arrives. */
    fun draw(canvas: Canvas, material: SkydiveSurface, left: Float, top: Float, fromX: Float, fromY: Float, now: Long) {
        val alpha = shown
        if (alpha <= 0f) return
        val save = canvas.save()
        val scale = 0.94f + 0.06f * alpha
        canvas.scale(scale, scale, fromX, fromY)
        material.draw(canvas, left, top, left + width, top + height, 20f * dp, alpha, surface)
        val scrolled = max(0f, tall.value - maxLines * lineHeight)
        val from = top + (height - textHeight) / 2f
        for (line in 0 until min(opened, flow.lines)) {
            val y = line * lineHeight - scrolled
            val edge = 1f - (-y / (0.62f * lineHeight)).coerceIn(0f, 1f)
            if (edge > 0f) drawLine(canvas, line, left + padH, from + y, alpha * edge, now)
        }
        canvas.restoreToCount(save)
    }

    private fun drawLine(canvas: Canvas, line: Int, left: Float, top: Float, alpha: Float, now: Long) {
        val text = speech.text
        val units = speech.units
        val head = speech.head
        val x = flow.x
        val ink = tone?.let { ColorUtils.blendARGB(plain, it, 0.5f) } ?: plain
        val from = flow.starts[line]
        var end = min(flow.end(line), charAt(head.at))
        while (end > from && text[end - 1].isWhitespace()) end--
        var i = from
        while (i < end) {
            val part = speech.starts.indexOfLast { it <= i }
            val light = head.light(units[i])
            val solid = light == 1f
            var next = i + 1
            if (solid) {
                val stop = min(end, speech.starts.getOrElse(part + 1) { end })
                while (next < stop && head.light(units[next]) == 1f) next++
            }
            // The rest of an accent or an emoji belongs with the character it hangs on.
            while (next < end && x[next + 1] == x[next]) next++
            val out = light * light * (3f - 2f * light)
            val dim = turnedAt.getOrNull(part)?.let { SkydiveLook.ramp(now, it, DIM_MS) } ?: 0f
            paint.color = SkydiveLook.fade(ink, alpha * out * (1f - 0.46f * dim))
            canvas.drawText(text, i, next, left + x[i] - x[from], top + baseline + (1f - out) * 5f * dp, paint)
            i = next
        }
        paint.color = plain
    }

    private companion object {
        /** How far ahead of the head the bubble is made: characters at least, seconds at speed. */
        const val LEAD = 9f
        const val LEAD_S = 0.22f
        const val DIM_MS = 260L
        const val READ_MS = 900L
    }
}
