package io.github.ccch1mneyyy.dsh_app.phone.skydive

import org.junit.Assert.*
import org.junit.Test

class SkydiveReconnectTest {
    @Test fun reconnectBackoffScheduleAndMaxAttempts() {
        val backoff = ReconnectBackoff()
        val expectedDelays = listOf(500L, 1_000L, 2_000L, 4_000L, 8_000L)
        expectedDelays.forEachIndexed { idx, expected ->
            val d = backoff.onDisconnect(nowMs = 1_000L + idx * 100L)
            assertTrue("attempt ${idx + 1} should retry", d.shouldRetry)
            assertEquals(expected, d.delayMs)
            assertEquals(idx + 1, d.attempt)
        }
        val giveUp = backoff.onDisconnect(nowMs = 5_000L)
        assertFalse(giveUp.shouldRetry)
        assertEquals(0L, giveUp.delayMs)
        assertEquals(5, giveUp.attempt)
    }

    @Test fun reconnectBackoffResetsOnlyAfterTenSecondsContinuousHealth() {
        val backoff = ReconnectBackoff()
        assertEquals(1, backoff.onDisconnect(1_000L).attempt)
        assertEquals(2, backoff.onDisconnect(2_000L).attempt)

        backoff.onConnected(nowMs = 3_000L)
        // Only 9.9s connected -> should NOT reset.
        assertFalse(backoff.checkHealthyReset(nowMs = 12_999L))
        assertEquals(2, backoff.currentAttempts())

        // Disconnect before 10s -> continues to attempt 3 (2000ms).
        val third = backoff.onDisconnect(nowMs = 12_999L)
        assertTrue(third.shouldRetry)
        assertEquals(3, third.attempt)
        assertEquals(2_000L, third.delayMs)

        // Now stay connected >= 10s -> resets cleanly to attempt 0, next drop starts at 500ms.
        backoff.onConnected(nowMs = 20_000L)
        assertTrue(backoff.checkHealthyReset(nowMs = 30_000L))
        assertEquals(0, backoff.currentAttempts())
        val fresh = backoff.onDisconnect(nowMs = 31_000L)
        assertTrue(fresh.shouldRetry)
        assertEquals(1, fresh.attempt)
        assertEquals(500L, fresh.delayMs)
    }

