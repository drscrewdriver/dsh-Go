package io.github.ccch1mneyyy.dsh_app.phone.skydive

import org.junit.Assert.*
import org.junit.Test

class SkydiveGeometryTest {
    @Test fun computeStreamSizeMatchesExactSpecVectors() {
        assertEquals(StreamSize(480, 1056), computeStreamSize(1440, 3168, 1056))
        assertEquals(StreamSize(1056, 480), computeStreamSize(3168, 1440, 1056))
        assertEquals(StreamSize(464, 1056), computeStreamSize(1080, 2400, 1056))
        assertEquals(StreamSize(592, 1056), computeStreamSize(1080, 1920, 1056))
        assertEquals(StreamSize(464, 1056), computeStreamSize(1260, 2800, 1056))
        assertEquals(StreamSize(0, 0), computeStreamSize(0, 1080))
        assertEquals(StreamSize(0, 0), computeStreamSize(1080, -1))
        assertEquals(StreamSize(16, 16), computeStreamSize(10, 10))
    }

    @Test fun geometrySnapshotAndTrackerMapAndUpdateSafely() {
        val snap = GeometrySnapshot(wireW = 480, wireH = 1056, videoW = 960, videoH = 2112)
        assertEquals(480 to 1056, snap.mapPoint(240.0, 528.0))
        assertEquals(0 to 0, snap.mapPoint(-10.0, Double.NaN))
        assertEquals(959 to 2111, snap.mapPoint(9999.0, 9999.0))
        assertEquals(20.0 to -40.0, snap.mapDelta(10.0, -20.0))
        assertEquals(0.0 to 0.0, snap.mapDelta(Double.POSITIVE_INFINITY, Double.NaN))

        val tracker = GeometryTracker(GeometrySnapshot.passthrough(480, 1056))
        tracker.updateVideoSize(1056, 480)
        val rotated = tracker.load()
        assertEquals(1056, rotated.wireW)
        assertEquals(480, rotated.wireH)
        assertEquals(1056, rotated.videoW)
        assertEquals(480, rotated.videoH)
        assertEquals(1L, rotated.rotationEpoch)
    }

    @Test fun cursorTrackingMoveClickAndRelativeClamping() {
        val tracker = GeometryTracker(GeometrySnapshot.passthrough(480, 1056))
        val planner = SkydiveActionPlanner(tracker)

        // Default cursor starts at center (240, 528).
        assertEquals(listOf(ResolvedAction.Tap(240, 528)), planner.plan(SkydiveCommand.Click("left", null, null)))

        // Move while not dragging updates cursor without touching screen.
        assertEquals(
            listOf(ResolvedAction.Hover(120, 300)),
            planner.plan(SkydiveCommand.Move(SkydiveCoord.Absolute(120.0), SkydiveCoord.Absolute(300.0))),
        )
        assertEquals(listOf(ResolvedAction.Tap(120, 300)), planner.plan(SkydiveCommand.Click("left", null, null)))

        // Relative move clamps within [0, wireW-1] x [0, wireH-1].
        assertEquals(
            listOf(ResolvedAction.Hover(0, 1055)),
            planner.plan(SkydiveCommand.Move(SkydiveCoord.Relative(-500.0), SkydiveCoord.Relative(9000.0))),
        )
        assertEquals(listOf(ResolvedAction.Tap(0, 1055)), planner.plan(SkydiveCommand.Click(null, null, null)))

        planner.reset()
        assertEquals(listOf(ResolvedAction.Tap(240, 528)), planner.plan(SkydiveCommand.Click("left", null, null)))
    }

