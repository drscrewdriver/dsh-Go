package io.github.ccch1mneyyy.dsh_app.phone.skydive

import java.text.BreakIterator
import kotlin.math.max
import kotlin.math.min

/**
 * Breaks a passage into lines. A character already on screen stays on the line it was shown on;
 * only what hasn't been read out yet is free to move. While more is coming lines simply fill up;
 * once the sentence is whole its remaining lines come out about the same length.
 */
internal class SpeechFlow {
    /** Where each line starts. */
    var starts = intArrayOf(0)
        private set

    /** Left edge of each character as if the whole passage were on one line. */
    var x = FloatArray(1)
        private set
    private var text = ""

    val lines: Int get() = starts.size

    fun end(line: Int): Int = if (line + 1 < starts.size) starts[line + 1] else text.length

    fun lineOf(char: Int): Int {
        var line = 0
        while (line + 1 < starts.size && starts[line + 1] <= char) line++
        return line
    }

    /** From the start of [line] to where the ink of [char] ends. */
    fun right(char: Int, line: Int): Float = x[char] - x[starts[line]] + inked(char)

    /** The width [line] takes when only what comes before [until] counts. */
    fun width(line: Int, until: Int = text.length): Float = wide(starts[line], min(end(line), until))

    /**
     * Lays out [text], whose characters are [wide], in lines of [room]. Everything before [shown]
     * is on screen and stays where it is; [more] is still being said.
     */
    fun lay(text: String, wide: FloatArray, room: Float, shown: Int, more: Boolean) {
        this.text = text
        x = FloatArray(text.length + 1)
        for (i in wide.indices) x[i + 1] = x[i] + wide[i]
        val held = starts.filterIndexed { i, s -> i == 0 || s < min(shown, text.length) }
        val from = held.last()
        val stops = stops(text, from, max(from + 1, shown))
        val spare = if (more) unfinished(text) * room * GROWTH else 0f
        starts = (held + breaks(stops, room, spare, more)).toIntArray()
    }

    /** Drops the first [chars] characters, along with the lines that held them. */
    fun forget(chars: Int) {
        starts = intArrayOf(0) + starts.filter { it > chars }.map { it - chars }
        text = text.substring(chars)
        val cut = x[chars]
        x = FloatArray(x.size - chars) { x[it + chars] - cut }
    }

    /** Best line starts after the first one of [stops], by least total cost. */
    private fun breaks(stops: List<Stop>, room: Float, spare: Float, more: Boolean): List<Int> {
        val n = stops.size
        val cost = FloatArray(n) { Float.MAX_VALUE }
        val prev = IntArray(n)
        cost[0] = 0f
        for (j in 1 until n) {
            val last = j == n - 1
            for (i in j - 1 downTo 0) {
                val w = wide(stops[i].at, stops[j].at) + if (last) spare else 0f
                // A single unbreakable run wider than the room still has to go somewhere.
                if (w > room && i < j - 1) break
                val loose = ((room - w) / room).coerceIn(0f, 1f)
                val c = cost[i] + LINE + stops[j].price + if (last && more) 0f else loose * loose
                if (c < cost[j]) {
                    cost[j] = c
                    prev[j] = i
                }
            }
        }
        val out = ArrayList<Int>()
        var j = prev[n - 1]
        while (j > 0) {
            out += stops[j].at
            j = prev[j]
        }
        return out.asReversed()
    }

    private fun wide(from: Int, to: Int): Float {
        var end = to
        while (end > from && text[end - 1].isWhitespace()) end--
        return if (end <= from) 0f else x[end - 1] - x[from] + inked(end - 1)
    }

    /** A full-width stop is mostly blank on its right; left in, that blank sets the text off centre. */
    private fun inked(char: Int): Float =
        (x[char + 1] - x[char]) * if (text[char] in HALF_BLANK) 0.55f else 1f

    /** One when [text] ends in the middle of a spelled-out word, which the next piece may well make longer. */
    private fun unfinished(text: String): Int =
        if (text.isNotEmpty() && text.last().isLetterOrDigit() && !SpeechText.isWide(text.last())) 1 else 0

    private class Stop(val at: Int, val price: Float)

    /** Where a line may end, and how badly it reads there: best after punctuation, worst inside a word. */
    private fun stops(text: String, from: Int, free: Int): List<Stop> {
        val line = BreakIterator.getLineInstance().apply { setText(text) }
        val word = BreakIterator.getWordInstance().apply { setText(text) }
        val out = arrayListOf(Stop(from, 0f))
        var at = if (free >= text.length) BreakIterator.DONE else line.following(free - 1)
        while (at != BreakIterator.DONE && at < text.length) {
            val before = text.substring(0, at).trimEnd().last()
            if (at > from) {
                out += Stop(
                    at,
                    when {
                        text[at - 1] == '\n' -> -NEWLINE
                        SpeechText.isStop(before) -> 0f
                        SpeechText.isWide(before) && !word.isBoundary(at) -> 0.4f
                        // A lone particle or suffix belongs with what it follows.
                        SpeechText.isWide(text[at]) && word.following(at) == at + 1 -> 0.24f
                        else -> 0.08f
                    },
                )
            }
            at = line.next()
        }
        out += Stop(text.length, 0f)
        return out
    }

    private companion object {
        /** An extra line costs more than any unevenness. */
        const val LINE = 4f
        const val NEWLINE = 6f

        const val HALF_BLANK = "，。！？、；：）】」』"

        /** How much of a line an unfinished word is given to grow into. */
        const val GROWTH = 0.12f
    }
}
