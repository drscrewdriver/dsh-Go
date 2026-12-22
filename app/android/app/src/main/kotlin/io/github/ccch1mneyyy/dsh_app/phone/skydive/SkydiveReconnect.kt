package io.github.ccch1mneyyy.dsh_app.phone.skydive

import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Exponential backoff state machine for transient WebRTC / Skydive session drops.
 *
 * Delay schedule defaults to 500ms -> 1s -> 2s -> 4s -> 8s (up to 5 attempts).
 * After [healthyResetMs] (default 10s) of uninterrupted healthy connection, the
 * attempt counter resets to 0 so long-running sessions stay resilient.
 */
class ReconnectBackoff(
    val maxAttempts: Int = DEFAULT_MAX_ATTEMPTS,
    val baseDelayMs: Long = DEFAULT_BASE_DELAY_MS,
    val maxDelayMs: Long = DEFAULT_MAX_DELAY_MS,
    val healthyResetMs: Long = DEFAULT_HEALTHY_RESET_MS,
) {
    data class Decision(
        val shouldRetry: Boolean,
        val delayMs: Long,
        val attempt: Int,
    )

    private var attempts: Int = 0
    private var healthySinceMs: Long? = null

    fun currentAttempts(): Int = attempts

    fun onConnected(nowMs: Long) {
        if (healthySinceMs == null) {
            healthySinceMs = nowMs
        }
    }

    /**
     * Clears the continuous-health clock immediately upon entering transient DISCONNECTED so
     * short healthy bursts separated by ICE drops never erroneously reset the backoff counter.
     */
    fun onDisconnectedTransient() {
        healthySinceMs = null
    }

    /**
     * Resets the backoff counter once the session has stayed continuously connected
     * for at least [healthyResetMs]. Returns true if a reset occurred.
     */
    fun checkHealthyReset(nowMs: Long): Boolean {
        val since = healthySinceMs ?: return false
        if (attempts > 0 && nowMs - since >= healthyResetMs) {
            attempts = 0
            return true
        }
        return false
    }

    fun onDisconnect(nowMs: Long): Decision {
        checkHealthyReset(nowMs)
        healthySinceMs = null
        if (attempts >= maxAttempts) {
            return Decision(shouldRetry = false, delayMs = 0L, attempt = attempts)
        }
        val shift = attempts.coerceAtMost(16)
        val rawDelay = baseDelayMs shl shift
        val delay = rawDelay.coerceAtMost(maxDelayMs)
        attempts += 1
        return Decision(shouldRetry = true, delayMs = delay, attempt = attempts)
    }

    fun reset() {
        attempts = 0
        healthySinceMs = null
    }

    companion object {
        const val DEFAULT_MAX_ATTEMPTS = 5
        const val DEFAULT_BASE_DELAY_MS = 500L
        const val DEFAULT_MAX_DELAY_MS = 8_000L
        const val DEFAULT_HEALTHY_RESET_MS = 10_000L
    }
}

data class NetworkSample(
    val rttMs: Double?,
    val fractionLost: Double?,
)

/**
 * Hysteresis + cooldown bitrate ladder controller modeled after skyphone's AdaptiveBitrate.
 *
 * Steps down one tier after [degradeThresholdWindows] consecutive congested windows
 * (`fractionLost >= 0.05 || rttMs >= 300.0`), and steps back up after [recoverThresholdWindows]
 * consecutive healthy windows (`fractionLost <= 0.01 && rttMs <= 120.0`).
 */
