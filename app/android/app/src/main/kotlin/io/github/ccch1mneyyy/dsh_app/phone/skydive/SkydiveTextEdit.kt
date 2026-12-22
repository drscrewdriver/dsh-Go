package io.github.ccch1mneyyy.dsh_app.phone.skydive

/** Android selection offsets are UTF-16 indices. A null insertion means backspace. */
internal data class SkydiveTextEdit(val value: String, val caret: Int) {
    companion object {
        fun plan(text: String, start: Int, end: Int, insertion: String?): SkydiveTextEdit? {
            // Some editors expose no selection. Preserve the previous end-of-field behavior there.
            val missing = start == -1 && end == -1
            var left = if (missing) text.length else minOf(start, end)
            val right = if (missing) text.length else maxOf(start, end)
            if (!text.isBoundary(left) || !text.isBoundary(right)) return null
            if (insertion == null && left == right && left > 0) left = text.offsetByCodePoints(left, -1)
            val replacement = insertion.orEmpty()
            return SkydiveTextEdit(text.replaceRange(left, right, replacement), left + replacement.length)
        }

        private fun String.isBoundary(index: Int) = index in 0..length &&
            (index == 0 || index == length || !Character.isSurrogatePair(this[index - 1], this[index]))
    }
}
