package io.github.ccch1mneyyy.dsh_app.phone.skydive

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the bubbles say and how fast: the reading head, what counts as one passage, and where lines break. */
class SkydiveSpeechTest {
    private val long = "耗电最多的是地图，占 22%，其次是浏览器 15%。微信在后台同步了 3 小时，占 9%。如果现在打开省电模式，后台同步会暂停，屏幕会稍微变暗。"

    /** Frames 8 ms apart up to a moment, from wherever [now] stands. */
    private class Clock(val speech: SkydiveSpeech, var now: Long = 1_000L) {
        val fronts = ArrayList<Pair<Long, Float>>()

        fun until(at: Long, limit: Float = Float.MAX_VALUE) {
            while (now < at) {
                now += 8
                speech.tick(now, limit, animate = true)
                fronts += now to speech.head.at
            }
        }

        /** When the last word was all there. */
        fun shown(): Long {
            val from = now
            while (!speech.head.done) {
                until(now + 8)
                check(now - from < 5_000L)
            }
            return now
        }
    }

    private fun steps(fronts: List<Pair<Long, Float>>) = fronts.zipWithNext { a, b -> b.second - a.second }

    // ---- 播放头 ----------------------------------------------------------------------------------

    @Test fun aWholeSentenceIsReadOutRatherThanPutUp() {
        val clock = Clock(SkydiveSpeech())
        clock.speech.say("a", "已经打开电池页。", more = false, now = clock.now)
        clock.until(1_056L)
        assertTrue("only the front of it is out", clock.speech.head.at < 5f)
        val shown = clock.shown()
        assertTrue("out in ${shown - 1_000}", shown - 1_000 in 120L..344L)
        val steps = steps(clock.fronts)
        assertTrue("never a jump of more than a couple of characters", steps.max() < 1.6f)
        assertTrue("never back", steps.min() >= 0f)
    }

    @Test fun anythingIsAllOutWithinThreeTenthsHoweverMuchThereIs() {
        for (text in listOf("好", "当前电量 82%", long, long + long + long)) {
            val clock = Clock(SkydiveSpeech())
            clock.speech.say("a", text, more = false, now = clock.now)
            assertTrue("${text.length} characters", clock.shown() - 1_000 <= 344L)
        }
    }

    @Test fun piecesFromTheNetworkComeOutAtOneSteadyPace() {
        val clock = Clock(SkydiveSpeech())
        // A pause longer than words may be kept waiting is heard as one; anything shorter is bridged.
        val at = longArrayOf(0, 180, 420, 560, 820, 1_040)
        val ends = intArrayOf(2, 9, 14, 24, 32, 38)
        val text = "当前电量 82%，正在看耗电排行，上次充电到现在用了 7 小时，比昨天慢一点。"
        for (i in at.indices) {
            clock.until(1_000 + at[i])
            clock.speech.say("a", text.take(ends[i]), more = i < at.lastIndex, now = clock.now)
        }
        val heard = clock.now
        assertTrue(clock.shown() - heard <= 344L)
        // Between the second piece and the last it is hardly ever at a standstill, and never lurches.
        val steps = steps(clock.fronts.filter { it.first in 1_200L..2_040L })
        assertTrue("still for ${steps.count { it < .02f }} of ${steps.size} frames", steps.count { it < .02f } < steps.size / 5)
        assertTrue("fastest ${steps.max()}", steps.max() < 1.6f)
    }

    @Test fun aCorrectionBehindTheFrontIsPutRightInPlace() {
        val clock = Clock(SkydiveSpeech())
        clock.speech.say("a", "当前电量 28%，还能用大约", more = true, now = clock.now)
        clock.shown()
        val before = clock.speech.head.at
        clock.speech.say("a", "当前电量 82%，还能用大约 7 小时", more = false, now = clock.now)
        assertTrue("what was out stays out", clock.speech.head.at >= before - SpeechHead.BAND - .01f)
        assertEquals(1f, clock.speech.head.light(4.2f), .001f)
        // A different sentence under the same id is read from where it differs.
        clock.shown()
        clock.speech.say("a", "没有找到这个设置", more = false, now = clock.now)
        assertEquals(0f, clock.speech.head.at, 0f)
    }

    @Test fun whatWasOutFinishesComingUpWhileTheNextWordsStart() {
        val head = SpeechHead()
        head.hear(10f, 0f, more = false, now = 0L)
        for (t in 8L..400L step 8) head.advance(t)
        assertTrue(head.done)
        head.hear(20f, 10f, more = false, now = 408L)
        assertEquals("the new words start dark", 0f, head.light(10.2f), 0f)
        assertEquals("the old stay lit", 1f, head.light(6f), 0f)
    }