class AdaptiveBitrateController(
    val tiersBps: List<Int> = DEFAULT_TIERS_BPS,
    val degradeThresholdWindows: Int = 2,
    val recoverThresholdWindows: Int = 5,
    val degradeCooldownWindows: Int = 2,
    val recoverCooldownWindows: Int = 3,
) {
    sealed class Adjustment {
        data object Hold : Adjustment()
        data class Decrease(val targetBps: Int, val tierIndex: Int) : Adjustment()
        data class Increase(val targetBps: Int, val tierIndex: Int) : Adjustment()
    }

    init {
        require(tiersBps.isNotEmpty()) { "tiersBps must not be empty" }
    }

    private var tierIndex: Int = 0
    private var badWindows: Int = 0
    private var goodWindows: Int = 0
    private var cooldownWindows: Int = 0

    fun currentBitrateBps(): Int = tiersBps[tierIndex]

    fun currentTierIndex(): Int = tierIndex

    /** Rolls back a step whose encoder bitrate update failed so reported/active tiers stay accurate. */
    fun revertTier(previousTierIndex: Int) {
        tierIndex = previousTierIndex.coerceIn(0, tiersBps.lastIndex)
        cooldownWindows = 0
    }

    fun observe(sample: NetworkSample): Adjustment {
        if (cooldownWindows > 0) {
            cooldownWindows -= 1
            return Adjustment.Hold
        }
        val loss = sample.fractionLost?.takeIf { it.isFinite() && it >= 0.0 }
        val rtt = sample.rttMs?.takeIf { it.isFinite() && it >= 0.0 }
        if (loss == null && rtt == null) {
            return Adjustment.Hold
        }

        val congested = (loss != null && loss >= CONGESTED_LOSS) || (rtt != null && rtt >= CONGESTED_RTT_MS)
        val healthy = (loss == null || loss <= HEALTHY_LOSS) && (rtt == null || rtt <= HEALTHY_RTT_MS)

        if (congested) {
            badWindows += 1
            goodWindows = 0
            if (badWindows >= degradeThresholdWindows && tierIndex < tiersBps.lastIndex) {
                tierIndex += 1
                badWindows = 0
                cooldownWindows = degradeCooldownWindows
                return Adjustment.Decrease(tiersBps[tierIndex], tierIndex)
            }
        } else if (healthy) {
            goodWindows += 1
            badWindows = 0
            if (goodWindows >= recoverThresholdWindows && tierIndex > 0) {
                tierIndex -= 1
                goodWindows = 0
                cooldownWindows = recoverCooldownWindows
                return Adjustment.Increase(tiersBps[tierIndex], tierIndex)
            }
        } else {
            badWindows = 0
            goodWindows = 0
        }
        return Adjustment.Hold
    }

    fun reset() {
        tierIndex = 0
        badWindows = 0
        goodWindows = 0
        cooldownWindows = 0
    }

    companion object {
        val DEFAULT_TIERS_BPS: List<Int> = listOf(2_500_000, 1_500_000, 800_000, 500_000)
        const val CONGESTED_LOSS = 0.05
        const val CONGESTED_RTT_MS = 300.0
        const val HEALTHY_LOSS = 0.01
        const val HEALTHY_RTT_MS = 120.0
    }
}

private val RECOVERABLE_DISCONNECT_CODES = setOf(
    "webrtc_failed",
    "webrtc_disconnected_timeout",
    "webrtc_closed",
    "datachannel_closed",
    "session_expired",
    "expired",
    "server_closed",
    "transport_error",
    "ice_timeout",
    "session_created_timeout",
)

private val NON_RECOVERABLE_DISCONNECT_CODES = setOf(
    "unauthorized",
    "forbidden",
    "rate_limit_exceeded",
    "user_stopped",
    "screen_off",
    "safety_blocked",
    "plugin_detached",
    "handoff_to_main",
    "projection_stopped",
    "stream_closed",
    "hangup",
    "computer_stop",
    "timeout",
    "client_closed",
    "protocol_error",
)

/**
 * Classifies whether a disconnect [code] may trigger capture-preserving WebRTC auto-reconnect.
 * Single-shot (`once == true`) tasks never auto-reconnect; auth, rate-limit, safety, screen-off,
 * and explicit user/terminal stop reasons are strictly non-recoverable.
 */
fun isRecoverableDisconnect(code: String?, once: Boolean): Boolean {
    if (once) return false
    val norm = code?.trim()?.lowercase(Locale.ROOT).orEmpty()
    if (norm.isEmpty() || norm in NON_RECOVERABLE_DISCONNECT_CODES) return false
    return norm in RECOVERABLE_DISCONNECT_CODES
}

/**
 * Thread-safe confirm rendezvous gate shared between the signaling receiver and the
 * command execution worker. Tracks both explicit cancelled `commandId`s (from preview
 * cancel ops) and a monotonic `cancelEpoch` (from `computer.cancel_confirmation`) so
 * cancellations arriving before `commandExecutor` begins awaiting a `Confirm` wake
 * immediately with `confirmation_cancelled` instead of blocking for 60 seconds.
 */
