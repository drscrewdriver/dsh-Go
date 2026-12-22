package io.github.ccch1mneyyy.dsh_app.phone.skydive

import org.junit.Assert.*
import org.junit.Test

class SkydiveAnnotationTest {
    @Test fun textStandsExactlyWhereItWasPutAndMovesOnlyToStayOnTheScreen() {
        val area = SkydiveLabelArea(24f, 54f, 316f, 520f)
        assertEquals(PlacementBox(110f, 280f, 230f, 320f), area.centred(170f, 300f, 120f, 40f))
        assertEquals(PlacementBox(24f, 54f, 144f, 94f), area.centred(2f, 54f, 120f, 40f))
        assertEquals(PlacementBox(196f, 480f, 316f, 520f), area.centred(320f, 520f, 120f, 40f))
        assertEquals(PlacementBox(24f, 262f, 316f, 520f), area.centred(170f, 500f, 292f, 258f))
    }

    /** Both edges of a note with no room to spare are its middle, one rounding apart: half the time the wrong way round. */
    @Test fun aNoteTooNarrowForItsInsetHangsFromItsMiddle() {
        val random = java.util.Random(7)
        var crossed = 0
        repeat(20_000) {
            val left = 20f + random.nextFloat() * 1_000f
            val width = 1f + random.nextFloat() * 120f
            val from = left + width / 2f
            val to = left + width - width / 2f
            if (from > to) crossed++
            assertEquals(from, inside(left, from, to), 0.01f)
        }
        assertTrue(crossed > 0)
        assertEquals(30f, inside(10f, 30f, 90f), 0f)
        assertEquals(90f, inside(200f, 30f, 90f), 0f)
    }

    @Test fun aDrawingKeepsEveryStrokeAndTheWordsOnItUntilItIsCleared() {
        var now = 0L
        val store = SkydiveAnnotationStore(clock = { now })
        fun apply(id: String, cmd: SkydiveCommand) = assertTrue(store.applyCommand(id, cmd, 480, 1056) is SkydiveAnnotationStore.ApplyResult.Ok)
        fun words() = store.snapshot().first.filterIsInstance<SkydiveAnnotationStore.DrawableItem.Label>().map { it.text }
        // Three thousand strokes, the first of them still there.
        for (i in 0 until 3_000) {
            apply("s$i", SkydiveCommand.DrawInk("s$i", "pen", "stroke", null, 3.0, listOf(SkydivePoint(10.0 + i % 400, 500.0), SkydivePoint(20.0 + i % 400, 510.0)), null))
        }
        assertEquals(3_000, store.count())
        assertEquals("s0", store.snapshot().first.first().id)
        store.clearAll()

        // Inside a box, before or after the box was drawn, the words stay; on their own they go once read.
        apply("early", SkydiveCommand.DrawLabel(null, SkydivePoint(130.0, 130.0), "先写的字", SkydiveCommandStyle()))
        apply("box", SkydiveCommand.DrawInk("box", "pen", "stroke", null, 3.0, listOf(SkydivePoint(100.0, 100.0), SkydivePoint(300.0, 100.0), SkydivePoint(300.0, 300.0), SkydivePoint(100.0, 300.0)), null))
        apply("late", SkydiveCommand.DrawLabel(null, SkydivePoint(200.0, 250.0), "后写的字", SkydiveCommandStyle()))
        assertFalse((store.snapshot().first.last() as SkydiveAnnotationStore.DrawableItem.Label).written)
        apply("pen", SkydiveCommand.DrawInk(null, "text1", "stroke", null, null, listOf(SkydivePoint(200.0, 200.0)), "笔写的字"))
        assertTrue((store.snapshot().first.last() as SkydiveAnnotationStore.DrawableItem.Label).written)
        apply("loose", SkydiveCommand.DrawLabel(null, SkydivePoint(200.0, 800.0), "旁白", SkydiveCommandStyle()))
        now += 60_000L
        assertTrue(store.expire(now))
        assertEquals(listOf("先写的字", "后写的字", "笔写的字"), words())
        now += 3_600_000L
        assertFalse(store.expire(now))

        // Rub the box out and its words follow it.
        apply("rub", SkydiveCommand.DrawInk(null, "eraser", "stroke", null, 6.0, listOf(SkydivePoint(300.0, 100.0)), null))
        assertEquals(3, words().size)
        now += 2_000L
        assertTrue(store.expire(now))
        assertEquals(emptyList<String>(), words())
    }

