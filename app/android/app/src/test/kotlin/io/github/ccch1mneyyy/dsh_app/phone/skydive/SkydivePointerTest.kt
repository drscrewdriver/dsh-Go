package io.github.ccch1mneyyy.dsh_app.phone.skydive

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.hypot

class SkydivePointerTest {
    private val dp = 3f

    /** Runs [motion] to its end, a frame every 8 ms, handing each frame to [see]. Returns how long it took. */
    private fun run(motion: SkydivePointerMotion, from: Long, see: (Long) -> Unit = {}): Long {
        var now = from
        while (motion.sample(now)) {
            see(now)
            now += 8
        }
        return now - from
    }

    @Test fun itGathersSpeedAndGivesItBackAlongASlightCurve() {
        val motion = SkydivePointerMotion(dp)
        motion.snap(100f, 1_800f)
        motion.glide(0L, 900f, 1_800f)
        val speeds = ArrayList<Float>()
        var bend = 0f
        val took = run(motion, 0L) {
            speeds += hypot(motion.vx, motion.vy)
            bend = maxOf(bend, 1_800f - motion.y)
            assertTrue("never past the target", motion.x in 99.9f..900.1f)
        }
        val peak = speeds.indices.maxBy { speeds[it] }
        assertTrue("fastest in the middle", peak in speeds.size * 2 / 5..speeds.size * 3 / 5)
        assertTrue(speeds.first() < speeds[peak] * .05f && speeds.last() < speeds[peak] * .1f)
        assertTrue("bows up by $bend", bend in 10f..24f * dp)
        assertTrue("took $took", took in 250L..440L)
        assertEquals(900f, motion.x, 0f)
        assertEquals(1_800f, motion.y, 0f)
    }

    @Test fun furtherTakesLongerButNeverLong() {
        fun time(px: Float) = SkydivePointerMotion(dp).let { it.glide(0L, px, 0f); run(it, 0L) }
        assertTrue(time(120f) < time(900f))
        assertTrue(time(2_800f) <= 440L)
        assertEquals("already there", 0L, time(0f))
    }

    @Test fun aNewTargetIsTakenUpFromTheSpeedItHas() {
        val motion = SkydivePointerMotion(dp)
        motion.snap(100f, 500f)
        motion.glide(0L, 900f, 500f)
        motion.sample(160L)
        val x = motion.x
        val vx = motion.vx
        motion.glide(160L, 900f, 1_500f)
        assertEquals(x, motion.x, .01f)
        motion.sample(161L)
        assertEquals("no stop on the way", vx, motion.vx, abs(vx) * .1f)
        run(motion, 162L)
        assertEquals(1_500f, motion.y, 0f)
    }

    @Test fun aTouchIsNotKeptWaitingLong() {
        val motion = SkydivePointerMotion(dp)
        assertTrue("next door", motion.reach(0L, 60f, 0f) in 90L..130L)
        assertEquals("right across", 220L, motion.reach(0L, 1_200f, 2_600f))
        motion.snap(900f, 900f)
        assertTrue("already there", motion.reach(0L, 900f, 900f) <= 90L)
    }

    @Test fun aTapWhereItIsAlreadyHeadedDoesNotStartOver() {
        val motion = SkydivePointerMotion(dp)
        motion.glide(0L, 900f, 900f)
        val whole = run(motion, 0L)
        motion.snap(0f, 0f)
        motion.glide(0L, 900f, 900f)
        motion.sample(whole - 60L)
        val left = motion.reach(whole - 60L, 910f, 895f)
        assertTrue("no later for it: $left", left <= 60L)
        assertTrue("somewhere else takes its time", motion.reach(whole - 60L, 300f, 900f) > 90L)
        motion.glide(whole - 60L, 910f, 895f, left)
        run(motion, whole - 60L)
        assertEquals("where the touch is, not where it was heading", 910f, motion.x, 0f)
        assertEquals(895f, motion.y, 0f)
    }

    @Test fun aSwipeIsWhereTheFingerIsAllTheWay() {
        for (slowing in listOf(false, true)) {
            val motion = SkydivePointerMotion(dp)
            motion.snap(500f, 1_800f)
            motion.carry(1_000L, 500f, 800f, 200L, slowing)
            for (ms in 0L until 200L step 8) {
                assertTrue(motion.sample(1_000L + ms))
                val t = ms / 200f
                val finger = 1_800f - 1_000f * if (slowing) 1f - (1f - t) * (1f - t) * (1f - t) else t
                assertEquals("at $ms, slowing $slowing", finger, motion.y, .5f)
                assertEquals(500f, motion.x, 0f)
            }
            assertFalse(motion.sample(1_200L))
            assertEquals(800f, motion.y, 0f)
            // The pace was the finger's, not the pointer's own.
            motion.glide(2_000L, 500f, 1_800f)
            motion.sample(2_016L)
            assertTrue("sets off gently", motion.y - 800f < 10f)
        }
    }

    @Test fun aDragFollowsStraightAndKeepsMovingBetweenPoints() {
        val motion = SkydivePointerMotion(dp)
        motion.snap(0f, 600f)
        var slowest = Float.MAX_VALUE
        for (i in 1..20) {
            val at = i * 40L
            motion.glide(at, 30f * i, 600f, 70L, straight = true)
            for (t in 0L until 40L step 8) {
                motion.sample(at + t)
                assertEquals(600f, motion.y, .01f)
                if (i > 4) slowest = minOf(slowest, motion.vx)
            }
        }
        assertTrue("slowest $slowest", slowest > .3f)
        run(motion, 840L)
        assertEquals(600f, motion.x, 0f)
    }
}