internal class SkydiveConfirmGate(
    private val maxCancelledIds: Int = MAX_CANCELLED_IDS,
) {
    class PendingConfirm(
        val commandId: String,
        val prompt: String,
    ) {
        val latch = CountDownLatch(1)
        val approvedRef = AtomicReference<Boolean?>(null)
        val cancelled = AtomicBoolean(false)

        fun resolve(approved: Boolean): Boolean {
            if (cancelled.get()) return false
            if (!approvedRef.compareAndSet(null, approved)) return false
            latch.countDown()
            return true
        }

        fun cancel(): Boolean {
            if (!cancelled.compareAndSet(false, true)) return false
            latch.countDown()
            return true
        }
    }

    data class StampedUpdate(
        val update: SkydiveCommandUpdate,
        val confirmCancelEpoch: Long,
    )

    sealed class ResolveResult {
        data object NoPending : ResolveResult()
        data class Mismatch(val activeCommandId: String) : ResolveResult()
        data class Resolved(val commandId: String, val ok: Boolean) : ResolveResult()
    }

    private val lock = Any()
    private var active: PendingConfirm? = null
    private var cancelEpoch: Long = 0L
    private val cancelledIds = LinkedHashSet<String>()

    /**
     * Stamps each update in an incoming `computer.commands` batch with the cancel epoch at its
     * arrival position and immediately unblocks any active confirm if a `CancelConfirmation`
     * appears in the batch.
     */
    fun stampBatchAndApplyCancellations(updates: List<SkydiveCommandUpdate>): List<StampedUpdate> = synchronized(lock) {
        val stamped = ArrayList<StampedUpdate>(updates.size)
        for (update in updates) {
            val isExecutable = update.op.isEmpty() || update.op == "ready"
            if (isExecutable && update.command is SkydiveCommand.CancelConfirmation) {
                active?.cancel()
                active = null
                cancelEpoch += 1L
            }
            stamped += StampedUpdate(update = update, confirmCancelEpoch = cancelEpoch)
        }
        stamped
    }

    /**
     * Cancels an active confirm matching [commandId], or remembers [commandId] as pre-cancelled
     * if the command has not yet reached [begin].
     */
    fun cancelById(commandId: String) {
        if (commandId.isEmpty()) return
        synchronized(lock) {
            val cur = active
            if (cur != null && cur.commandId == commandId) {
                cur.cancel()
                active = null
                return
            }
            cancelledIds.remove(commandId)
            cancelledIds.add(commandId)
            while (cancelledIds.size > maxCancelledIds) {
                val it = cancelledIds.iterator()
                if (it.hasNext()) {
                    it.next()
                    it.remove()
                } else {
                    break
                }
            }
        }
    }

    /**
     * Atomically registers a pending confirmation unless it was already superseded by a newer
     * `CancelConfirmation` epoch or an explicit preview cancellation for [commandId].
     * Returns `null` when already cancelled.
     */
    fun begin(commandId: String, prompt: String, enqueuedCancelEpoch: Long): PendingConfirm? = synchronized(lock) {
        val preCancelled = cancelledIds.remove(commandId)
        if (preCancelled || cancelEpoch > enqueuedCancelEpoch) {
            return@synchronized null
        }
        val created = PendingConfirm(commandId, prompt)
        active?.cancel()
        active = created
        created
    }

    fun resolve(commandId: String?, approved: Boolean): ResolveResult = synchronized(lock) {
        val cur = active ?: return@synchronized ResolveResult.NoPending
        if (!commandId.isNullOrBlank() && cur.commandId != commandId) {
            return@synchronized ResolveResult.Mismatch(cur.commandId)
        }
        val ok = cur.resolve(approved)
        ResolveResult.Resolved(cur.commandId, ok)
    }

    fun clearIfSame(pending: PendingConfirm) {
        synchronized(lock) {
            if (active === pending) {
                active = null
            }
        }
    }

    fun cancelActiveOnly() {
        synchronized(lock) {
            active?.cancel()
            active = null
            cancelEpoch += 1L
        }
    }

    fun reset() {
        synchronized(lock) {
            active?.cancel()
            active = null
            cancelEpoch += 1L
            cancelledIds.clear()
        }
    }

    companion object {
        const val MAX_CANCELLED_IDS = 128
    }
}