    @Test fun everyColourTheModelMayAskForHasATone() {
        val theme = 0xFF4B67B4.toInt()
        val steps = intArrayOf(0, 1, 2, 64, 127, 128, 200, 254, 255)
        for (r in steps) for (g in steps) for (b in steps) for (a in intArrayOf(0, 128, 255)) {
            val color = (a shl 24) or (r shl 16) or (g shl 8) or b
            SkydiveLook.tone(color, theme)
            SkydiveLook.mark(color)
        }
        // Black and white would vanish on a page of the same shade: the theme's colour stands in.
        assertEquals(theme, SkydiveLook.tone(0xFF000000.toInt(), theme))
        assertEquals(theme, SkydiveLook.tone(0xFFFFFFFF.toInt(), theme))
    }

    @Test fun unchangedPreviewNeedsNoRedrawAndMostRecentUpdateGetsPriority() {
        val store = SkydiveAnnotationStore()
        assertFalse(store.setPreviewLabel("none", "  "))
        assertTrue(store.setPreviewLabel("a", "正在"))
        assertFalse(store.setPreviewLabel("a", "正在 "))
        assertTrue(store.setPreviewLabel("b", "第二条"))
        assertFalse(store.removePreviewLabel("a"))
        assertEquals("b", store.snapshot().second?.commandId)
        assertTrue(store.setPreviewLabel("a", "正在定位"))
        assertEquals("a", store.snapshot().second?.commandId)
        store.applyCommand(
            "a", SkydiveCommand.DrawLabel(null, SkydivePoint(0.5, 0.5), "已定位"), 480, 1056,
        )
        assertNull(store.snapshot().second)
        assertEquals(1, store.count())
    }

    @Test fun finalCaptionContinuesLiveEntryAndExpiresWithoutResurrectingEarlierText() {
        var now = 100L
        val store = SkydiveAnnotationStore { now }
        store.setPreviewLabel("old", "旧")
        now += 10L
        store.setPreviewLabel("new", "请")
        val started = now
        now += 50L
        store.setPreviewLabel("new", "请看")
        now += 100L
        store.applyCommand(
            "new", SkydiveCommand.DrawLabel(null, SkydivePoint(40.0, 40.0), "请看这里", positioned = false),
            480, 1056,
        )
        val caption = store.snapshot().second!!
        assertEquals(started, caption.start)
        assertEquals("请看这里", caption.text)
        assertEquals(0, store.count())
        store.expire(now + 1_000L)
        assertSame(caption, store.snapshot().second)
        store.expire(caption.end)
        assertNull(store.snapshot().second)
        store.setPreviewLabel("orphan", "未完成")
        store.expire(now + 8_000L)
        assertNull(store.snapshot().second)
    }

    @Test fun replacementAtSameAnchorSupersedesOldExpiryAndPreservesGeometry() {
        var now = 100L
        val store = SkydiveAnnotationStore { now }
        // Clear of the card: words on it would stay as long as it does.
        val target = SkydivePoint(.8, .9)
        store.applyCommand("p", SkydiveCommand.DrawPlatter(null, SkydivePoint(.2, .3), null, null, positioned = false), 480, 1056)
        store.applyCommand("a", SkydiveCommand.DrawLabel("a", target, "旧"), 480, 1056)
        val old = store.snapshot().first.last() as SkydiveAnnotationStore.DrawableItem.Label
        now += 500L
        store.applyCommand("b", SkydiveCommand.DrawLabel("b", target, "新"), 480, 1056)
        val new = store.snapshot().first.last() as SkydiveAnnotationStore.DrawableItem.Label
        assertFalse(store.expire(old.end))
        assertEquals(2, store.count())
        assertTrue(store.expire(new.end))
        assertTrue(store.snapshot().first.single() is SkydiveAnnotationStore.DrawableItem.Rect)
    }