    @Test fun edgeGestureDetectionAndNormalDragFallback() {
        val tracker = GeometryTracker(GeometrySnapshot.passthrough(500, 1000))
        val planner = SkydiveActionPlanner(tracker)

        // Left-edge swipe right -> back_left, then ignore trailing move & release.
        assertEquals(
            listOf(ResolvedAction.NoOp),
            planner.plan(SkydiveCommand.Drag(SkydiveCoord.Absolute(10.0), SkydiveCoord.Absolute(500.0))),
        )
        assertEquals(
            listOf(ResolvedAction.SystemGesture("back_left")),
            planner.plan(SkydiveCommand.Move(SkydiveCoord.Absolute(80.0), SkydiveCoord.Absolute(510.0))),
        )
        assertEquals(
            listOf(ResolvedAction.NoOp),
            planner.plan(SkydiveCommand.Move(SkydiveCoord.Absolute(150.0), SkydiveCoord.Absolute(510.0))),
        )
        assertEquals(listOf(ResolvedAction.NoOp), planner.plan(SkydiveCommand.Release))

        // Right-edge swipe left -> back_right.
        planner.plan(SkydiveCommand.Drag(SkydiveCoord.Absolute(490.0), SkydiveCoord.Absolute(500.0)))
        assertEquals(
            listOf(ResolvedAction.SystemGesture("back_right")),
            planner.plan(SkydiveCommand.Move(SkydiveCoord.Absolute(400.0), SkydiveCoord.Absolute(500.0))),
        )
        planner.plan(SkydiveCommand.Release)

        // Bottom-edge swipe up -> home.
        planner.plan(SkydiveCommand.Drag(SkydiveCoord.Absolute(250.0), SkydiveCoord.Absolute(960.0)))
        assertEquals(
            listOf(ResolvedAction.SystemGesture("home")),
            planner.plan(SkydiveCommand.Move(SkydiveCoord.Absolute(250.0), SkydiveCoord.Absolute(840.0))),
        )
        planner.plan(SkydiveCommand.Release)

        // Top-edge swipe down -> notifications.
        planner.plan(SkydiveCommand.Drag(SkydiveCoord.Absolute(250.0), SkydiveCoord.Absolute(20.0)))
        assertEquals(
            listOf(ResolvedAction.SystemGesture("notifications")),
            planner.plan(SkydiveCommand.Move(SkydiveCoord.Absolute(250.0), SkydiveCoord.Absolute(150.0))),
        )
        planner.plan(SkydiveCommand.Release)

        // Edge drag released without crossing threshold -> deferred TouchDown(start) + TouchUp(cur).
        planner.plan(SkydiveCommand.Drag(SkydiveCoord.Absolute(10.0), SkydiveCoord.Absolute(500.0)))
        assertEquals(
            listOf(ResolvedAction.TouchDown(10, 500), ResolvedAction.TouchUp(10, 500)),
            planner.plan(SkydiveCommand.Release),
        )

        // Edge drag moving diagonally beyond 0.15 off-axis -> falls back to normal drag.
        planner.plan(SkydiveCommand.Drag(SkydiveCoord.Absolute(10.0), SkydiveCoord.Absolute(500.0)))
        assertEquals(
            listOf(ResolvedAction.TouchDown(10, 500), ResolvedAction.TouchMove(30, 700)),
            planner.plan(SkydiveCommand.Move(SkydiveCoord.Absolute(30.0), SkydiveCoord.Absolute(700.0))),
        )
        assertEquals(listOf(ResolvedAction.TouchUp(30, 700)), planner.plan(SkydiveCommand.Release))
    }