/**
 * Pure-Kotlin state machine coordinating active/in-flight WebRTC transport generations,
 * 7s ICE DISCONNECTED grace cancellation, and replacement-window disconnects under a single
 * mutex (R3/R4/R5/R6/R13).
 */
internal class SkydiveTransportCoordinator<T : Any> {
    sealed class PublishResult<out T> {
        data object Stopped : PublishResult<Nothing>()
        data class Published<T>(val previousActive: T?) : PublishResult<T>()
    }

    sealed class DisconnectAction<out T> {
        data object Ignore : DisconnectAction<Nothing>()
        data object DeferredToActiveReconnect : DisconnectAction<Nothing>()
        data class StartReconnectWorker<T>(
            val code: String,
            val message: String?,
            val detachedTransport: T?,
        ) : DisconnectAction<T>()
        data class Teardown(val code: String, val message: String?) : DisconnectAction<Nothing>()
    }

    sealed class ReconnectFinish<out T> {
        data object Done : ReconnectFinish<Nothing>()
        data object Stopped : ReconnectFinish<Nothing>()
        data class RetryImmediately<T>(
            val code: String,
            val message: String?,
            val detachedTransport: T?,
        ) : ReconnectFinish<T>()
        data class Teardown(val code: String, val message: String?) : ReconnectFinish<Nothing>()
    }

    private data class PendingDisconnect(
        val gen: Long,
        val code: String,
        val message: String?,
    )

    private val lock = Any()
    private var genSeq: Long = 0L
    private var activeTransport: T? = null
    private var activeGen: Long = 0L
    private var inFlightTransport: T? = null
    private var iceDisconnected: Boolean = false
    private var disconnectGraceGen: Long = 0L
    private var reconnecting: Boolean = false
    private var pendingDisconnect: PendingDisconnect? = null
    private var stopped: Boolean = false

    fun registerInFlight(transport: T): Long? = synchronized(lock) {
        if (stopped) return@synchronized null
        val gen = ++genSeq
        inFlightTransport = transport
        gen
    }

    fun publishInFlight(transport: T, gen: Long): PublishResult<T> = synchronized(lock) {
        if (stopped) {
            if (inFlightTransport === transport) inFlightTransport = null
            return@synchronized PublishResult.Stopped
        }
        val prev = activeTransport
        activeTransport = transport
        activeGen = gen
        if (inFlightTransport === transport) inFlightTransport = null
        iceDisconnected = false
        disconnectGraceGen += 1L
        PublishResult.Published(previousActive = prev?.takeIf { it !== transport })
    }

    fun clearIfMatches(transport: T, gen: Long) {
        synchronized(lock) {
            if (inFlightTransport === transport) inFlightTransport = null
            if (activeTransport === transport && activeGen == gen) {
                activeTransport = null
                iceDisconnected = false
                disconnectGraceGen += 1L
            }
            if (pendingDisconnect?.gen == gen) {
                pendingDisconnect = null
            }
        }
    }

    fun isCurrent(transport: T, gen: Long): Boolean = synchronized(lock) {
        !stopped && activeTransport === transport && activeGen == gen
    }

    fun currentActive(): Pair<T, Long>? = synchronized(lock) {
        if (stopped) null else activeTransport?.let { it to activeGen }
    }

    fun isReconnecting(): Boolean = synchronized(lock) { reconnecting }

    fun onConnected(transport: T, gen: Long, nowMs: Long, backoff: ReconnectBackoff): Boolean = synchronized(lock) {
        if (stopped || activeTransport !== transport || activeGen != gen) return@synchronized false
        iceDisconnected = false
        disconnectGraceGen += 1L
        backoff.onConnected(nowMs)
        true
    }

    fun onDisconnectedTransient(transport: T, gen: Long, backoff: ReconnectBackoff): Long? = synchronized(lock) {
        if (stopped || activeTransport !== transport || activeGen != gen) return@synchronized null
        iceDisconnected = true
        backoff.onDisconnectedTransient()
        val grace = ++disconnectGraceGen
        grace
    }

    fun checkHealthyReset(nowMs: Long, backoff: ReconnectBackoff): Boolean = synchronized(lock) {
        if (stopped || iceDisconnected || activeTransport == null) return@synchronized false
        backoff.checkHealthyReset(nowMs)
    }

