package io.github.ccch1mneyyy.dsh_app.pet

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Where the talk with her stands, and what of her conversation opens it. */
class CompanionTalkTest {
    private val area = SafeArea(1260, 2800, 0, 110, 0, 60)
    private val gap = 28
    private val margin = 28

    private fun place(pet: ScreenRect, side: Side, keyboardTop: Int?) =
        TalkPlace.of(pet, side, area, keyboardTop, gap, margin, 840, 1260, 910)

    @Test fun itStandsBesideHerLevelWithHerFeet() {
        val pet = ScreenRect(930, 1500, 1253, 2180)
        val right = place(pet, Side.RIGHT, null)
        assertEquals(pet.bottom, right.bottom)
        assertEquals(pet.left - gap, right.left + right.width)
        assertEquals(0, right.lift)
        val left = place(ScreenRect(7, 1500, 330, 2180), Side.LEFT, null)
        assertEquals(330 + gap, left.left)
    }

    @Test fun theKeyboardTakesBothUpAndNothingElseMovesThem() {
        val pet = ScreenRect(930, 1500, 1253, 2180)
        val top = 1800
        val up = place(pet, Side.RIGHT, top)
        assertEquals(top - gap, up.bottom)
        // She stands on it too, still level with the talk.
        assertEquals(up.bottom, pet.bottom - up.lift)
        // It has as much room as there is above, however much is said.
        assertEquals(up.bottom - area.top - margin, up.room)
        // Docked above the keyboard already, neither moves.
        val high = ScreenRect(930, 900, 1253, 1580)
        assertEquals(place(high, Side.RIGHT, null), place(high, Side.RIGHT, top))
    }

    @Test fun dockedAtTheTopTheTalkReachesBelowHerFeet() {
        val pet = ScreenRect(930, 138, 1253, 818)
        val at = place(pet, Side.RIGHT, null)
        assertEquals(910, at.room)
        assertTrue(at.bottom > pet.bottom)
        assertEquals(0, at.lift)
        // Never under the keyboard, short as the screen may be, and she stays on the screen.
        val low = place(ScreenRect(930, 300, 1253, 980), Side.RIGHT, 700)
        assertEquals(700 - gap, low.bottom)
        assertEquals(300 - area.top - margin, low.lift)
    }

    @Test fun anEarlierScreenLineSaysWhereAndWhen() {
        val rows = AskTarget.fromMap(mapOf("recent" to listOf(
            mapOf("role" to "assistant", "text" to "转场真利落", "note" to "抖音 · 14:32"),
            mapOf("role" to "user", "text" to "是吧"),
            mapOf("role" to "system", "text" to "x"),
        )))!!.recent
        assertEquals(listOf("抖音 · 14:32", null), rows.map { it.note })
        assertNull(rows.firstOrNull { it.text == "x" })
    }
}