    @Test fun scrollFlingPinchLongPressAndKeys() {
        val tracker = GeometryTracker(GeometrySnapshot.passthrough(480, 1056))
        val planner = SkydiveActionPlanner(tracker)

        // Scroll inverts sign, uses easeOut + 75ms settleHoldMs to zero VelocityTracker fling, and adaptive duration.
        val scroll = planner.plan(
            SkydiveCommand.Scroll(
                dx = SkydiveCoord.Scalar(40.0),
                dy = SkydiveCoord.Scalar(200.0),
                x = SkydiveCoord.Absolute(240.0),
                y = SkydiveCoord.Absolute(500.0),
            ),
        )
        val swipeScroll = scroll.single() as ResolvedAction.Swipe
        assertEquals(240, swipeScroll.x0)
        assertEquals(500, swipeScroll.y0)
        assertEquals(200, swipeScroll.x1)
        assertEquals(300, swipeScroll.y1)
        assertTrue("adaptive scroll duration in 240..480 (${swipeScroll.durationMs})", swipeScroll.durationMs in 240L..480L)
        assertTrue(swipeScroll.easeOut)
        assertEquals(75L, swipeScroll.settleHoldMs)

        // Edge-avoiding scroll: cursor near top edge (y=60) + huge dy=900 shifts start into [0.18H, 0.82H] and clamps distance <= 0.62H.
        val edgeScroll = planner.plan(
            SkydiveCommand.Scroll(
                dx = SkydiveCoord.Scalar(0.0),
                dy = SkydiveCoord.Scalar(900.0),
                x = SkydiveCoord.Absolute(240.0),
                y = SkydiveCoord.Absolute(60.0),
            ),
        ).single() as ResolvedAction.Swipe
        val safeTop = Math.round(1056 * 0.18).toInt()
        val safeBottom = Math.round(1056 * 0.82).toInt()
        assertTrue("start shifts into safe band (${edgeScroll.y0})", edgeScroll.y0 in safeTop..safeBottom)
        assertTrue("end stays inside safe band (${edgeScroll.y1})", edgeScroll.y1 in safeTop..safeBottom)
        assertTrue("scroll distance clamped to <= 0.62H (${edgeScroll.y0 - edgeScroll.y1})", (edgeScroll.y0 - edgeScroll.y1) <= Math.round(1056 * 0.62) + 2)
        assertTrue(edgeScroll.easeOut)
        assertEquals(75L, edgeScroll.settleHoldMs)

        // Fling does NOT invert sign: default dy = -(1056 * 0.30) = -316.8 -> finger moves up, duration clamped to 180..360, settleHoldMs = 0.
        val fling = planner.plan(
            SkydiveCommand.Fling(
                x = SkydiveCoord.Absolute(240.0),
                y = SkydiveCoord.Absolute(600.0),
                dx = null,
                dy = null,
                durationMs = 50L, // clamped up to 180
            ),
        )
        assertEquals(
            listOf(ResolvedAction.Swipe(240, 600, 240, 283, durationMs = 180L, easeOut = true, settleHoldMs = 0L)),
            fling,
        )

        // Pinch defaults and clamping.
        val pinch = planner.plan(
            SkydiveCommand.Pinch(
                x = SkydiveCoord.Absolute(240.0),
                y = SkydiveCoord.Absolute(500.0),
                scale = 2.0,
                span = 120.0,
                durationMs = 900L, // clamped down to 600
            ),
        )
        assertEquals(
            listOf(ResolvedAction.Pinch(240, 500, startHalfSpan = 60.0f, endHalfSpan = 120.0f, durationMs = 600L)),
            pinch,
        )

        // LongPress default 650ms & clamp.
        assertEquals(
            listOf(ResolvedAction.LongPress(240, 500, 650L)),
            planner.plan(SkydiveCommand.LongPress(null, null, null)),
        )
        assertEquals(
            listOf(ResolvedAction.LongPress(240, 500, 100L)),
            planner.plan(SkydiveCommand.LongPress(null, null, 20L)),
        )

        // Key mapping and single-char fallback to Text.
        assertEquals(listOf(ResolvedAction.Key(66, "KEYCODE_ENTER")), planner.plan(SkydiveCommand.Press("Return")))
        assertEquals(listOf(ResolvedAction.Key(67, "KEYCODE_DEL")), planner.plan(SkydiveCommand.Press("Back_Space")))
        assertEquals(listOf(ResolvedAction.Key(19, "KEYCODE_DPAD_UP")), planner.plan(SkydiveCommand.Press("arrow-up")))
        assertEquals(listOf(ResolvedAction.Key(279, "KEYCODE_PASTE")), planner.plan(SkydiveCommand.Press("paste")))
        assertEquals(listOf(ResolvedAction.Text("a")), planner.plan(SkydiveCommand.Press("a")))
        assertEquals(listOf(ResolvedAction.Text("中")), planner.plan(SkydiveCommand.Press("中")))
        assertEquals(listOf(ResolvedAction.NoOp), planner.plan(SkydiveCommand.Press("ctrl+alt+del")))

        // Explicit gestures, sleep, stop, wait.
        assertEquals(listOf(ResolvedAction.SystemGesture("recents")), planner.plan(SkydiveCommand.Gesture("overview")))
        assertEquals(listOf(ResolvedAction.SystemGesture("back_right")), planner.plan(SkydiveCommand.Gesture("back")))
        assertEquals(listOf(ResolvedAction.Sleep(30_000L)), planner.plan(SkydiveCommand.Sleep(99_999.0)))
        assertEquals(listOf(ResolvedAction.NoOp), planner.plan(SkydiveCommand.Sleep(0.0)))
        assertEquals(listOf(ResolvedAction.Stop), planner.plan(SkydiveCommand.Stop))
        assertEquals(listOf(ResolvedAction.NoOp), planner.plan(SkydiveCommand.Wait))
    }

    @Test fun appAliasesResolveChineseEnglishAndDirectPackages() {
        assertEquals(listOf("com.android.settings"), SkydiveAppAliases.resolve("设置"))
        assertEquals(listOf("com.android.settings"), SkydiveAppAliases.resolve("Settings"))
        assertEquals(listOf("com.tencent.mm"), SkydiveAppAliases.resolve("微信"))
        assertEquals(listOf("com.tencent.mm"), SkydiveAppAliases.resolve("WeChat"))
        assertEquals(listOf("tv.danmaku.bili"), SkydiveAppAliases.resolve("B站"))
        assertEquals(listOf("com.example.custom_app"), SkydiveAppAliases.resolve("com.example.custom_app"))
        assertEquals(emptyList<String>(), SkydiveAppAliases.resolve("   "))
        assertEquals(emptyList<String>(), SkydiveAppAliases.resolve("nonexistent_app_xyz"))
    }
}