    fun requestDisconnect(
        transport: T,
        gen: Long,
        code: String,
        message: String?,
        recoverable: Boolean,
        requireGraceGen: Long? = null,
    ): DisconnectAction<T> = synchronized(lock) {
        if (stopped) return@synchronized DisconnectAction.Ignore
        if (activeTransport !== transport || activeGen != gen) return@synchronized DisconnectAction.Ignore
        if (requireGraceGen != null && (!iceDisconnected || disconnectGraceGen != requireGraceGen)) {
            return@synchronized DisconnectAction.Ignore
        }
        iceDisconnected = false
        disconnectGraceGen += 1L
        if (!recoverable) {
            return@synchronized DisconnectAction.Teardown(code, message)
        }
        if (reconnecting) {
            pendingDisconnect = PendingDisconnect(gen, code, message)
            return@synchronized DisconnectAction.DeferredToActiveReconnect
        }
        reconnecting = true
        pendingDisconnect = null
        val detached = activeTransport
        activeTransport = null
        DisconnectAction.StartReconnectWorker(code, message, detached)
    }

    fun nextBackoffDecision(nowMs: Long, backoff: ReconnectBackoff): ReconnectBackoff.Decision = synchronized(lock) {
        backoff.onDisconnect(nowMs)
    }

    fun detachActiveForReconnect(): T? = synchronized(lock) {
        val old = activeTransport
        activeTransport = null
        iceDisconnected = false
        disconnectGraceGen += 1L
        old
    }

    fun finishReconnectAttempt(
        newGen: Long,
        isRecoverable: (String) -> Boolean,
    ): ReconnectFinish<T> = synchronized(lock) {
        if (stopped) {
            reconnecting = false
            pendingDisconnect = null
            return@synchronized ReconnectFinish.Stopped
        }
        val pending = pendingDisconnect
        pendingDisconnect = null
        if (pending != null && pending.gen == newGen) {
            val detached = if (activeGen == newGen) {
                val cur = activeTransport
                activeTransport = null
                iceDisconnected = false
                disconnectGraceGen += 1L
                cur
            } else {
                null
            }
            if (isRecoverable(pending.code)) {
                return@synchronized ReconnectFinish.RetryImmediately(pending.code, pending.message, detached)
            }
            reconnecting = false
            return@synchronized ReconnectFinish.Teardown(pending.code, pending.message)
        }
        reconnecting = false
        ReconnectFinish.Done
    }

    fun clearReconnecting() {
        synchronized(lock) {
            reconnecting = false
            pendingDisconnect = null
        }
    }

    fun markStoppedAndDetachAll(): Pair<T?, T?> = synchronized(lock) {
        stopped = true
        iceDisconnected = false
        disconnectGraceGen += 1L
        reconnecting = false
        pendingDisconnect = null
        val oldActive = activeTransport
        val oldInFlight = inFlightTransport?.takeIf { it !== oldActive }
        activeTransport = null
        inFlightTransport = null
        oldActive to oldInFlight
    }
}

/**
 * Executes a `computer.commands` batch bound strictly to a single transport generation.
 * Shared directly between `SkydiveController` and JVM regression tests (R2/R3/R7).
 */
