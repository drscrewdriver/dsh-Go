package io.github.ccch1mneyyy.dsh_app.phone.a11y

import android.view.Gravity
import io.github.ccch1mneyyy.dsh_app.pet.SafeArea
import org.junit.Assert.assertEquals
import org.junit.Test

/** The capsule stays where it is on screen whatever it grows into; only the room round it changes. */
class IslandStageTest {
    private val area = SafeArea(1260, 2800, 0, 110, 0, 60)
    private val padX = 37
    private val header = 160
    private val capW = 700
    private val cardW = 1100

    /** The capsule's left on screen while the surface it sits in is [extentW] wide. */
    private fun capsuleLeft(anchor: CapsuleAnchor, extentW: Int): Int {
        val inside = CapsulePlacement.leftIn(anchor, extentW, capW)
        val x = CapsulePlacement.windowX(CapsulePlacement.capsuleLeft(anchor, area, capW, 24), padX, inside)
        return IslandStage.leftOf(Gravity.TOP or Gravity.LEFT, x, extentW + 2 * padX, area.screenW) + padX + inside
    }

    @Test fun openingTheCardLeavesTheCapsuleWhereItWas() {
        for (anchor in CapsuleAnchor.entries) assertEquals(capsuleLeft(anchor, capW), capsuleLeft(anchor, cardW))
        // About its middle, the card is as far out on either side.
        val card = capsuleLeft(CapsuleAnchor.CENTRE, cardW) - CapsulePlacement.leftIn(CapsuleAnchor.CENTRE, cardW, capW)
        assertEquals(area.screenW - card - cardW, card)
    }

    @Test fun hungFromTheTopOrTheBottomTheHeaderKeepsItsPlace() {
        val centre = 400
        fun fromTop(cardH: Int) = IslandStage.topOf(Gravity.TOP, CapsulePlacement.windowTopY(centre, header, 12), cardH + 12 + 49, area.screenH) + 12
        assertEquals(centre - header / 2, fromTop(header))
        assertEquals(fromTop(header), fromTop(900))

        val low = 2000
        fun headerFromBottom(cardH: Int): Int {
            val h = cardH + 12 + 49
            val top = IslandStage.topOf(Gravity.BOTTOM, CapsulePlacement.windowY(area.screenH, low, header, 49), h, area.screenH)
            return top + h - 49 - header
        }
        assertEquals(low - header / 2, headerFromBottom(header))
        assertEquals(headerFromBottom(header), headerFromBottom(900))
    }

    @Test fun itGoesOutToTheSidesBeforeDownAndComesBackTheOtherWayRound() {
        val open = IslandSteps.opening(widens = true)
        assertEquals(0f, open.down.at(open.across.ms / 2f), 0f)
        assertEquals(1f, open.across.at(open.across.ms.toFloat()), 0f)
        assertEquals(1f, open.down.at(open.total.toFloat()), 0f)
        val close = IslandSteps.closing(narrows = true)
        assertEquals(0f, close.across.at(close.down.ms / 3f), 0f)
        assertEquals(1f, close.across.at(close.total.toFloat()), 0f)
        // Wide enough already, it opens at once.
        assertEquals(0L, IslandSteps.opening(widens = false).down.delay)
    }
}
