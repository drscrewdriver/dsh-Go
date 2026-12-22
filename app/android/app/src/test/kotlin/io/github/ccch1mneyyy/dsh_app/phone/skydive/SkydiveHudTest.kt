package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.view.Gravity
import io.github.ccch1mneyyy.dsh_app.phone.a11y.IslandStage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class SkydiveHudTest {
    private val strings = HudFocusFormatter.Strings(
        waitingConfirm = "等你确认",
        safetyPaused = "已安全暂停",
        reconnecting = "正在重连",
        connecting = "正在连接",
        steps = { "已操作 $it 步" },
    )
    private val working = HudFocusFormatter.State(
        phase = SkydiveController.PHASE_STREAMING, taskTitle = "查看电池", topPackage = "com.android.settings", actionsExecuted = 3,
    )

    private fun line(state: HudFocusFormatter.State) = HudFocusFormatter.format(state, strings).let { it.primary to it.indicator }

    @Test fun theLineSaysTheTaskUnlessSomethingIsInTheWay() {
        assertEquals("查看电池" to HudStatusIndicator.Mode.LIVE, line(working))
        assertEquals("设置" to HudStatusIndicator.Mode.LIVE, line(working.copy(taskTitle = " ")))
        assertEquals("Skydive" to HudStatusIndicator.Mode.LIVE, line(working.copy(taskTitle = null, topPackage = null)))
        // A question outranks everything, a pause everything but a question.
        assertEquals("等你确认" to HudStatusIndicator.Mode.ASK, line(working.copy(pendingConfirm = true, phase = SkydiveController.PHASE_PAUSED_SAFETY)))
        assertEquals("已安全暂停" to HudStatusIndicator.Mode.PAUSED, line(working.copy(phase = SkydiveController.PHASE_PAUSED_SAFETY)))
        assertEquals("正在连接" to HudStatusIndicator.Mode.BUSY, line(working.copy(phase = SkydiveController.PHASE_CONNECTING)))
        val lost = working.copy(phase = SkydiveController.PHASE_RECONNECTING)
        assertEquals("正在重连" to HudStatusIndicator.Mode.RETRY, line(lost))
        assertEquals("重连 2/5" to HudStatusIndicator.Mode.RETRY, line(lost.copy(statusHint = "重连 2/5")))
    }

    @Test fun theFigureShowsWhetherItIsListening() {
        assertEquals(HudStatusIndicator.Mode.VOICE, line(working.copy(voiceEnabled = true)).second)
        assertEquals(HudStatusIndicator.Mode.MUTED, line(working.copy(voiceEnabled = true, micMuted = true)).second)
    }

    @Test fun openedItAddsWhereItIsAndHowMuchItHasDone() {
        assertEquals("设置 · 已操作 3 步", HudFocusFormatter.detail(working, strings))
        assertEquals("设置", HudFocusFormatter.detail(working.copy(actionsExecuted = 0), strings))
    }

    @Test fun releaseSettlesAtNearestSafeAnchorAndHonorsFlingVelocity() {
        val bounds = HudBounds(width = 576, centerOffset = 24, top = 8, bottom = 300)
        assertEquals(-84, bounds.settleX(-68, 360))
        assertEquals(24, bounds.settleX(-5, 360))
        assertEquals(132, bounds.settleX(100, 360))
        assertEquals(24, bounds.settleX(100, bounds.width))

        // Strong rightward fling from center biases toward the right edge anchor.
        assertEquals(132, bounds.settleX(24, 360, velocityPxPerSec = 1_800f))
        assertEquals(-84, bounds.settleX(24, 360, velocityPxPerSec = -1_800f))
    }

    @Test fun expandedHudFitsAnAsymmetricLandscapeCutout() {
        // A 640 px display with left/right insets of 48/0 and 8 px side margins.
        val bounds = HudBounds(width = 576, centerOffset = 24, top = 8, bottom = 300)
        val halfWidth = 180
        assertEquals(56, 320 + bounds.clampX(-400, halfWidth * 2) - halfWidth)
        assertEquals(632, 320 + bounds.clampX(400, halfWidth * 2) + halfWidth)
        assertEquals(24, bounds.clampX(-100, bounds.width))
        assertEquals(10, bounds.clampX(10, halfWidth * 2))
    }

    @Test fun keyboardAndExpandingPromptsKeepControlsInsideTheScreen() {
        val bounds = HudBounds(width = 304, centerOffset = 0, top = 32, bottom = 320)
        assertEquals(268, bounds.clampY(600, 52))
        assertEquals(144, bounds.clampY(268, 176))
        assertEquals(40, bounds.clampY(40, 176))
        assertEquals(32, bounds.clampY(-900, 176))
        // Even while a tall panel is still being remeasured, keep its stop key visible.
        assertEquals(32, bounds.clampY(400, 360))
    }

    /** Opening, closing and longer words change the width only: the middle, or the edge it rests on, stays. */
    @Test fun wideningKeepsTheMiddleOrTheEdgeItRestsOn() {
        val bounds = HudBounds(width = 1212, centerOffset = 0, top = 100, bottom = 2700)
        fun span(dock: Float, w: Int): IntRange {
            val left = IslandStage.leftOf(Gravity.TOP or Gravity.CENTER_HORIZONTAL, bounds.xAt(dock, w), w, 1260)
            return left..left + w
        }
        for (w in 300..1029) {
            assertTrue(abs(span(0.5f, w).run { first + last } - 1260) <= 1)
            assertEquals(24, span(0f, w).first)
            assertEquals(1236, span(1f, w).last)
        }
    }

    @Test fun whereItRestsIsTheSamePlaceAtAnyWidth() {
        val bounds = HudBounds(width = 1212, centerOffset = 24, top = 100, bottom = 2700)
        for (dock in listOf(0f, 0.25f, 0.5f, 1f)) assertEquals(dock, bounds.dockOf(bounds.xAt(dock, 400), 400), 0.002f)
        // As wide as the screen there is nowhere to be but the middle.
        assertEquals(0.5f, bounds.dockOf(24, bounds.width), 0f)
    }
}
