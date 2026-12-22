package io.github.ccch1mneyyy.dsh_app.phone.skydive

import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min

/** How long each character takes to say, a Han character being one: Latin letters go by several at a time. */
internal object SpeechText {
    private const val WIDE_STOPS = "，。！？、；：”’）】」』…—"
    private const val STOPS = ",.!?;:)]}\"'%"

    fun isWide(c: Char): Boolean = c.code in 0x2E80..0x9FFF || c.code in 0xAC00..0xD7AF || c.code in 0xFF00..0xFFEF || c in WIDE_STOPS

    fun isStop(c: Char): Boolean = c in WIDE_STOPS || c in STOPS

    fun weight(c: Char): Float = when {
        c.isLowSurrogate() -> 0f
        c.isHighSurrogate() -> 1f
        c.isWhitespace() -> 0.15f
        isStop(c) -> 0.5f
        isWide(c) -> 1f
        else -> 0.36f
    }

    /** Where each character begins on the reading head's scale, with the end of the text last. */
    fun units(text: String): FloatArray {
        val out = FloatArray(text.length + 1)
        for (i in text.indices) out[i + 1] = out[i] + weight(text[i])
        return out
    }

    /** What goes between two things said in a row so they read as one passage. */
    fun joint(before: String, after: String): String = when {
        before.isEmpty() || before.last().isWhitespace() -> ""
        isWide(before.last()) && isStop(before.last()) -> ""
        isWide(before.last()) || isWide(after.first()) -> "\u2002"
        else -> " "
    }

    fun readingTime(text: String): Long = (2_600L + min(text.length, 110) * 58L).coerceIn(2_800L, 9_000L)
}

/**
 * The reading head: words are heard whenever the network brings them, and read out at one steady
 * pace of its own. It runs [BASE] characters a second, faster when it is behind — never so far
 * behind that a word waits longer than [SHOW_MS] — and, while more is on its way, slow enough to
 * still be moving when the next piece lands. Its front is [BAND] characters deep, a soft edge
 * rather than a cursor.
 */
internal class SpeechHead {
    /** The front, in [SpeechText.units]. A character is all there once the front is [BAND] past it. */
    var at = 0f
        private set

    /** Characters a second, for whoever has to stay ahead of it. */
    var pace = 0f
        private set
    private var end = 0f

    /** What had been read before the head started on a new piece or stopped for room: it goes on coming up. */
    private var before = 0f
    private var tail = 0f
    private var due = 0L
    private var heardAt = Long.MIN_VALUE / 2
    private var gap = FIRST_GAP_MS
    private var last = 0L

    val done: Boolean get() = at >= end + BAND

    /** How much of the character standing at [unit] is up, from nothing to all of it. */
    fun light(unit: Float): Float = (((if (unit < before) tail else at) - unit) / BAND).coerceIn(0f, 1f)

    /** The passage now runs to [end], unchanged up to [kept]; [more] of it is still being said. */
    fun hear(end: Float, kept: Float, more: Boolean, now: Long) {
        val resting = heardAt < 0 || done
        if (more && now - heardAt < 1_000L) gap = (gap + (now - heardAt)) / 2f
        heardAt = now
        // A correction inside what is already out is put right in place; a different sentence is read again.
        if (kept < at * 0.3f) {
            at = kept
            before = 0f
        } else if (at > this.end) {
            before = min(this.end, end)
            tail = max(tail, at)
            at = before
        }
        this.end = end
        at = min(at, end)
        due = now + if (more) (gap * 1.15f).toLong().coerceIn(MIN_WINDOW_MS, SHOW_MS - SLACK_MS) else SHOW_MS - SLACK_MS
        if (resting) {
            last = now
            pace = max(pace, BASE * 0.7f)
        }
    }

    /** Moves the front on to [now], holding it at [limit] while the bubble makes room. */
    fun advance(now: Long, limit: Float = Float.MAX_VALUE) {
        val dt = (now - last).coerceIn(0L, 100L) / 1000f
        last = now
        tail = min(before + BAND, tail + max(pace, BASE) * dt)
        val goal = end + BAND
        if (at >= goal) {
            pace = 0f
            return
        }
        val need = (goal - at) / max(due - now, 8L) * 1000f
        pace += (max(need, if (due - now > SHOW_MS / 2) SLOW else BASE * 0.5f) - pace) * (1f - exp(-dt * 24f))
        val next = if (now >= due + SLACK_MS) goal else min(goal, at + pace * dt)
        at = max(at, min(next, limit))
        if (next > limit && before < at) {
            // Waiting for room is no reason to leave the last words half lit.
            before = at
            tail = at
        }
    }

    fun finish() {
        at = end + BAND
    }

    /** Carries on from [units], all of which was read somewhere else. */
    fun skip(units: Float) {
        at = min(units, end)
        before = at
        tail = at + BAND
    }