    @Test fun drawingColorParserMatchesPaletteAndHexFormats() {
        assertEquals(0xFFEF4444.toInt(), SkydiveAnnotationStore.parseDrawingColor(" RED "))
        assertEquals(0xFF22C55E.toInt(), SkydiveAnnotationStore.parseDrawingColor("green"))
        assertEquals(0x00000000, SkydiveAnnotationStore.parseDrawingColor("transparent"))
        assertEquals(0xFFAABBCC.toInt(), SkydiveAnnotationStore.parseDrawingColor("#abc"))
        assertEquals(0x44112233, SkydiveAnnotationStore.parseDrawingColor("#1234"))
        assertEquals(0xFF112233.toInt(), SkydiveAnnotationStore.parseDrawingColor("#112233"))
        assertEquals(0x44112233, SkydiveAnnotationStore.parseDrawingColor("#11223344"))
        assertEquals(SkydiveAnnotationStore.DEFAULT_COLOR_ARGB, SkydiveAnnotationStore.parseDrawingColor("bogus"))
    }

    @Test fun aPageTakesAsManyAsAreDrawnAndSupportsEraserAndStreamingPreviews() {
        val store = SkydiveAnnotationStore()
        for (i in 1..140) {
            val res = store.applyCommand(
                commandId = "c_$i",
                cmd = SkydiveCommand.DrawLabel(id = null, at = SkydivePoint(i / 150.0, 0.3), text = "item-$i"),
                wireW = 480,
                wireH = 1056,
            )
            assertTrue(res is SkydiveAnnotationStore.ApplyResult.Ok)
        }
        assertEquals(140, store.count())
        val (items, _) = store.snapshot()
        assertEquals("item-1", (items.first() as SkydiveAnnotationStore.DrawableItem.Label).text)
        assertEquals("item-140", (items.last() as SkydiveAnnotationStore.DrawableItem.Label).text)

        store.clearAll()
        assertEquals(0, store.count())

        // Draw an ink stroke and erase it with eraser gesture.
        val penRes = store.applyCommand(
            commandId = "ink_1",
            cmd = SkydiveCommand.DrawInk(
                id = "s1",
                tool = "pen",
                gesture = "stroke",
                color = "orange",
                size = 5.0,
                points = listOf(SkydivePoint(100.0, 200.0), SkydivePoint(150.0, 220.0)),
                text = null,
            ),
            wireW = 480,
            wireH = 1056,
        )
        assertEquals(SkydiveAnnotationStore.ApplyResult.Ok(1, changed = true), penRes)

        // Non-drawing ink lift gesture is a no-op.
        val liftRes = store.applyCommand(
            commandId = "ink_lift",
            cmd = SkydiveCommand.DrawInk(
                id = null,
                tool = "pen",
                gesture = "lift",
                color = null,
                size = null,
                points = emptyList(),
                text = null,
            ),
            wireW = 480,
            wireH = 1056,
        )
        assertEquals(SkydiveAnnotationStore.ApplyResult.Ok(1, changed = false), liftRes)

        // Eraser sweeps through (105, 205) and removes the stroke.
        val eraseRes = store.applyCommand(
            commandId = "ink_erase",
            cmd = SkydiveCommand.DrawInk(
                id = null,
                tool = "eraser",
                gesture = "stroke",
                color = null,
                size = 24.0,
                points = listOf(SkydivePoint(105.0, 205.0)),
                text = null,
            ),
            wireW = 480,
            wireH = 1056,
        )
        assertEquals(SkydiveAnnotationStore.ApplyResult.Ok(0, changed = true), eraseRes)

        // Streaming preview updates in place and clears when finalized or cancelled.
        store.setPreviewLabel("pv_1", "正在")
        store.setPreviewLabel("pv_1", "正在定位按钮")
        assertEquals("正在定位按钮", store.snapshot().second?.text)
        assertTrue(store.removePreviewLabel("pv_1"))
        assertNull(store.snapshot().second)
    }

