package io.github.ccch1mneyyy.dsh_app.phone.skydive

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SkydiveTextEditTest {
    @Test fun caretAndReverseSelectionPreserveBothSidesOfTheField() {
        assertEquals(SkydiveTextEdit("中🌻文", 3), SkydiveTextEdit.plan("中文", 1, 1, "🌻"))
        assertEquals(SkydiveTextEdit("甲乙丙", 2), SkydiveTextEdit.plan("甲AB丙", 3, 1, "乙"))
        assertEquals(SkydiveTextEdit("甲丙", 1), SkydiveTextEdit.plan("甲🌻乙丙", 4, 1, null))
    }

    @Test fun backspaceDeletesOneCodePointBeforeTheCaret() {
        assertEquals(SkydiveTextEdit("前后", 1), SkydiveTextEdit.plan("前🌻后", 3, 3, null))
        assertEquals(SkydiveTextEdit("前后", 1), SkydiveTextEdit.plan("前中后", 2, 2, null))
        assertEquals(SkydiveTextEdit("前后", 0), SkydiveTextEdit.plan("前后", 0, 0, null))
    }

    @Test fun missingSelectionRetainsEndEditingButStaleOrSplitOffsetsAreRejected() {
        assertEquals(SkydiveTextEdit("a", 1), SkydiveTextEdit.plan("a🌻", -1, -1, null))
        assertEquals(SkydiveTextEdit("ab", 2), SkydiveTextEdit.plan("a", -1, -1, "b"))
        assertNull(SkydiveTextEdit.plan("abc", -1, 2, "d"))
        assertNull(SkydiveTextEdit.plan("abc", 2, 4, null))
        assertNull(SkydiveTextEdit.plan("a🌻b", 2, 2, "z"))
        assertNull(SkydiveTextEdit.plan("a🌻b", 2, 3, null))
    }
}