    /** The first [units] of the passage are no longer kept. */
    fun forget(units: Float) {
        at -= units
        end -= units
        before -= units
        tail -= units
    }

    companion object {
        const val BASE = 54f
        const val SLOW = 20f
        const val BAND = 2.6f
        const val SHOW_MS = 300L
        private const val SLACK_MS = 36L
        private const val MIN_WINDOW_MS = 90L
        private const val FIRST_GAP_MS = 220f
    }
}

/**
 * What one bubble says. Things said close together belong to one passage and one bubble: they are
 * joined into running text, and the bubble goes only when the last of it has been read.
 */
internal class SkydiveSpeech {
    data class Part(val id: String?, val text: String, val more: Boolean)

    private val said = ArrayList<Part>()
    val parts: List<Part> get() = said
    val head = SpeechHead()

    /** Everything said, and where each part of it starts. */
    var text = ""
        private set
    var units = SpeechText.units("")
        private set
    var starts = IntArray(0)
        private set

    /** Goes up whenever the text changes, of which the first [kept] characters are as they were. */
    var version = 0
        private set
    var kept = 0
        private set
    private var heardAt = 0L
    private var readBy = 0L
    private var shownAt = 0L
    private var dismissedAt = Long.MAX_VALUE

    /** When it starts to leave: read at leisure once the last word is out, or dismissed before that. */
    fun leavesAt(): Long = min(dismissedAt, when {
        said.isEmpty() -> heardAt
        said.last().more -> heardAt + ABANDONED_MS
        shownAt == 0L -> Long.MAX_VALUE
        else -> max(readBy, shownAt + SpeechText.readingTime(said.last().text))
    })

    fun gone(now: Long): Boolean = leavesAt().let { it != Long.MAX_VALUE && now >= it + SkydiveLook.LEAVE_MS }

    fun has(id: String?): Boolean = id != null && said.any { it.id == id }

    /** Hears [words]: the next version of [id], a continuation, or the next thing said. False when nothing changed. */
    fun say(id: String?, words: String, more: Boolean, now: Long): Boolean {
        val same = SkydiveCaptionDeduper.normalize(words)
        val open = said.lastOrNull()?.takeIf { it.more && words.startsWith(it.text) }
        val index = when {
            has(id) -> said.indexOfLast { it.id == id }
            open != null -> said.lastIndex
            else -> said.indexOfLast { same.isNotEmpty() && SkydiveCaptionDeduper.normalize(it.text) == same }
        }
        val next = Part(id ?: said.getOrNull(index)?.id, words, more)
        if (index >= 0 && said[index] == next) return false
        dismissedAt = Long.MAX_VALUE
        if (index >= 0) {
            said[index] = next
        } else {
            // What the last one still had coming to it isn't cut short by the next.
            if (shownAt != 0L) readBy = max(readBy, leavesAt())
            said += next
        }
        compose(now)
        return true
    }

    /** How much of what [id] says is already out. */
    fun read(id: String?): Float {
        val index = said.indexOfLast { it.id == id }
        val end = starts.getOrNull(index + 1)?.let { units[it] } ?: units.last()
        return max(0f, min(head.at, end) - units[starts[index]])
    }

    fun drop(id: String, now: Long): Boolean {
        val index = said.indexOfLast { it.id == id }
        if (index < 0) return false
        if (said.size == 1) dismiss(now) else {
            said.removeAt(index)
            compose(now)
        }
        return true
    }

    fun dismiss(now: Long) {
        dismissedAt = min(dismissedAt, now)
    }

    /** The first [count] parts have scrolled away for good. Returns how many characters went with them. */
    fun forget(count: Int): Int {
        val chars = starts[count]
        head.forget(units[chars])
        repeat(count) { said.removeAt(0) }
        text = text.substring(chars)
        units = SpeechText.units(text)
        starts = IntArray(said.size) { starts[it + count] - chars }
        return chars
    }

    /** Moves the reading head on; [animate] false puts everything out at once. */
    fun tick(now: Long, limit: Float, animate: Boolean) {
        if (animate) head.advance(now, limit) else head.finish()
        if (shownAt == 0L && head.done) shownAt = now
    }

    private fun compose(now: Long) {
        val old = text
        val joined = StringBuilder()
        val at = IntArray(said.size)
        for ((i, part) in said.withIndex()) {
            if (i > 0) joined.append(SpeechText.joint(joined.toString(), part.text))
            at[i] = joined.length
            joined.append(part.text)
        }
        text = joined.toString()
        starts = at
        heardAt = now
        if (text == old) return
        units = SpeechText.units(text)
        kept = old.commonPrefixWith(text).length
        head.hear(units.last(), units[kept], said.last().more, now)
        shownAt = 0L
        version++
    }

    private companion object {
        /** A sentence the network never finished doesn't stay up forever. */
        const val ABANDONED_MS = 10_000L
    }
}