    @Test fun coordinateMappingHandlesNormalizedAndWirePixelSpaces() {
        val (nx, ny) = SkydiveAnnotationStore.mapToView(
            pt = SkydivePoint(0.5, 0.25),
            normalized = true,
            wireW = 480,
            wireH = 1056,
            viewW = 1260f,
            viewH = 2800f,
        )
        assertEquals(630f, nx, 0.01f)
        assertEquals(700f, ny, 0.01f)

        val (px, py) = SkydiveAnnotationStore.mapToView(
            pt = SkydivePoint(240.0, 528.0),
            normalized = false,
            wireW = 480,
            wireH = 1056,
            viewW = 1260f,
            viewH = 2800f,
        )
        assertEquals(630f, px, 0.01f)
        assertEquals(1400f, py, 0.01f)
    }

    @Test fun decoupledNormalizedCenterAndPixelRadiusMapAccuratelyAcrossViewResolutions() {
        val store = SkydiveAnnotationStore()
        // Normalized center (0.5, 0.5) with wire-pixel radius 40.0 on 480x1056 stream (R10).
        val res = store.applyCommand(
            commandId = "c_mixed",
            cmd = SkydiveCommand.DrawCircle(
                id = "mixed_circle",
                center = SkydivePoint(0.5, 0.5),
                radius = 40.0,
            ),
            wireW = 480,
            wireH = 1056,
        )
        assertEquals(SkydiveAnnotationStore.ApplyResult.Ok(1, changed = true), res)
        val circle = store.snapshot().first.single() as SkydiveAnnotationStore.DrawableItem.Circle
        assertTrue(circle.normalizedCenter)
        assertFalse(circle.normalizedRadius)

        val (cx, cy) = SkydiveAnnotationStore.mapToView(
            pt = circle.center,
            normalized = circle.normalizedCenter,
            wireW = 480,
            wireH = 1056,
            viewW = 1260f,
            viewH = 2800f,
        )
        val rPx = SkydiveAnnotationStore.mapRadiusToView(
            radius = circle.radius,
            normalizedRadius = circle.normalizedRadius,
            wireW = 480,
            wireH = 1056,
            viewW = 1260f,
            viewH = 2800f,
        )
        // scale = min(1260/480=2.625, 2800/1056=2.6515) = 2.625 -> 40 * 2.625 = 105.0 (NOT 40 * 1260!).
        assertEquals(630f, cx, 0.01f)
        assertEquals(1400f, cy, 0.01f)
        assertEquals(105.0f, rPx, 0.05f)

        // Normalized radius 0.1 scales by min(viewW, viewH) = 1260 -> 126.0.
        val normR = SkydiveAnnotationStore.mapRadiusToView(
            radius = 0.1,
            normalizedRadius = true,
            wireW = 480,
            wireH = 1056,
            viewW = 1260f,
            viewH = 2800f,
        )
        assertEquals(126.0f, normR, 0.05f)
    }

    @Test fun aStrokeKeepsEveryPointTextIsCappedAndTheEraserFiltersByBox() {
        val store = SkydiveAnnotationStore()
        // However long the stroke, it is drawn to its end.
        val hugePoints = (0 until 900).map { i -> SkydivePoint(10.0 + i * 0.2, 20.0) }
        val polyRes = store.applyCommand(
            commandId = "p_huge",
            cmd = SkydiveCommand.DrawPolyline(id = "huge", points = hugePoints),
            wireW = 480,
            wireH = 1056,
        )
        assertTrue(polyRes is SkydiveAnnotationStore.ApplyResult.Ok)
        val poly = store.snapshot().first.single() as SkydiveAnnotationStore.DrawableItem.Polyline
        assertEquals(900, poly.points.size)

        // R11: 900-char label truncated to MAX_TEXT_CHARS (512).
        val farLabelRes = store.applyCommand(
            commandId = "l_huge",
            cmd = SkydiveCommand.DrawLabel(id = "far_lbl", at = SkydivePoint(400.0, 900.0), text = "A".repeat(900)),
            wireW = 480,
            wireH = 1056,
        )
        assertTrue(farLabelRes is SkydiveAnnotationStore.ApplyResult.Ok)
        val lbl = store.snapshot().first.last() as SkydiveAnnotationStore.DrawableItem.Label
        assertEquals(SkydiveAnnotationStore.MAX_TEXT_CHARS, lbl.text.length)

        // Lock-free bbox-filtered eraser near (12, 20) removes polyline while keeping distant label at (400, 900).
        val eraseRes = store.applyCommand(
            commandId = "e_1",
            cmd = SkydiveCommand.DrawInk(
                id = null,
                tool = "eraser",
                gesture = "stroke",
                color = null,
                size = 20.0,
                points = (0 until 250).map { SkydivePoint(12.0, 20.0) },
                text = null,
            ),
            wireW = 480,
            wireH = 1056,
        )
        assertEquals(SkydiveAnnotationStore.ApplyResult.Ok(1, changed = true), eraseRes)
        assertEquals("far_lbl", store.snapshot().first.single().id)
    }

