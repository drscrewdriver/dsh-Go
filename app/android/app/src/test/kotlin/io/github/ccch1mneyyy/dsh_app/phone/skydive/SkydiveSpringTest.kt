package io.github.ccch1mneyyy.dsh_app.phone.skydive

import org.junit.Assert.*
import org.junit.Test

class SkydiveSpringTest {
    @Test fun snappySpringOvershootsSubtlyAndSettlesCleanly() {
        val spring = SpringValue(initial = 0f, spec = SpringSpec.SNAPPY)
        spring.setTarget(100f)
        var peak = 0f
        var steps = 0
        while (spring.step(1f / 120f) && steps < 400) {
            if (spring.value > peak) peak = spring.value
            steps++
        }
        assertTrue("SNAPPY spring should exhibit subtle overshoot (peak=$peak)", peak > 100.3f && peak < 105f)
        assertTrue("SNAPPY spring should settle well within 1.5s ($steps ticks)", steps < 180)
        assertTrue(spring.isSettled)
        assertEquals(100f, spring.value, 0.001f)
        assertEquals(0f, spring.velocity, 0.001f)
    }

    @Test fun criticallyDampedSpringIsStrictlyMonotonicWithoutOvershoot() {
        val spring = SpringValue(initial = 0f, spec = SpringSpec.CRITICALLY_DAMPED)
        spring.setTarget(200f)
        var prev = spring.value
        var steps = 0
        while (spring.step(1f / 60f) && steps < 300) {
            assertTrue("critically damped must not go backward ($prev -> ${spring.value})", spring.value >= prev - 0.001f)
            assertTrue("critically damped must never overshoot target (${spring.value})", spring.value <= 200.01f)
            prev = spring.value
            steps++
        }
        assertTrue(spring.isSettled)
        assertEquals(200f, spring.value, 0.001f)
    }

    @Test fun springAcceptsMidFlightInterruptionAndFlingVelocity() {
        val spring = SpringValue(initial = 0f, spec = SpringSpec.SNAPPY)
        spring.setTarget(200f, initialVelocity = 1_600f)
        repeat(6) { spring.step(1f / 120f) }
        val midPos = spring.value
        assertTrue(midPos > 50f)

        // Interrupt mid-flight back to 0 without discontinuity.
        spring.setTarget(0f)
        val afterOneTick = spring.step(1f / 120f)
        assertTrue(afterOneTick)
        var steps = 0
        while (spring.step(1f / 120f) && steps < 400) steps++
        assertTrue(spring.isSettled)
        assertEquals(0f, spring.value, 0.001f)
    }

    @Test fun captionDeduperSuppressesPunctuationVariantsWithinWindowAndExpiresAfter() {
        var now = 1_000L
        val deduper = SkydiveCaptionDeduper(windowMs = 3_500L) { now }

        assertEquals(SkydiveCaptionDeduper.Verdict.NEW, deduper.record("正在查看电池电量！", id = "lbl_1"))
        // Same id refreshes in place even as text extends.
        now += 400L
        assertEquals(SkydiveCaptionDeduper.Verdict.REFRESH_IN_PLACE, deduper.record("正在查看电池电量，当前 80%", id = "lbl_1"))
        // Different id with identical normalized text (ignoring spaces/punctuation) within 3500ms -> DUPLICATE.
        now += 600L
        assertEquals(SkydiveCaptionDeduper.Verdict.DUPLICATE, deduper.record("正在查看电池电量 当前80%", id = "lbl_2"))

        // Past the 3500ms window -> treated as fresh NEW caption.
        now += 4_000L
        assertEquals(SkydiveCaptionDeduper.Verdict.NEW, deduper.record("正在查看电池电量 当前80%", id = "lbl_3"))
    }

    @Test fun anIslandOpensSidewaysFirstAndShutsDownwardsFirst() {
        val island = IslandGrowth(near = 60f)
        island.snapTo(500f, 120f)
        island.aim(1000f, 400f)
        while (island.width < 900f) {
            assertEquals(120f, island.height, 0f)
            island.step(1f / 120f)
        }
        while (island.step(1f / 120f)) Unit
        assertEquals(1000f, island.width, 0f)
        assertEquals(400f, island.height, 0f)

        island.aim(500f, 120f)
        while (island.height > 200f) {
            assertEquals(1000f, island.width, 0f)
            island.step(1f / 120f)
        }
        while (island.step(1f / 120f)) Unit
        assertEquals(500f, island.width, 0f)
        assertEquals(120f, island.height, 0f)
    }

    @Test fun anIslandAskedBackHalfwayTurnsRoundWhereItIs() {
        val island = IslandGrowth(near = 60f)
        island.snapTo(500f, 120f)
        island.aim(1000f, 400f)
        repeat(8) { island.step(1f / 120f) }
        val width = island.width
        island.aim(500f, 120f)
        island.step(1f / 120f)
        assertEquals(width, island.width, 40f)
        while (island.step(1f / 120f)) Unit
        assertEquals(500f, island.width, 0f)
        assertEquals(120f, island.height, 0f)
    }
}