    @Test fun heldForRoomItLightsWhatIsOutAndGoesNoFurther() {
        val clock = Clock(SkydiveSpeech())
        clock.speech.say("a", long, more = false, now = clock.now)
        clock.until(1_600L, limit = 20f)
        assertEquals(20f, clock.speech.head.at, .01f)
        assertEquals(1f, clock.speech.head.light(17.4f), .01f)
        assertEquals(0f, clock.speech.head.light(20f), 0f)
    }

    @Test fun carriedOnElsewhereNothingIsReadTwice() {
        val head = SpeechHead()
        head.hear(20f, 0f, more = true, now = 0L)
        head.skip(8f)
        assertEquals("nothing already read goes dark", 1f, head.light(7.9f), 0f)
        for (t in 8L..64L step 8) head.advance(t)
        assertTrue(head.at > 8f)
    }

    @Test fun withMotionOffItIsAllThereAtOnce() {
        val speech = SkydiveSpeech()
        speech.say("a", long, more = false, now = 1_000L)
        speech.tick(1_000L, Float.MAX_VALUE, animate = false)
        assertTrue(speech.head.done)
        assertEquals(1f, speech.head.light(speech.units.last()), .001f)
    }

    // ---- 一段话 ----------------------------------------------------------------------------------

    @Test fun thingsSaidCloseTogetherAreOnePassage() {
        val clock = Clock(SkydiveSpeech())
        val speech = clock.speech
        speech.say("a", "已经打开电池页。", more = false, now = clock.now)
        clock.until(1_600L)
        assertTrue(speech.say("b", "当前电量 82%", more = false, now = clock.now))
        assertEquals("已经打开电池页。当前电量 82%", speech.text)
        assertEquals(listOf("a", "b"), speech.parts.map { it.id })
        assertArrayEquals(intArrayOf(0, 8), speech.starts)
        // Without a stop between them, a breath.
        speech.say("c", "很够用", more = false, now = clock.now)
        assertEquals("已经打开电池页。当前电量 82%\u2002很够用", speech.text)
        assertEquals(" ", SpeechText.joint("Done.", "Next"))
    }

    @Test fun readingTimeRunsFromWhenAllOfItWasOut() {
        val clock = Clock(SkydiveSpeech())
        val speech = clock.speech
        speech.say("a", "已经打开电池页。", more = false, now = clock.now)
        val shown = clock.shown()
        assertEquals(shown + SpeechText.readingTime("已经打开电池页。"), speech.leavesAt())
        assertFalse(speech.gone(speech.leavesAt()))
        assertTrue(speech.gone(speech.leavesAt() + SkydiveLook.LEAVE_MS))
    }

    @Test fun anotherSentenceCatchesABubbleThatIsLeaving() {
        val clock = Clock(SkydiveSpeech())
        val speech = clock.speech
        speech.say("a", "已经打开电池页。", more = false, now = clock.now)
        clock.shown()
        clock.until(speech.leavesAt() + SkydiveLook.LEAVE_MS / 2)
        assertTrue("on its way out", speech.leavesAt() < clock.now)
        speech.say("b", "当前电量 82%", more = false, now = clock.now)
        assertTrue("and back", speech.leavesAt() > clock.now)
        assertEquals(2, speech.parts.size)
        // Dismissed, it can still be caught the same way.
        clock.shown()
        speech.dismiss(clock.now)
        assertEquals(clock.now, speech.leavesAt())
        speech.say("c", "很够用", more = false, now = clock.now)
        assertTrue(speech.leavesAt() > clock.now)
    }

    @Test fun oneThingSaidTwiceIsSaidOnce() {
        val speech = SkydiveSpeech()
        assertTrue(speech.say("a", "正在看", more = true, now = 1_000L))
        assertTrue(speech.say("a", "正在看耗电排行", more = false, now = 1_100L))
        // The spoken line comes round again under another id, or none.
        speech.say("b", "正在看耗电排行。", more = false, now = 1_300L)
        speech.say(null, "正在看耗电排行", more = false, now = 1_400L)
        assertEquals(1, speech.parts.size)
        assertFalse("nothing new", speech.say(speech.parts[0].id, "正在看耗电排行", more = false, now = 1_500L))
        // Still being said, and now under its final id.
        speech.say("p", "往下", more = true, now = 1_600L)
        speech.say("q", "往下找", more = false, now = 1_700L)
        assertEquals(listOf("正在看耗电排行", "往下找"), speech.parts.map { it.text })
    }