    @Test fun identicalAnchoredCalloutsRefreshInPlaceWithoutStackingDuplicates() {
        var now = 1_000L
        val store = SkydiveAnnotationStore { now }
        store.applyCommand(
            "lbl_1",
            SkydiveCommand.DrawLabel(id = "a", at = SkydivePoint(0.2, 0.3), text = "点击这里！"),
            480,
            1056,
        )
        val first = store.snapshot().first.single() as SkydiveAnnotationStore.DrawableItem.Label
        now += 900L
        // Different id and slightly shifted anchor, same normalized text within 3500ms -> updates in place.
        store.applyCommand(
            "lbl_2",
            SkydiveCommand.DrawLabel(id = "b", at = SkydivePoint(0.24, 0.32), text = "点击这里"),
            480,
            1056,
        )
        assertEquals(1, store.count())
        val updated = store.snapshot().first.single() as SkydiveAnnotationStore.DrawableItem.Label
        assertEquals("preserves original start so bubble does not flash", first.start, updated.start)
        assertEquals(SkydivePoint(0.24, 0.32), updated.at)
        assertTrue("extends reading lifetime on refresh", updated.end > first.end)
    }

    @Test fun theSameWordsInTwoPlacesAreTwoNotes() {
        val store = SkydiveAnnotationStore { 1_000L }
        for ((id, x) in listOf("a" to .2, "b" to .8, "c" to .5)) {
            store.applyCommand(id, SkydiveCommand.DrawLabel(id, SkydivePoint(x, .3), "这里"), 480, 1056)
        }
        assertEquals(3, store.count())
    }

    @Test fun aNoteAboutSomethingStandsBesideItAndLeavesItsSideOnlyForAReason() {
        val area = SkydiveLabelArea(24f, 80f, 1056f, 2200f)
        val row = PlacementBox(60f, 900f, 1020f, 1040f)
        val above = area.seat(row, 540f, 400f, 90f, gap = 30f, taken = emptyList(), clearance = 12f)
        assertEquals(SkydiveLabelArea.Side.ABOVE, above.side)
        assertEquals(row.top - 30f, above.box.bottom, .1f)
        assertEquals(540f, above.box.centerX, .1f)
        // No room above: below. Once there it stays, even when above frees up.
        val high = PlacementBox(60f, 100f, 1020f, 240f)
        assertEquals(SkydiveLabelArea.Side.BELOW, area.seat(high, 540f, 400f, 90f, 30f, emptyList(), 12f).side)
        assertEquals(SkydiveLabelArea.Side.BELOW, area.seat(row, 540f, 400f, 90f, 30f, emptyList(), 12f, keep = SkydiveLabelArea.Side.BELOW).side)
    }

    @Test fun anyNumberOfNotesAboutOneThingFindRoomWithoutCoveringItOrEachOther() {
        val area = SkydiveLabelArea(24f, 80f, 1056f, 2200f)
        val target = PlacementBox(500f, 960f, 580f, 1040f)
        val placed = ArrayList<PlacementBox>()
        repeat(14) { i ->
            val box = area.seat(target, 540f, 220f, 64f, gap = 48f, taken = placed, clearance = 12f).box
            assertTrue("$i on the screen", box.left >= area.left && box.top >= area.top && box.right <= area.right + .1f && box.bottom <= area.bottom + .1f)
            assertEquals("$i off the target", 0f, box.overlapArea(target), .01f)
            for (other in placed) assertEquals("$i off the others", 0f, box.overlapArea(other), .01f)
            placed += box
        }
    }