    @Test fun adaptiveBitrateDegradesThroughLadderWithCooldownAndRecovers() {
        val ctrl = AdaptiveBitrateController()
        assertEquals(2_500_000, ctrl.currentBitrateBps())

        // Single congested window holds (requires 2 consecutive).
        assertEquals(
            AdaptiveBitrateController.Adjustment.Hold,
            ctrl.observe(NetworkSample(rttMs = 320.0, fractionLost = 0.0)),
        )
        // Second congested window triggers step down to 1.5 Mbps.
        assertEquals(
            AdaptiveBitrateController.Adjustment.Decrease(1_500_000, 1),
            ctrl.observe(NetworkSample(rttMs = 100.0, fractionLost = 0.06)),
        )
        assertEquals(1_500_000, ctrl.currentBitrateBps())

        // 2 cooldown windows hold even under congestion.
        assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(450.0, 0.2)))
        assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(450.0, 0.2)))

        // Next 2 congested windows drop to 800 kbps.
        assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(350.0, 0.01)))
        assertEquals(
            AdaptiveBitrateController.Adjustment.Decrease(800_000, 2),
            ctrl.observe(NetworkSample(350.0, 0.01)),
        )

        // Cooldown (2) + 2 congested -> floor 500 kbps.
        repeat(2) { assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(500.0, 0.2))) }
        assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(500.0, 0.2)))
        assertEquals(
            AdaptiveBitrateController.Adjustment.Decrease(500_000, 3),
            ctrl.observe(NetworkSample(500.0, 0.2)),
        )

        // Already at floor -> never drops further.
        repeat(6) {
            assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(600.0, 0.5)))
        }
        assertEquals(500_000, ctrl.currentBitrateBps())

        // Intermediate sample resets healthy streak.
        repeat(4) {
            assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(60.0, 0.0)))
        }
        assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(200.0, 0.03)))

        // 5 consecutive healthy windows step up to 800 kbps.
        repeat(4) {
            assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(80.0, 0.005)))
        }
        assertEquals(
            AdaptiveBitrateController.Adjustment.Increase(800_000, 2),
            ctrl.observe(NetworkSample(80.0, 0.01)),
        )
        assertEquals(800_000, ctrl.currentBitrateBps())

        // 3 recover cooldown windows hold.
        repeat(3) {
            assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(40.0, 0.0)))
        }
        // 5 more healthy windows -> 1.5 Mbps.
        repeat(4) {
            assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(40.0, 0.0)))
        }
        assertEquals(
            AdaptiveBitrateController.Adjustment.Increase(1_500_000, 1),
            ctrl.observe(NetworkSample(40.0, 0.0)),
        )
    }

    @Test fun disconnectRecoverabilityClassification() {
        val recoverable = listOf(
            "webrtc_failed",
            "webrtc_disconnected_timeout",
            "datachannel_closed",
            "session_expired",
            "expired",
            "server_closed",
        )
        for (code in recoverable) {
            assertTrue("$code should be recoverable in interactive mode", isRecoverableDisconnect(code, once = false))
            assertFalse("$code must NOT reconnect in once=true mode", isRecoverableDisconnect(code, once = true))
        }

        val nonRecoverable = listOf(
            "unauthorized",
            "forbidden",
            "rate_limit_exceeded",
            "user_stopped",
            "screen_off",
            "safety_blocked",
            "hangup",
            "computer_stop",
            "timeout",
            "",
            null,
            "unknown_code",
        )
        for (code in nonRecoverable) {
            assertFalse("$code must never reconnect (once=false)", isRecoverableDisconnect(code, once = false))
            assertFalse("$code must never reconnect (once=true)", isRecoverableDisconnect(code, once = true))
        }
    }

    @Test fun transientDisconnectedClearsContinuousHealthClock() {
        val backoff = ReconnectBackoff()
        assertEquals(1, backoff.onDisconnect(1_000L).attempt)
        assertEquals(2, backoff.onDisconnect(2_000L).attempt)

        // Connected for 4s, then transient DISCONNECTED for 7s -> total 11s elapsed must NOT reset attempts (R13).
        backoff.onConnected(nowMs = 3_000L)
        assertFalse(backoff.checkHealthyReset(nowMs = 7_000L))
        backoff.onDisconnectedTransient()
        assertFalse(backoff.checkHealthyReset(nowMs = 14_000L))
        assertEquals(2, backoff.currentAttempts())

        // Re-entering CONNECTED starts a fresh 10s continuous-health window.
        backoff.onConnected(nowMs = 15_000L)
        assertFalse(backoff.checkHealthyReset(nowMs = 24_999L))
        assertTrue(backoff.checkHealthyReset(nowMs = 25_000L))
        assertEquals(0, backoff.currentAttempts())
    }

    @Test fun adaptiveBitrateRevertTierRestoresPreviousTierAndClearsCooldown() {
        val ctrl = AdaptiveBitrateController()
        val prevTier = ctrl.currentTierIndex()
        assertEquals(0, prevTier)
        assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(350.0, 0.0)))
        assertEquals(
            AdaptiveBitrateController.Adjustment.Decrease(1_500_000, 1),
            ctrl.observe(NetworkSample(350.0, 0.0)),
        )
        // Simulated encoder setParameters failure rolls back tier & cooldown (R16).
        ctrl.revertTier(prevTier)
        assertEquals(2_500_000, ctrl.currentBitrateBps())
        assertEquals(0, ctrl.currentTierIndex())
        // Without cooldown blocking, next 2 congested windows can retry stepping down immediately.
        assertEquals(AdaptiveBitrateController.Adjustment.Hold, ctrl.observe(NetworkSample(350.0, 0.0)))
        assertEquals(
            AdaptiveBitrateController.Adjustment.Decrease(1_500_000, 1),
            ctrl.observe(NetworkSample(350.0, 0.0)),
        )
    }

    @Test fun transportCoordinatorGuardsGraceRecoveryReplacementDisconnectAndInFlightStop() {
        val coord = SkydiveTransportCoordinator<String>()
        val backoff = ReconnectBackoff()

        // Publish peer1 (gen 1).
        val gen1 = coord.registerInFlight("peer1")!!
        assertEquals(SkydiveTransportCoordinator.PublishResult.Published<String>(null), coord.publishInFlight("peer1", gen1))
        assertTrue(coord.onConnected("peer1", gen1, nowMs = 1_000L, backoff = backoff))

        // R4: DISCONNECTED starts grace timer, CONNECTED cancels it -> stale grace timeout is ignored.
        val grace1 = coord.onDisconnectedTransient("peer1", gen1, backoff)!!
        assertTrue(coord.onConnected("peer1", gen1, nowMs = 5_000L, backoff = backoff))
        assertEquals(
            SkydiveTransportCoordinator.DisconnectAction.Ignore,
            coord.requestDisconnect("peer1", gen1, "webrtc_disconnected_timeout", null, recoverable = true, requireGraceGen = grace1),
        )
        assertTrue(coord.isCurrent("peer1", gen1))

        // R5: Peer1 fails -> enters reconnecting; peer2 is published and fails before finishReconnectAttempt().
        val start = coord.requestDisconnect("peer1", gen1, "webrtc_failed", "boom", recoverable = true)
        assertEquals(
            SkydiveTransportCoordinator.DisconnectAction.StartReconnectWorker("webrtc_failed", "boom", "peer1"),
            start,
        )
        assertFalse(coord.isCurrent("peer1", gen1))

        val gen2 = coord.registerInFlight("peer2")!!
        assertEquals(SkydiveTransportCoordinator.PublishResult.Published<String>(null), coord.publishInFlight("peer2", gen2))
        // Peer2 fails while reconnecting == true -> deferred instead of dropped.
        assertEquals(
            SkydiveTransportCoordinator.DisconnectAction.DeferredToActiveReconnect,
            coord.requestDisconnect("peer2", gen2, "datachannel_closed", "closed", recoverable = true),
        )
        val finish = coord.finishReconnectAttempt(gen2) { isRecoverableDisconnect(it, once = false) }
        assertEquals(
            SkydiveTransportCoordinator.ReconnectFinish.RetryImmediately("datachannel_closed", "closed", "peer2"),
            finish,
        )

        // R6: Register peer3 in-flight (mid-ICE/HTTP) while peer2 is gone, then stop -> detaches in-flight peer3.
        val gen3 = coord.registerInFlight("peer3")!!
        val gen4 = coord.registerInFlight("peer4")!!
        assertTrue(gen4 > gen3)
        val (oldActive, oldInFlight) = coord.markStoppedAndDetachAll()
        assertNull(oldActive)
        assertEquals("peer4", oldInFlight)
        assertNull(coord.registerInFlight("peer5"))
    }

    @Test fun commandBatchAbortsRemainingCommandsWhenConfirmDeniedOrTimedOut() {
        val gate = SkydiveConfirmGate()
        val executedIds = mutableListOf<String>()
        var ackedResults: List<SkydiveCommandResult>? = null

        val updates = listOf(
            SkydiveCommandUpdate("ready", "c_cfm", null, SkydiveCommand.Confirm("确认支付？")),
            SkydiveCommandUpdate("ready", "c_click", null, SkydiveCommand.Click("left", SkydiveCoord.Absolute(10.0), SkydiveCoord.Absolute(20.0))),
            SkydiveCommandUpdate("ready", "c_text", null, SkydiveCommand.Text("123456")),
        )
        val stamped = gate.stampBatchAndApplyCancellations(updates)

        runSkydiveCommandBatch(
            stampedUpdates = stamped,
            confirmGate = gate,
            confirmTimeoutMs = 5_000L,
            isTransportCurrent = { true },
            isSafetyPaused = { false },
            sampleEnvironment = { false to "com.example.shop" },
            onConfirmRequest = { cmdId, _ ->
                // User denies the confirm prompt.
                gate.resolve(cmdId, approved = false)
            },
            onConfirmResolved = { _, _, _ -> },
            onTaskTitle = {},
            onDrawingCommand = { _, _ -> null },
            onExecuteActionCommand = { upd, _, _, locked, topPkg ->
                executedIds += upd.commandId
                BatchActionOutcome(null, locked, topPkg, false)
            },
            onEmitAction = { _, _, _, _, _, _ -> },
            onSendAck = { ackedResults = it },
            onTerminalStopOrHangup = { _, _ -> fail("should not terminate") },
        )

        // R2: Neither click nor text executed after denied confirm; all 3 ACKed as failed("denied").
        assertTrue("subsequent commands must NOT execute after denied confirm", executedIds.isEmpty())
        val results = ackedResults!!
        assertEquals(3, results.size)
        assertEquals(listOf("c_cfm", "c_click", "c_text"), results.map { it.commandId })
        assertTrue(results.all { it.status == "failed" && it.code == "denied" })
    }

    @Test fun commandBatchForcesEnvironmentResampleAfterConfirmApproved() {
        val gate = SkydiveConfirmGate()
        var foregroundAtAction: String? = null
        var approved = false
        var sampleCount = 0

        val updates = listOf(
            SkydiveCommandUpdate("ready", "c_cfm", null, SkydiveCommand.Confirm("继续？")),
            SkydiveCommandUpdate("ready", "c_click", null, SkydiveCommand.Click("left", SkydiveCoord.Absolute(50.0), SkydiveCoord.Absolute(60.0))),
        )
        val stamped = gate.stampBatchAndApplyCancellations(updates)

        runSkydiveCommandBatch(
            stampedUpdates = stamped,
            confirmGate = gate,
            confirmTimeoutMs = 5_000L,
            isTransportCurrent = { true },
            isSafetyPaused = { false },
            sampleEnvironment = {
                assertTrue("foreground sample must follow approval", approved)
                sampleCount++
                false to "com.example.safe"
            },
            onConfirmRequest = { cmdId, _ -> approved = true; gate.resolve(cmdId, approved = true) },
            onConfirmResolved = { _, _, _ -> },
            onTaskTitle = {},
            onDrawingCommand = { _, _ -> null },
            onExecuteActionCommand = { _, _, _, locked, topPkg ->
                foregroundAtAction = topPkg
                BatchActionOutcome(null, locked, topPkg, false)
            },
            onEmitAction = { _, _, _, _, _, _ -> },
            onSendAck = {},
            onTerminalStopOrHangup = { _, _ -> },
        )

        assertEquals(1, sampleCount)
        assertEquals("com.example.safe", foregroundAtAction)
    }

    @Test fun confirmGatePreCancelsFromPreviewAndSubsequentCancelConfirmationWithoutBlocking() {
        val gate = SkydiveConfirmGate()

        // Case 1 (R7): preview cancel arrives BEFORE commandExecutor runs Confirm.
        gate.cancelById("c_preview_cancel")
        val batch1 = gate.stampBatchAndApplyCancellations(
            listOf(
                SkydiveCommandUpdate("ready", "c_preview_cancel", null, SkydiveCommand.Confirm("确认？")),
                SkydiveCommandUpdate("ready", "c_after_1", null, SkydiveCommand.Click("left", null, null)),
            ),
        )
        var promptShown = false
        var ack1: List<SkydiveCommandResult>? = null
        val t0 = System.nanoTime()
        runSkydiveCommandBatch(
            stampedUpdates = batch1,
            confirmGate = gate,
            confirmTimeoutMs = 60_000L,
            isTransportCurrent = { true },
            isSafetyPaused = { false },
            sampleEnvironment = { false to "com.example.app" },
            onConfirmRequest = { _, _ -> promptShown = true },
            onConfirmResolved = { _, _, _ -> },
            onTaskTitle = {},
            onDrawingCommand = { _, _ -> null },
            onExecuteActionCommand = { _, _, _, _, _ -> throw AssertionError("aborted command must not run") },
            onEmitAction = { _, _, _, _, _, _ -> },
            onSendAck = { ack1 = it },
            onTerminalStopOrHangup = { _, _ -> },
        )
        val elapsedMs = (System.nanoTime() - t0) / 1_000_000L
        assertFalse(promptShown)
        assertTrue("pre-cancelled confirm must return immediately (took ${elapsedMs}ms)", elapsedMs < 500L)
        assertEquals(listOf("confirmation_cancelled", "confirmation_cancelled"), ack1!!.map { it.code })

        // Case 2 (R7): Batch A enqueued while commandExecutor is busy; Batch B delivers CancelConfirmation first.
        val batchA = gate.stampBatchAndApplyCancellations(
            listOf(SkydiveCommandUpdate("ready", "c_queued", null, SkydiveCommand.Confirm("待确认"))),
        )
        val batchB = gate.stampBatchAndApplyCancellations(
            listOf(
                SkydiveCommandUpdate("ready", "c_cancel", null, SkydiveCommand.CancelConfirmation),
                SkydiveCommandUpdate("ready", "c_newer", null, SkydiveCommand.Confirm("新确认")),
            ),
        )
        var ackA: List<SkydiveCommandResult>? = null
        runSkydiveCommandBatch(
            stampedUpdates = batchA,
            confirmGate = gate,
            confirmTimeoutMs = 60_000L,
            isTransportCurrent = { true },
            isSafetyPaused = { false },
            sampleEnvironment = { false to "com.example.app" },
            onConfirmRequest = { _, _ -> fail("superseded confirm must not prompt") },
            onConfirmResolved = { _, _, _ -> },
            onTaskTitle = {},
            onDrawingCommand = { _, _ -> null },
            onExecuteActionCommand = { _, _, _, l, p -> BatchActionOutcome(null, l, p, false) },
            onEmitAction = { _, _, _, _, _, _ -> },
            onSendAck = { ackA = it },
            onTerminalStopOrHangup = { _, _ -> },
        )
        assertEquals("confirmation_cancelled", ackA!!.single().code)

        // Newer Confirm after CancelConfirmation in Batch B is NOT cancelled and resolves cleanly.
        var ackB: List<SkydiveCommandResult>? = null
        runSkydiveCommandBatch(
            stampedUpdates = batchB,
            confirmGate = gate,
            confirmTimeoutMs = 5_000L,
            isTransportCurrent = { true },
            isSafetyPaused = { false },
            sampleEnvironment = { false to "com.example.app" },
            onConfirmRequest = { id, _ -> gate.resolve(id, approved = true) },
            onConfirmResolved = { _, _, _ -> },
            onTaskTitle = {},
            onDrawingCommand = { _, _ -> null },
            onExecuteActionCommand = { _, _, _, l, p -> BatchActionOutcome(null, l, p, false) },
            onEmitAction = { _, _, _, _, _, _ -> },
            onSendAck = { ackB = it },
            onTerminalStopOrHangup = { _, _ -> },
        )
        assertEquals(listOf("succeeded", "succeeded"), ackB!!.map { it.status })
    }

    @Test fun terminalCommandsCancelTrailingTapsAndSkipUnnecessaryForegroundQueries() {
        for (terminal in listOf(SkydiveCommand.Stop, SkydiveCommand.Hangup)) {
            val gate = SkydiveConfirmGate()
            val report = SkydiveTaskReport()
            val batch = listOf(
                SkydiveCommand.Move(SkydiveCoord.Absolute(12.0), SkydiveCoord.Absolute(14.0)),
                SkydiveCommand.TaskFinish("id", "已查到"),
                SkydiveCommand.Unknown("future.action"),
                terminal,
                SkydiveCommand.Click("left", null, null),
            ).mapIndexed { index, cmd -> SkydiveCommandUpdate("ready", index.toString(), null, cmd) }
            var ack = emptyList<SkydiveCommandResult>()
            var stopped = false
            runSkydiveCommandBatch(
                stampedUpdates = gate.stampBatchAndApplyCancellations(batch),
                confirmGate = gate,
                confirmTimeoutMs = 1L,
                isTransportCurrent = { true },
                isSafetyPaused = { false },
                sampleEnvironment = { error("no control requires a foreground sample") },
                onConfirmRequest = { _, _ -> },
                onConfirmResolved = { _, _, _ -> },
                onTaskTitle = {},
                onTaskFinished = report::finish,
                onHover = { true },
                onDrawingCommand = { _, _ -> null },
                onExecuteActionCommand = { _, _, _, _, _ -> error("tap after stop") },
                onEmitAction = { _, _, _, _, _, _ -> },
                onSendAck = { ack = it },
                onTerminalStopOrHangup = { hangup, stop ->
                    assertEquals(terminal == SkydiveCommand.Hangup, hangup)
                    assertEquals(terminal == SkydiveCommand.Stop, stop)
                    stopped = true
                },
            )
            assertTrue(stopped)
            assertEquals(listOf("succeeded", "succeeded", "failed", "succeeded", "failed"), ack.map { it.status })
            assertEquals("unsupported_command", ack[2].code)
            assertEquals("cancelled", ack.last().code)
            assertEquals("已查到", report.text)
        }
    }

    @Test fun taskReportPrefersTheLatestAnswerOverTaskTitles() {
        val report = SkydiveTaskReport()
        assertEquals(null, report.text)
        report.record("正在查询")
        report.record(" 当前电量 88% ")
        report.record(" ")
        report.finish("查询电池")
        assertEquals("当前电量 88%", report.text)
    }

    @Test fun commandBatchAbortsWithoutAckOrHangupWhenTransportGenerationChanges() {
        val gate = SkydiveConfirmGate()
        val coord = SkydiveTransportCoordinator<String>()
        val gen1 = coord.registerInFlight("peer1")!!
        coord.publishInFlight("peer1", gen1)

        val updates = listOf(
            SkydiveCommandUpdate("ready", "c_1", null, SkydiveCommand.Click("left", null, null)),
            SkydiveCommandUpdate("ready", "c_2", null, SkydiveCommand.Hangup),
        )
        val stamped = gate.stampBatchAndApplyCancellations(updates)

        var ackSent = false
        var terminalTriggered = false
        var actionsRun = 0

        runSkydiveCommandBatch(
            stampedUpdates = stamped,
            confirmGate = gate,
            confirmTimeoutMs = 5_000L,
            isTransportCurrent = { coord.isCurrent("peer1", gen1) },
            isSafetyPaused = { false },
            sampleEnvironment = { false to "com.example.app" },
            onConfirmRequest = { _, _ -> },
            onConfirmResolved = { _, _, _ -> },
            onTaskTitle = {},
            onDrawingCommand = { _, _ -> null },
            onExecuteActionCommand = { _, _, _, locked, topPkg ->
                actionsRun++
                // Simulate reconnect replacing peer1 with peer2 mid-batch (R3).
                val gen2 = coord.registerInFlight("peer2")!!
                coord.publishInFlight("peer2", gen2)
                BatchActionOutcome(null, locked, topPkg, false)
            },
            onEmitAction = { _, _, _, _, _, _ -> },
            onSendAck = { ackSent = true },
            onTerminalStopOrHangup = { _, _ -> terminalTriggered = true },
        )

        assertEquals(1, actionsRun)
        assertFalse("stale batch must NEVER send ACK after transport replacement", ackSent)
        assertFalse("stale batch hangup must NEVER tear down replacement transport", terminalTriggered)
    }
}