internal fun runSkydiveCommandBatch(
    stampedUpdates: List<SkydiveConfirmGate.StampedUpdate>,
    confirmGate: SkydiveConfirmGate,
    confirmTimeoutMs: Long,
    isTransportCurrent: () -> Boolean,
    isSafetyPaused: () -> Boolean,
    sampleEnvironment: () -> Pair<Boolean, String?>,
    onConfirmRequest: (commandId: String, prompt: String) -> Unit,
    onConfirmResolved: (commandId: String, approved: Boolean, failCode: String?) -> Unit,
    onTaskTitle: (title: String) -> Unit,
    onDrawingCommand: (commandId: String, cmd: SkydiveCommand) -> String?,
    onExecuteActionCommand: (
        update: SkydiveCommandUpdate,
        cmdType: String,
        summary: String,
        initialLocked: Boolean,
        initialTopPkg: String?,
    ) -> BatchActionOutcome,
    onEmitAction: (
        commandId: String,
        cmdType: String,
        summary: String,
        status: String,
        errorCode: String?,
        topPkg: String?,
    ) -> Unit,
    onSendAck: (results: List<SkydiveCommandResult>) -> Unit,
    onTerminalStopOrHangup: (sawHangup: Boolean, sawStop: Boolean) -> Unit,
    nowMillisDouble: () -> Double = { SkydiveEvents.unixMillisDouble() },
    onTaskFinished: (String) -> Unit = {},
    onHover: (SkydiveCommand.Move) -> Boolean = { false },
) {
    if (!isTransportCurrent()) return
    val executable = stampedUpdates.filter { it.update.op.isEmpty() || it.update.op == "ready" }
    if (executable.isEmpty()) return

    val results = ArrayList<SkydiveCommandResult>(executable.size)
    var sawStop = false
    var sawHangup = false

    // Caption-only and terminal batches need no foreground IPC or accessibility traversal.
    var locked = false
    var topPkg: String? = null
    var needsEnvResample = true

    for (idx in executable.indices) {
        if (!isTransportCurrent()) return
        val stamped = executable[idx]
        val update = stamped.update
        val ts = nowMillisDouble()
        val cmd = update.command
        val cmdType = SkydiveEvents.commandTypeName(cmd)
        val summary = SkydiveEvents.summarizeCommand(cmd)

        if ((sawStop || sawHangup) && cmd !is SkydiveCommand.Hangup &&
            cmd !is SkydiveCommand.Stop && cmd !is SkydiveCommand.CancelConfirmation
        ) {
            results += SkydiveCommandResult.failed(update.commandId, ts, "cancelled")
            onEmitAction(update.commandId, cmdType, summary, "failed", "cancelled", topPkg)
            continue
        }
        if (cmd is SkydiveCommand.Stop) {
            sawStop = true
            results += SkydiveCommandResult.succeeded(update.commandId, ts)
            onEmitAction(update.commandId, cmdType, summary, "succeeded", null, topPkg)
            continue
        }
        if (cmd is SkydiveCommand.Hangup) {
            sawHangup = true
            results += SkydiveCommandResult.succeeded(update.commandId, ts)
            onEmitAction(update.commandId, cmdType, summary, "succeeded", null, topPkg)
            continue
        }
        if (cmd is SkydiveCommand.CancelConfirmation) {
            results += SkydiveCommandResult.succeeded(update.commandId, ts)
            continue
        }
        if (cmd is SkydiveCommand.Confirm) {
            val promptText = cmd.text?.trim().takeUnless { it.isNullOrEmpty() } ?: "模型请求确认后继续操作"
            val pending = confirmGate.begin(update.commandId, promptText, stamped.confirmCancelEpoch)
            val approved: Boolean?
            val failCode: String?
            if (pending == null) {
                approved = null
                failCode = "confirmation_cancelled"
            } else {
                onConfirmRequest(update.commandId, promptText)
                val completedInTime = try {
                    pending.latch.await(confirmTimeoutMs, TimeUnit.MILLISECONDS)
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    pending.cancel()
                    false
                }
                confirmGate.clearIfSame(pending)
                if (!isTransportCurrent()) return
                approved = pending.approvedRef.get()
                failCode = when {
                    pending.cancelled.get() -> "confirmation_cancelled"
                    approved == true -> null
                    approved == false -> "denied"
                    !completedInTime -> "confirmation_timeout"
                    else -> "confirmation_cancelled"
                }
            }
            if (!isTransportCurrent()) return
            onConfirmResolved(update.commandId, approved == true, failCode)
            if (failCode == null) {
                // Force fresh lock/foreground sampling before executing any post-confirm action (R2).
                needsEnvResample = true
                results += SkydiveCommandResult.succeeded(update.commandId, ts)
                onEmitAction(update.commandId, cmdType, summary, "succeeded", null, topPkg)
                continue
            }
            results += SkydiveCommandResult.failed(update.commandId, ts, failCode)
            onEmitAction(update.commandId, cmdType, summary, "failed", failCode, topPkg)
            // Abort all remaining commands in this batch without executing them (R2).
            for (remIdx in (idx + 1) until executable.size) {
                val rem = executable[remIdx].update
                val remTs = nowMillisDouble()
                if (rem.command is SkydiveCommand.CancelConfirmation) {
                    results += SkydiveCommandResult.succeeded(rem.commandId, remTs)
                } else {
                    val remType = SkydiveEvents.commandTypeName(rem.command)
                    val remSummary = SkydiveEvents.summarizeCommand(rem.command)
                    results += SkydiveCommandResult.failed(rem.commandId, remTs, failCode)
                    onEmitAction(rem.commandId, remType, remSummary, "failed", failCode, topPkg)
                }
            }
            break
        }
        if (cmd is SkydiveCommand.TaskActivate || cmd is SkydiveCommand.TaskFinish || cmd is SkydiveCommand.TaskDismiss) {
            val title = when (cmd) {
                is SkydiveCommand.TaskActivate -> cmd.title
                is SkydiveCommand.TaskFinish -> cmd.title
                is SkydiveCommand.TaskDismiss -> cmd.title
                else -> null
            }?.trim()
            if (!title.isNullOrEmpty()) {
                if (cmd is SkydiveCommand.TaskFinish) onTaskFinished(title)
                onTaskTitle(title)
            }
            results += SkydiveCommandResult.succeeded(update.commandId, ts)
            continue
        }
        if (isSkydiveDrawingCommand(cmd)) {
            val drawErr = onDrawingCommand(update.commandId, cmd)
            if (drawErr == null) {
                results += SkydiveCommandResult.succeeded(update.commandId, ts)
                onEmitAction(update.commandId, cmdType, summary, "succeeded", null, topPkg)
            } else {
                results += SkydiveCommandResult.failed(update.commandId, ts, drawErr)
                onEmitAction(update.commandId, cmdType, summary, "failed", drawErr, topPkg)
            }
            continue
        }
        if (cmd is SkydiveCommand.Unknown) {
            results += SkydiveCommandResult.failed(update.commandId, ts, "unsupported_command")
            onEmitAction(update.commandId, cmdType, summary, "failed", "unsupported_command", topPkg)
            continue
        }
        if (cmd is SkydiveCommand.Wait) {
            results += SkydiveCommandResult.succeeded(update.commandId, ts)
            continue
        }
        if (isSafetyPaused()) {
            results += SkydiveCommandResult.failed(update.commandId, ts, "safety_blocked")
            onEmitAction(update.commandId, cmdType, summary, "failed", "safety_blocked", topPkg)
            continue
        }

        // Cursor movement is local. A drag is still a control action and needs a fresh environment.
        if (cmd is SkydiveCommand.Move && onHover(cmd)) {
            results += SkydiveCommandResult.succeeded(update.commandId, ts)
            onEmitAction(update.commandId, cmdType, summary, "succeeded", null, topPkg)
            continue
        }
        if (needsEnvResample) {
            val sample = sampleEnvironment()
            if (!isTransportCurrent()) return
            locked = sample.first
            topPkg = sample.second
        }
        val outcome = onExecuteActionCommand(update, cmdType, summary, locked, topPkg)
        if (outcome.abortedByTransportChange || !isTransportCurrent()) return
        locked = outcome.locked
        topPkg = outcome.topPkg
        needsEnvResample = outcome.needsEnvResample
        if (outcome.sawStop) sawStop = true

        if (outcome.errorCode == null) {
            results += SkydiveCommandResult.succeeded(update.commandId, ts)
            onEmitAction(update.commandId, cmdType, summary, "succeeded", null, topPkg)
        } else {
            results += SkydiveCommandResult.failed(update.commandId, ts, outcome.errorCode)
            onEmitAction(update.commandId, cmdType, summary, "failed", outcome.errorCode, topPkg)
        }
    }

    if (!isTransportCurrent()) return
    onSendAck(results)
    if ((sawHangup || sawStop) && isTransportCurrent()) {
        onTerminalStopOrHangup(sawHangup, sawStop)
    }
}

internal data class BatchActionOutcome(
    val errorCode: String?,
    val locked: Boolean,
    val topPkg: String?,
    val needsEnvResample: Boolean,
    val sawStop: Boolean = false,
    val abortedByTransportChange: Boolean = false,
)

internal fun isSkydiveDrawingCommand(cmd: SkydiveCommand): Boolean = when (cmd) {
    is SkydiveCommand.DrawRect,
    is SkydiveCommand.DrawCircle,
    is SkydiveCommand.DrawArc,
    is SkydiveCommand.DrawAngle,
    is SkydiveCommand.DrawLine,
    is SkydiveCommand.DrawPolyline,
    is SkydiveCommand.DrawPlatter,
    is SkydiveCommand.DrawLabel,
    is SkydiveCommand.DrawInk,
    SkydiveCommand.ClearAnnotations,
    -> true
    else -> false
}