    @Test fun theCaptionRestsAtTheBottomAndStepsOverOnlyWhatIsThere() {
        fun seat(vararg busy: PlacementBox) = CaptionSeat.bottom(rest = 2_000f, height = 100f, left = 200f, right = 900f, ceiling = 400f, busy = busy.toList(), gap = 20f)
        assertEquals(2_000f, seat(), 0f)
        assertEquals(2_000f, seat(PlacementBox(0f, 500f, 1_000f, 1_700f)), 0f)
        assertEquals(2_000f, seat(PlacementBox(0f, 1_900f, 150f, 2_000f)), 0f)
        // Over a tapped row, then over the note standing above that row too.
        assertEquals(1_880f, seat(PlacementBox(100f, 1_900f, 1_000f, 1_980f)), 0f)
        assertEquals(1_730f, seat(PlacementBox(100f, 1_900f, 1_000f, 1_980f), PlacementBox(300f, 1_750f, 600f, 1_850f)), 0f)
        // Nowhere to go: it would rather stay than climb over the whole page.
        assertEquals(2_000f, seat(PlacementBox(0f, 420f, 1_000f, 2_000f)), 0f)
    }

    @Test fun anchoredStreamingCalloutGrowsInPlaceAndFinalizesWithoutFlash() {
        var now = 2_000L
        val store = SkydiveAnnotationStore { now }
        assertTrue(store.upsertStreamingCallout("cmd_stream", SkydivePoint(0.4, 0.5), "正在", textStyle = "title"))
        val first = store.snapshot().first.single() as SkydiveAnnotationStore.DrawableItem.Label
        assertTrue(first.streaming)
        assertEquals("title", first.textStyle)
        assertEquals(2_000L, first.start)

        now += 150L
        assertTrue(store.upsertStreamingCallout("cmd_stream", SkydivePoint(0.4, 0.5), "正在定位按钮", textStyle = "title"))
        val second = store.snapshot().first.single() as SkydiveAnnotationStore.DrawableItem.Label
        assertEquals(1, store.count())
        assertEquals(2_000L, second.start)
        assertEquals("正在定位按钮", second.text)

        now += 200L
        val res = store.applyCommand(
            "cmd_stream",
            SkydiveCommand.DrawLabel(
                id = "lbl_final",
                at = SkydivePoint(0.4, 0.5),
                text = "正在定位按钮！",
                style = SkydiveCommandStyle(color = "cyan", textStyle = "title"),
            ),
            480,
            1056,
        )
        assertTrue(res is SkydiveAnnotationStore.ApplyResult.Ok)
        assertEquals(1, store.count())
        val finalized = store.snapshot().first.single() as SkydiveAnnotationStore.DrawableItem.Label
        assertFalse(finalized.streaming)
        assertEquals("preserves streaming start on finalize", 2_000L, finalized.start)
        assertEquals(CalloutTypography.TITLE, classifyCalloutTypography(finalized.textStyle))
        assertEquals(CalloutTypography.MONO, classifyCalloutTypography("code"))
        assertEquals(CalloutTypography.CAPTION, classifyCalloutTypography("footnote"))

        // Cancelling an active streaming callout removes it cleanly.
        assertTrue(store.upsertStreamingCallout("cmd_cancel", SkydivePoint(0.6, 0.6), "临时"))
        assertEquals(2, store.count())
        assertTrue(store.cancelStreamingCallout("cmd_cancel"))
        assertEquals(1, store.count())
    }