    @Test fun oneSentenceCanBeTakenBackOutOfAPassage() {
        val clock = Clock(SkydiveSpeech())
        val speech = clock.speech
        speech.say("a", "我来看看。", more = false, now = clock.now)
        clock.shown()
        speech.say("b", "地图今天", more = true, now = clock.now)
        clock.until(clock.now + 96)
        assertTrue("some of it is out: ${speech.read("b")}", speech.read("b") in .3f..4f)
        assertTrue(speech.drop("b", clock.now))
        assertEquals("我来看看。", speech.text)
        assertFalse(speech.drop("b", clock.now))
        assertTrue(speech.drop("a", clock.now))
        assertEquals("the last one takes the bubble along", clock.now, speech.leavesAt())
    }

    @Test fun aSentenceTheNetworkNeverFinishesDoesNotStay() {
        val speech = SkydiveSpeech()
        speech.say("a", "正在", more = true, now = 1_000L)
        assertEquals(11_000L, speech.leavesAt())
    }

    // ---- 断行 ------------------------------------------------------------------------------------

    private fun wide(text: String) = FloatArray(text.length) { SpeechText.weight(text[it]).coerceAtLeast(.3f) * 10f }

    private fun lines(flow: SpeechFlow, text: String) = List(flow.lines) { text.substring(flow.starts[it], flow.end(it)) }

    @Test fun aWholeSentenceComesOutInEvenLinesBrokenAfterItsStops() {
        val text = "当前电量 82%，还能用大约 7 小时。耗电最多的是地图，占了 22%。"
        val flow = SpeechFlow()
        flow.lay(text, wide(text), room = 200f, shown = 0, more = false)
        assertEquals(listOf("当前电量 82%，还能用大约 7 小时。", "耗电最多的是地图，占了 22%。"), lines(flow, text))
        assertTrue((0 until flow.lines).all { flow.width(it) <= 200f })
    }

    @Test fun wordsStayWholeAndNoStopOpensALine() {
        val latin = "Battery is at 82%, about 7 hours left. Maps used the most power today, then Chrome."
        val han = "正在看耗电排行，然后打开省电模式。"
        for (room in listOf(90f, 120f, 160f)) {
            val flow = SpeechFlow()
            flow.lay(latin, wide(latin), room, shown = 0, more = false)
            for (at in flow.starts.drop(1)) assertEquals(' ', latin[at - 1])
            val other = SpeechFlow()
            other.lay(han, wide(han), room, shown = 0, more = false)
            for (at in other.starts.drop(1)) assertFalse(SpeechText.isStop(han[at]))
        }
    }

    @Test fun whatIsOnScreenNeverChangesLine() {
        val flow = SpeechFlow()
        val at = IntArray(long.length) { -1 }
        for (n in 1..long.length) {
            val part = long.take(n)
            val shown = (n - 3).coerceAtLeast(0)
            flow.lay(part, wide(part), room = 180f, shown = shown, more = n < long.length)
            for (c in 0 until shown) {
                val line = flow.lineOf(c)
                if (at[c] < 0) at[c] = line
                assertEquals("character $c with $n heard", at[c], line)
            }
            for (line in 0 until flow.lines) assertTrue(flow.width(line) <= 180.01f)
        }
        assertTrue("${flow.lines} lines", flow.lines in 3..6)
    }

    @Test fun lineBreaksItWasGivenAreKept() {
        val text = "耗电排行\n地图 22%\n浏览器 15%"
        val flow = SpeechFlow()
        flow.lay(text, wide(text), room = 400f, shown = 0, more = false)
        assertEquals(listOf("耗电排行", "地图 22%", "浏览器 15%"), lines(flow, text).map { it.trim() })
    }

    // ---- 笔 --------------------------------------------------------------------------------------

    @Test fun thePenSlowsIntoBendsAndEasesOffAtTheEnds() {
        // A straight run, a tight turn, and a straight run back.
        val x = FloatArray(41) { if (it <= 20) it * 10f else (40 - it) * 10f }
        val y = FloatArray(41) { if (it <= 20) 0f else 10f }
        val v = PenPace.speeds(x, y, step = 10f, dp = 3f)
        assertTrue("slow at the turn", v[20] < v[10] * .7f)
        assertTrue("slow at both ends", v[0] < v[10] * .5f && v[40] < v[30] * .5f)
        val t = PenPace.times(v)
        assertEquals(0f, t.first(), 0f)
        assertEquals(1f, t.last(), 1e-5f)
        assertTrue(t.toList().zipWithNext().all { (a, b) -> b > a })
        assertTrue(PenPace.duration(5_000f, 3f) <= 640L)
    }
}