    @Test fun tolerantInkToolsPlatterDurationAndDrawAngleWorkAndEraseCleanly() {
        var now = 3_000L
        val store = SkydiveAnnotationStore { now }

        // Platter preserves size/fill and relaxes reading time up to 14s for structured cards.
        val longCard = "步骤一：打开设置\n步骤二：进入电池与性能\n" + "详细说明内容".repeat(35)
        store.applyCommand(
            "p_card",
            SkydiveCommand.DrawPlatter(
                id = "card_1",
                at = SkydivePoint(0.5, 0.4),
                size = SkydiveSize(0.7, 0.25),
                text = longCard,
                style = SkydiveCommandStyle(fill = "#1E293B", color = "#38BDF8", textStyle = "mono"),
            ),
            480,
            1056,
        )
        val platter = store.snapshot().first.single() as SkydiveAnnotationStore.DrawableItem.Label
        assertTrue(platter.isPlatter)
        assertEquals(0xFF1E293B.toInt(), platter.fillColor)
        assertEquals("mono", platter.textStyle)
        assertEquals(SkydiveSize(0.7, 0.25), platter.preferredSize)
        assertTrue(platter.end - platter.start in 10_000L..14_000L)

        // Tolerant ink tools: highlighter -> pen2, dashed -> pen3, arrow -> arrowEnd, laser -> auto-TTL, unanchored text -> caption.
        store.applyCommand("hi", SkydiveCommand.DrawInk(null, "highlighter", "stroke", "yellow", 6.0, listOf(SkydivePoint(0.1, 0.2), SkydivePoint(0.4, 0.2)), null), 480, 1056)
        store.applyCommand("da", SkydiveCommand.DrawInk(null, "dashed", "stroke", "cyan", 4.0, listOf(SkydivePoint(0.1, 0.3), SkydivePoint(0.4, 0.3)), null), 480, 1056)
        store.applyCommand("ar", SkydiveCommand.DrawInk(null, "arrow", "stroke", "green", 4.0, listOf(SkydivePoint(0.1, 0.4), SkydivePoint(0.4, 0.4)), null), 480, 1056)
        store.applyCommand("la", SkydiveCommand.DrawInk(null, "laser", "stroke", "red", 4.0, listOf(SkydivePoint(0.1, 0.5), SkydivePoint(0.4, 0.5)), null), 480, 1056)
        val unanchoredTextRes = store.applyCommand("ut", SkydiveCommand.DrawInk(null, "text", "stroke", "white", null, emptyList(), "无坐标也能成功"), 480, 1056)
        assertTrue(unanchoredTextRes is SkydiveAnnotationStore.ApplyResult.Ok)
        assertEquals("无坐标也能成功", store.snapshot().second?.text)

        val polys = store.snapshot().first.filterIsInstance<SkydiveAnnotationStore.DrawableItem.Polyline>()
        assertEquals(listOf("pen2", "pen3", "pen", "laser"), polys.map { it.tool })
        assertTrue(polys[2].arrowEnd)
        assertNotNull(polys[3].expiresAtMs)

        // Laser stroke expires cleanly after LASER_TTL_MS.
        assertTrue(store.expire(now + SkydiveAnnotationStore.LASER_TTL_MS + 10L))
        assertFalse(store.snapshot().first.any { it is SkydiveAnnotationStore.DrawableItem.Polyline && it.tool == "laser" })

        // DrawAngle parses & erases cleanly.
        val angRes = store.applyCommand(
            "ang_1",
            SkydiveCommand.DrawAngle(
                id = "a1",
                vertex = SkydivePoint(200.0, 400.0),
                from = SkydivePoint(300.0, 400.0),
                to = SkydivePoint(200.0, 300.0),
                radius = 40.0,
                startDegrees = null,
                endDegrees = null,
                label = "90°",
            ),
            480,
            1056,
        )
        assertTrue(angRes is SkydiveAnnotationStore.ApplyResult.Ok)
        val angle = store.snapshot().first.filterIsInstance<SkydiveAnnotationStore.DrawableItem.Angle>().single()
        assertEquals("90°", angle.label)
        store.applyCommand("er", SkydiveCommand.DrawInk(null, "eraser", "stroke", null, 24.0, listOf(SkydivePoint(200.0, 400.0)), null), 480, 1056)
        assertTrue(store.snapshot().first.none { it is SkydiveAnnotationStore.DrawableItem.Angle })
    }
}
