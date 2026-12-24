package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.Manifest
import android.app.Activity
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.Point
import android.hardware.display.DisplayManager
import android.net.LocalSocket
import android.net.LocalSocketAddress
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.SystemClock
import android.view.Display
import android.view.WindowManager
import io.github.ccch1mneyyy.dsh_app.BuildConfig
import io.github.ccch1mneyyy.dsh_app.R
import io.github.ccch1mneyyy.dsh_app.i18n.AppStrings
import io.github.ccch1mneyyy.dsh_app.phone.PhoneControl
import io.github.ccch1mneyyy.dsh_app.phone.PhonePolicies
import io.github.ccch1mneyyy.dsh_app.phone.background.BackgroundControl
import io.github.ccch1mneyyy.dsh_app.phone.background.Proto
import io.github.ccch1mneyyy.dsh_app.phone.background.SkydiveStreamSession
import io.flutter.view.TextureRegistry
import java.io.BufferedInputStream
import java.io.Closeable
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

/**
 * End-to-end orchestrator for Skydive real-time phone control on Android:
 * - `probe`: POC 1 connectivity check (`/realtime/sd` + ICE + `skydive_v1` + `session.created` + RTT).
 * - `startSession` / `runOnceTask`: POC 2 & experimental `PhoneOperatorBridge` channel supporting
 *   `background_virtual` (privileged VirtualDisplay + H.264 socket), `main_privileged`
 *   (MediaProjection + privileged InputManager on Display 0), and `main_a11y` (MediaProjection + A11y).
 *
 * Security invariant: `accessToken` is held strictly in memory for the HTTP handshake and never
 * logged, stored, or echoed in events/errors.
 */
class SkydiveController(
    private val appContext: Context,
    private val activityProvider: () -> Activity? = { null },
    private val emitEvent: (Map<String, Any?>) -> Unit = {},
    private val textures: TextureRegistry? = null,
    private val micPermissionChecker: () -> Boolean = {
        appContext.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    },
) {
    data class StartParams(
        val accessToken: String,
        val accountId: String,
        val prompt: String = "",
        val captureMode: String = MODE_BACKGROUND_VIRTUAL,
        val speed: String = "default",
        val model: String? = null,
        val reasoning: String = "low",
        val once: Boolean = false,
        val maxDurationSec: Int = 0,
        val initialPackage: String? = null,
        val allowSettings: Boolean = false,
        val liveGrants: Set<String> = emptySet(),
        val uiContext: Boolean = true,
        val voiceEnabled: Boolean = false,
        val voicePlayback: Boolean = true,
        val drawingEnabled: Boolean = true,
        val overlayEnabled: Boolean = true,
        val pointerEnabled: Boolean = true,
        /** Touches wait for the pointer to glide to them; otherwise it jumps and nothing waits. */
        val pointerGlides: Boolean = true,
        val taskCancellation: AtomicBoolean? = null,
    ) {
        override fun toString(): String =
            "StartParams(captureMode=$captureMode, speed=$speed, model=$model, reasoning=$reasoning, once=$once, maxDurationSec=$maxDurationSec, initialPackage=$initialPackage, allowSettings=$allowSettings, uiContext=$uiContext, voiceEnabled=$voiceEnabled, voicePlayback=$voicePlayback, drawingEnabled=$drawingEnabled, overlayEnabled=$overlayEnabled)"
    }

    /** How a text still being written wants to look, and where it wants to be if it has said so. */
    private data class PreviewLook(
        val anchor: SkydivePoint?,
        val accentColor: Int?,
        val fillColor: Int?,
        val textStyle: String?,
        val size: SkydiveSize?,
        val isPlatter: Boolean,
    )

    private data class CompletionSummary(
        val completed: Boolean,
        val stopReason: String,
        val actionsExecuted: Int,
        val summary: String,
        val lastAction: String?,
        val topPackage: String?,
        val errorCode: String?,
        val errorMessage: String?,
    )

    private class ActiveSession(
        val params: StartParams,
        val physW: Int,
        val physH: Int,
        val streamW: Int,
        val streamH: Int,
        val geometry: GeometryTracker,
        val planner: SkydiveActionPlanner,
        val safetyGuard: SkydiveSafetyGuard,
        val preview: SkydivePreview?,
        val startedAtMs: Long,
    ) {
        val transport = SkydiveTransportCoordinator<SkydiveWebRtcSession>()
        val borrowRef = AtomicReference<BackgroundControl.SkydiveBorrow?>(null)
        val socketRef = AtomicReference<Closeable?>(null)
        @Volatile var readerThread: Thread? = null
        @Volatile var screenOffReceiver: BroadcastReceiver? = null
        @Volatile var telemetryFuture: ScheduledFuture<*>? = null
        @Volatile var watchdogFuture: ScheduledFuture<*>? = null
        val graceFutureLock = Any()
        @Volatile var disconnectGraceFuture: ScheduledFuture<*>? = null
        val reconnectBackoff = ReconnectBackoff()
        val bitrateController = AdaptiveBitrateController()
        @Volatile var appliedBitrateBps: Int = DEFAULT_BITRATE
        val foregroundFeedback = !params.once && params.captureMode != MODE_BACKGROUND_VIRTUAL
        @Volatile var pointerEnabled = foregroundFeedback && params.pointerEnabled
        @Volatile var pointerGlides = params.pointerGlides
        @Volatile var currentStreamW: Int = streamW
        @Volatile var currentStreamH: Int = streamH
        val telemetryTicks = AtomicLong(0)
        @Volatile var lastRttMs: Double? = null
        @Volatile var lastFractionLost: Double? = null
        val confirmGate = SkydiveConfirmGate()
        val captionDeduper = SkydiveCaptionDeduper()
        val streamingPreviews = ConcurrentHashMap<String, String>()
        val streamingLooks = ConcurrentHashMap<String, PreviewLook>()
        @Volatile var sessionId: String? = null
        @Volatile var phase: String = PHASE_STARTING
        @Volatile var topPackage: String? = null
        @Volatile var focusTitle: String? = null
        @Volatile var safetyPaused: Boolean = false
        @Volatile var safetyRule: String? = null
        @Volatile var safetyReason: String? = null
        @Volatile var lastActionSummary: String? = null
        @Volatile var cachedConfigFrame: ByteArray? = null
        val lastIdrRequestMs = AtomicLong(-1L)
        @Volatile var readyGeneration = 0L
        @Volatile var readyTimeout: ScheduledFuture<*>? = null
        val taskReport = SkydiveTaskReport()
        @Volatile var usesProjection: Boolean = false
        @Volatile var micMuted: Boolean = false
        @Volatile var speakerMuted: Boolean = if (params.voiceEnabled) !params.voicePlayback else true
        val initialPromptSent = AtomicBoolean(false)
        @Volatile var uiAssist: SkydiveUiAssist? = null
        @Volatile var displayId = Display.DEFAULT_DISPLAY
        val stopping = AtomicBoolean(false)
        val actionsExecuted = AtomicInteger(0)
        val completionLatch = CountDownLatch(1)
        val completionRef = AtomicReference<CompletionSummary?>(null)
    }

    private val sessionLock = Any()
    @Volatile private var active: ActiveSession? = null

    private val a11yExecutor = SkydiveA11yExecutor(appContext)
    private val overlayHost = SkydiveOverlayHost(appContext)
    private val hudOverlay = SkydiveHudOverlay(
        host = overlayHost,
        callbacks = object : SkydiveHudOverlay.Callbacks {
            override fun onToggleMicMute() {
                asyncExecutor.execute {
                    val cur = active ?: return@execute
                    if (!cur.stopping.get() && cur.params.voiceEnabled) {
                        setMicMuted(!cur.micMuted)
                    }
                }
            }

            override fun onSendText(text: String, onResult: (Boolean) -> Unit) {
                val owner = active
                asyncExecutor.execute {
                    onResult(owner != null && active === owner && sendInstruction(text)["ok"] == true)
                }
            }

            override fun onClearAnnotations() {
                asyncExecutor.execute {
                    clearAnnotations()
                }
            }

            override fun onResolveConfirm(commandId: String, approved: Boolean) {
                asyncExecutor.execute {
                    resolveConfirm(commandId, approved)
                }
            }

            override fun onStop() {
                asyncExecutor.execute {
                    stopSession("user_stopped")
                }
            }
        },
    )
    private val annotationOverlay = SkydiveAnnotationOverlay(overlayHost) { count ->
        hudOverlay.updateDrawingCount(count)
        emitDrawingState(count)
    }
    private val commandExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "dsh-skydive-cmd").apply { isDaemon = true }
    }
    private val asyncExecutor = Executors.newCachedThreadPool { r ->
        Thread(r, "dsh-skydive-io").apply { isDaemon = true }
    }
    private val scheduler: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "dsh-skydive-sched").apply { isDaemon = true }
    }

    // ---- status ------------------------------------------------------------

    fun status(): Map<String, Any?> {
        val (physW, physH) = physicalDisplaySize()
        val rec = computeStreamSize(physW, physH, DEFAULT_MAX_LONG_EDGE)
        val priv = runCatching { BackgroundControl.get(appContext).privilegedSummary() }.getOrNull()
        val overlay = overlayHost.overlayStatus()
        val cur = active
        val isActive = cur != null && !cur.stopping.get()
        val voiceActive = isActive && cur!!.params.voiceEnabled
        return linkedMapOf(
            "privilegedMode" to (priv?.mode ?: "off"),
            "privilegedReady" to (priv?.ready == true),
            "a11yConnected" to a11yExecutor.isConnected(),
            "active" to isActive,
            "phase" to (cur?.phase ?: PHASE_IDLE),
            "deviceWidth" to physW,
            "deviceHeight" to physH,
            "recommendedStreamWidth" to rec.width,
            "recommendedStreamHeight" to rec.height,
            "micPermissionGranted" to runCatching { micPermissionChecker() }.getOrDefault(false),
            "voiceEnabled" to voiceActive,
            "micMuted" to (if (voiceActive) cur!!.micMuted else false),
            "speakerMuted" to (if (voiceActive) cur!!.speakerMuted else true),
            "overlayMode" to (overlay["mode"] as? String ?: SkydiveOverlayHost.MODE_NONE),
            "overlayAvailable" to (overlay["available"] == true),
            "drawingCount" to annotationOverlay.count(),
        )
    }

    fun openOverlaySettings(): Map<String, Any?> {
        val opened = overlayHost.openOverlaySettings()
        return mapOf("ok" to opened)
    }

    // ---- POC 1: probe ------------------------------------------------------

    fun probe(
        accessToken: String,
        accountId: String,
        speed: String = "default",
        model: String? = null,
        reasoning: String = "low",
    ): Map<String, Any?> {
        if (accessToken.isBlank() || accountId.isBlank()) {
            return probeFailure("missing_credentials", "请先登录有效的 ChatGPT 账号")
        }
        val resolvedModel = SkydiveHandshakeClient.resolveModel(speed, model)
        val config = SkydiveSessionConfig(
            platform = "macos",
            reasoningEffort = normalizeReasoning(reasoning),
            model = resolvedModel,
            enableDrawing = false,
            enablePreviews = false,
            enableExtensions = false,
        )
        val creds = SkydiveCredentials(accessToken, accountId)

        val iceLatch = CountDownLatch(1)
        val createdLatch = CountDownLatch(1)
        val errorRef = AtomicReference<Pair<String, String>?>(null)
        val createdSessionId = AtomicReference<String?>(null)
        var iceMs: Long? = null
        var sessionCreatedMs: Long? = null
        var handshakeMs: Long? = null
        var handshakeSessionId: String? = null
        var tIceStart = 0L

        val webrtc = SkydiveWebRtcSession(
            appContext,
            object : SkydiveWebRtcSession.Listener {
                override fun onConnectionState(state: String) {
                    when (state.uppercase()) {
                        "CONNECTED" -> {
                            if (iceMs == null && tIceStart > 0L) {
                                iceMs = SystemClock.elapsedRealtime() - tIceStart
                            }
                            iceLatch.countDown()
                        }
                        "FAILED", "CLOSED" -> {
                            errorRef.compareAndSet(null, "ice_failed" to "WebRTC ICE state=$state")
                            iceLatch.countDown()
                            createdLatch.countDown()
                        }
                    }
                }

                override fun onDataChannelOpen() = Unit

                override fun onDataChannelMessage(text: String) {
                    when (val ev = SkydiveEvents.parseServerEvent(text)) {
                        is SkydiveServerEvent.SessionCreated -> {
                            ev.sessionId?.let { createdSessionId.compareAndSet(null, it) }
                            if (sessionCreatedMs == null && tIceStart > 0L) {
                                sessionCreatedMs = SystemClock.elapsedRealtime() - tIceStart
                            }
                            createdLatch.countDown()
                        }
                        is SkydiveServerEvent.Error -> {
                            errorRef.compareAndSet(
                                null,
                                (ev.code ?: "server_error") to (ev.message ?: "Skydive server error"),
                            )
                            createdLatch.countDown()
                        }
                        else -> Unit
                    }
                }

                override fun onDataChannelClosed() {
                    errorRef.compareAndSet(null, "datachannel_closed" to "skydive_v1 DataChannel closed")
                    createdLatch.countDown()
                }

                override fun onKeyFrameRequested() = Unit

                override fun onError(code: String, message: String) {
                    errorRef.compareAndSet(null, code to message)
                    iceLatch.countDown()
                    createdLatch.countDown()
                }
            },
        )

        return try {
            val offerSdp = webrtc.createGatheredOfferSdp(ICE_GATHER_TIMEOUT_MS)
            val tHs = SystemClock.elapsedRealtime()
            val resp = SkydiveHandshakeClient.createSession(creds, offerSdp, config)
            handshakeMs = SystemClock.elapsedRealtime() - tHs
            handshakeSessionId = resp.sessionId

            tIceStart = SystemClock.elapsedRealtime()
            webrtc.applyAnswerSdp(resp.answerSdp)

            if (!iceLatch.await(12_000L, TimeUnit.MILLISECONDS)) {
                return probeFailure(
                    "ice_timeout",
                    "WebRTC ICE 连接超时（请检查网络/UDP 代理）",
                    sessionId = handshakeSessionId,
                    handshakeMs = handshakeMs,
                )
            }
            errorRef.get()?.let { (code, msg) ->
                return probeFailure(code, msg, sessionId = handshakeSessionId, handshakeMs = handshakeMs, iceMs = iceMs)
            }
            if (!createdLatch.await(10_000L, TimeUnit.MILLISECONDS)) {
                return probeFailure(
                    "session_created_timeout",
                    "DataChannel 已联通但等待 session.created 超时",
                    sessionId = handshakeSessionId,
                    handshakeMs = handshakeMs,
                    iceMs = iceMs,
                )
            }
            errorRef.get()?.let { (code, msg) ->
                return probeFailure(
                    code,
                    msg,
                    sessionId = createdSessionId.get() ?: handshakeSessionId,
                    handshakeMs = handshakeMs,
                    iceMs = iceMs,
                    sessionCreatedMs = sessionCreatedMs,
                )
            }
            val rttMs = runCatching { webrtc.collectRttMs(1_000L) }.getOrNull()
            linkedMapOf(
                "ok" to true,
                "sessionId" to (createdSessionId.get() ?: handshakeSessionId),
                "handshakeMs" to handshakeMs,
                "iceMs" to iceMs,
                "sessionCreatedMs" to sessionCreatedMs,
                "rttMs" to rttMs,
                "errorCode" to null,
                "errorMessage" to null,
            )
        } catch (e: SkydiveHandshakeException) {
            probeFailure(e.code, sanitizeErrorMessage(e.message ?: e.code), handshakeSessionId, handshakeMs, iceMs, sessionCreatedMs)
        } catch (e: Throwable) {
            probeFailure(
                "probe_failed",
                sanitizeErrorMessage(e.message ?: e.javaClass.simpleName),
                handshakeSessionId,
                handshakeMs,
                iceMs,
                sessionCreatedMs,
            )
        } finally {
            runCatching { webrtc.close() }
        }
    }

    private fun probeFailure(
        code: String,
        message: String,
        sessionId: String? = null,
        handshakeMs: Long? = null,
        iceMs: Long? = null,
        sessionCreatedMs: Long? = null,
    ): Map<String, Any?> = linkedMapOf(
        "ok" to false,
        "sessionId" to sessionId,
        "handshakeMs" to handshakeMs,
        "iceMs" to iceMs,
        "sessionCreatedMs" to sessionCreatedMs,
        "rttMs" to null,
        "errorCode" to code,
        "errorMessage" to message,
    )

    // ---- POC 2: startSession & runOnceTask ---------------------------------

    fun startSession(params: StartParams): Map<String, Any?> = startSessionInternal(params).first

    private fun startSessionInternal(params: StartParams): Pair<Map<String, Any?>, ActiveSession?> {
        val micGranted = runCatching { micPermissionChecker() }.getOrDefault(false)
        validateStartParams(params, micPermissionGranted = micGranted)?.let { (code, msg) ->
            return startFailure(code, msg) to null
        }
        val mode = params.captureMode
        if (isDeviceLockedOrScreenOff()) {
            return startFailure(SkydiveSafetyGuard.RULE_LOCKED, "设备当前锁屏或熄屏，请亮屏解锁后再启动") to null
        }

        val (physW, physH) = physicalDisplaySize()
        val streamSize = computeStreamSize(physW, physH, DEFAULT_MAX_LONG_EDGE)
        val geometrySnapshot = if (mode == MODE_BACKGROUND_VIRTUAL) {
            GeometrySnapshot.passthrough(streamSize.width, streamSize.height)
        } else {
            // Video frames are encoded at (streamW x streamH) while main-screen inputs use physical pixels.
            GeometrySnapshot(
                wireW = streamSize.width,
                wireH = streamSize.height,
                videoW = physW,
                videoH = physH,
            )
        }
        val geometry = GeometryTracker(geometrySnapshot)
        val planner = SkydiveActionPlanner(geometry)
        val safetyGuard = SkydiveSafetyGuard(
            policiesProvider = { PhoneControl.peek()?.policies() ?: PhonePolicies() },
            installedPackage = BuildConfig.APPLICATION_ID,
            liveGrants = params.liveGrants,
        )

        val session = ActiveSession(
            params = params,
            physW = physW,
            physH = physH,
            streamW = streamSize.width,
            streamH = streamSize.height,
            geometry = geometry,
            planner = planner,
            safetyGuard = safetyGuard,
            preview = if (!params.once && mode == MODE_BACKGROUND_VIRTUAL && textures != null) {
                SkydivePreview(textures, streamSize.width, streamSize.height, overlayHost.takeIf { params.overlayEnabled }) {
                    asyncExecutor.execute {
                        val owner = active?.takeIf { it.params === params } ?: return@execute
                        teardownSession(owner, false, "user_stopped", null, null)
                    }
                }
            } else null,
            startedAtMs = SystemClock.elapsedRealtime(),
        )

        synchronized(sessionLock) {
            if (params.taskCancellation?.get() == true) return startFailure("cancelled", "任务已取消") to null
            if (active != null) {
                return startFailure("already_active", "已有正在运行的 Skydive 会话，请先停止") to null
            }
            active = session
        }

        try {
            emitPhase(session, PHASE_STARTING)
            registerScreenOffReceiver(session)

            // Validate explicit initialPackage before allocating displays.
            val initPkg = params.initialPackage?.trim()?.takeIf { it.isNotEmpty() }
            if (initPkg != null) {
                val initVerdict = checkLaunchQuerySafety(safetyGuard, initPkg, params.allowSettings)
                if (initVerdict is SkydiveSafetyGuard.Verdict.Block) {
                    throw SessionStartException("safety_blocked", initVerdict.reason)
                }
            }

            // Prepare capture + input backend.
            when (mode) {
                MODE_BACKGROUND_VIRTUAL -> setupBackgroundVirtual(session, initPkg)
                MODE_MAIN_PRIVILEGED -> setupMainPrivileged(session, initPkg)
                MODE_MAIN_A11Y -> setupMainA11y(session, initPkg)
            }

            if (session.stopping.get()) throw SessionStartException("cancelled", "已停止")
            emitPhase(session, PHASE_CONNECTING)
            if (params.drawingEnabled || session.foregroundFeedback || (params.overlayEnabled && !params.once)) {
                annotationOverlay.attach(session.streamW, session.streamH, session.foregroundFeedback)
            }
            if (params.overlayEnabled && !params.once) {
                hudOverlay.show(
                    initialPhase = PHASE_CONNECTING,
                    voice = params.voiceEnabled,
                    initialMicMuted = session.micMuted,
                )
            }
            val canReadDisplay = mode != MODE_BACKGROUND_VIRTUAL ||
                (params.uiContext && Build.VERSION.SDK_INT >= 30 && session.displayId > Display.DEFAULT_DISPLAY)
            if (a11yExecutor.isConnected() && canReadDisplay) {
                val assist = SkydiveUiAssist(
                    displayId = session.displayId,
                    geometry = session.geometry,
                    active = {
                        active === session && !session.stopping.get() && !session.safetyPaused &&
                            session.currentStreamW == session.streamW && session.currentStreamH == session.streamH
                    },
                    passThroughWindow = annotationOverlay::isPassThroughWindow,
                    topPackage = { session.topPackage },
                    allowed = { safetyGuard.checkPackage(it, params.allowSettings) is SkydiveSafetyGuard.Verdict.Allow },
                    onVisibleChange = { since ->
                        val rtc = session.transport.currentActive()?.first
                        if (rtc != null && !rtc.sentFrameSince(since)) requestKeyFrame(session)
                    },
                )
                if (params.uiContext) assist.start()
                session.uiAssist = assist
                if (session.stopping.get()) assist.close()
            }
            val (handshake, _) = connectWebRtcTransport(session)
            if (session.stopping.get()) throw SessionStartException("cancelled", "已停止")
            emitVoiceState(session)

            startTelemetryAndWatchdog(session)

            return linkedMapOf<String, Any?>(
                "ok" to true,
                "sessionId" to handshake.sessionId,
                "captureMode" to mode,
                "streamWidth" to session.streamW,
                "streamHeight" to session.streamH,
                "voiceEnabled" to params.voiceEnabled,
                "micMuted" to session.micMuted,
                "speakerMuted" to session.speakerMuted,
                "errorCode" to null,
                "errorMessage" to null,
            ) to session
        } catch (e: SessionStartException) {
            teardownSession(session, completed = false, stopReason = e.code, errorCode = e.code, errorMessage = e.message)
            return startFailure(e.code, e.message ?: e.code) to null
        } catch (e: SkydiveHandshakeException) {
            val msg = sanitizeErrorMessage(e.message ?: e.code)
            teardownSession(session, completed = false, stopReason = e.code, errorCode = e.code, errorMessage = msg)
            return startFailure(e.code, msg) to null
        } catch (e: Throwable) {
            val msg = sanitizeErrorMessage(e.message ?: e.javaClass.simpleName)
            teardownSession(session, completed = false, stopReason = "start_failed", errorCode = "start_failed", errorMessage = msg)
            return startFailure("start_failed", msg) to null
        }
    }

    /**
     * Single-shot task execution for `PhoneOperatorBridge` experimental channel:
     * starts a `once=true` Skydive session and blocks until `computer.stop`, timeout,
     * safety block, error, or cancellation via [stopSession].
     */
    fun runOnceTask(params: StartParams): Map<String, Any?> {
        val boundedSec = if (params.maxDurationSec > 0) params.maxDurationSec else DEFAULT_ONCE_MAX_DURATION_SEC
        val onceParams = params.copy(once = true, maxDurationSec = boundedSec)
        val (started, session) = startSessionInternal(onceParams)
        if (started["ok"] != true || session == null) {
            val errCode = started["errorCode"] as? String ?: "start_failed"
            val errMsg = started["errorMessage"] as? String ?: "启动 Skydive 失败"
            return linkedMapOf(
                "completed" to false,
                "stopReason" to errCode,
                "actionsExecuted" to 0,
                "summary" to "",
                "topPackage" to null,
                "errorCode" to errCode,
                "errorMessage" to errMsg,
            )
        }
        val waitSec = (onceParams.maxDurationSec.coerceAtLeast(15) + 20).toLong()
        val finished = try {
            session.completionLatch.await(waitSec, TimeUnit.SECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            teardownSession(session, completed = false, stopReason = "cancelled", errorCode = "cancelled", errorMessage = "任务已取消")
            true
        }
        if (!finished) {
            teardownSession(session, completed = false, stopReason = "timeout", errorCode = "timeout", errorMessage = "达到单次任务最大时长")
        }
        val summary = session.completionRef.get() ?: CompletionSummary(
            completed = false,
            stopReason = "stopped",
            actionsExecuted = session.actionsExecuted.get(),
            summary = session.taskReport.text.orEmpty(),
            lastAction = session.lastActionSummary,
            topPackage = session.topPackage,
            errorCode = null,
            errorMessage = null,
        )
        return linkedMapOf(
            "completed" to summary.completed,
            "stopReason" to summary.stopReason,
            "actionsExecuted" to summary.actionsExecuted,
            "summary" to summary.summary,
            "lastAction" to summary.lastAction,
            "topPackage" to summary.topPackage,
            "errorCode" to summary.errorCode,
            "errorMessage" to summary.errorMessage,
        )
    }

    fun sendInstruction(text: String): Map<String, Any?> {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) {
            return mapOf("ok" to false, "errorCode" to "empty_text", "errorMessage" to "指令不能为空")
        }
        val session = active
        if (session == null || session.stopping.get()) {
            return mapOf("ok" to false, "errorCode" to "not_active", "errorMessage" to "当前没有运行中的 Skydive 会话")
        }
        val webrtc = session.transport.currentActive()?.takeIf { it.second == session.readyGeneration }?.first
            ?: return mapOf("ok" to false, "errorCode" to "not_connected", "errorMessage" to "WebRTC 尚未连接")

        // If previously paused by safety, allow resume only when the environment is safe again.
        val resuming = session.safetyPaused
        if (resuming) {
            val (locked, topPkg) = sampleEnvironment(session)
            val verdict = session.safetyGuard.checkEnvironment(locked, topPkg, session.params.allowSettings)
            if (verdict is SkydiveSafetyGuard.Verdict.Block) {
                return mapOf("ok" to false, "errorCode" to verdict.rule, "errorMessage" to verdict.reason)
            }
        }

        val payload = SkydiveEvents.buildInputTextAppend(session.uiAssist?.withHint(trimmed) ?: trimmed)
        val sent = webrtc.sendDataChannelText(payload)
        if (!sent) {
            return mapOf("ok" to false, "errorCode" to "datachannel_unavailable", "errorMessage" to "DataChannel 尚未就绪")
        }
        if (resuming && !session.stopping.get()) {
            session.safetyRule = null
            session.safetyReason = null
            session.safetyGuard.resetFrameMonitor()
            webrtc.setVideoPaused(false)
            session.safetyPaused = false
            emitPhase(session, PHASE_STREAMING)
        }
        asyncExecutor.execute { requestKeyFrame(session) }
        return mapOf("ok" to true, "errorCode" to null, "errorMessage" to null)
    }

    fun handoffToMain(): Map<String, Any?> {
        val session = active
        if (session == null || session.stopping.get()) {
            return mapOf("ok" to false, "moved" to false, "packageName" to null, "errorCode" to "not_active", "errorMessage" to "当前没有运行中的会话")
        }
        if (session.params.captureMode != MODE_BACKGROUND_VIRTUAL) {
            return mapOf("ok" to false, "moved" to false, "packageName" to session.topPackage, "errorCode" to "not_virtual", "errorMessage" to "当前已在主屏运行，无需移交")
        }
        val borrow = session.borrowRef.get()
            ?: return mapOf("ok" to false, "moved" to false, "packageName" to null, "errorCode" to "channel_unavailable", "errorMessage" to "特权通道不可用")
        val reply = runCatching {
            borrow.channel.execute(Bundle().apply { putString(Proto.OP, Proto.OP_SKYDIVE_HANDOFF) })
        }.getOrNull()
        val ok = reply?.getBoolean(Proto.OK) == true
        val moved = ok && reply.getBoolean(Proto.SKYDIVE_HANDOFF_MOVED, false)
        val pkg = reply?.getString(Proto.SKYDIVE_TOP_PKG) ?: session.topPackage
        if (moved) {
            asyncExecutor.execute {
                teardownSession(session, completed = false, stopReason = "handoff_to_main", errorCode = null, errorMessage = null)
            }
        }
        return linkedMapOf(
            "ok" to ok,
            "moved" to moved,
            "packageName" to pkg,
            "errorCode" to if (ok) null else (reply?.getString(Proto.ERROR) ?: "handoff_failed"),
            "errorMessage" to if (ok) null else "移交到主屏失败",
        )
    }

    fun setMicMuted(muted: Boolean): Map<String, Any?> {
        val session = active
        if (session == null || session.stopping.get()) {
            return mapOf("ok" to false, "errorCode" to "not_active", "errorMessage" to "当前没有运行中的 Skydive 会话")
        }
        if (!session.params.voiceEnabled) {
            return mapOf("ok" to false, "errorCode" to "voice_not_enabled", "errorMessage" to "当前会话未开启原生实时语音")
        }
        val webrtc = session.transport.currentActive()?.first
            ?: return mapOf("ok" to false, "errorCode" to "not_connected", "errorMessage" to "WebRTC 尚未连接")
        val ok = webrtc.setMicMuted(muted)
        if (ok) {
            session.micMuted = muted
            emitVoiceState(session)
        }
        return linkedMapOf(
            "ok" to ok,
            "voiceEnabled" to true,
            "micMuted" to session.micMuted,
            "speakerMuted" to session.speakerMuted,
            "errorCode" to if (ok) null else "voice_control_failed",
            "errorMessage" to if (ok) null else "切换麦克风静音失败",
        )
    }

    fun setSpeakerMuted(muted: Boolean): Map<String, Any?> {
        val session = active
        if (session == null || session.stopping.get()) {
            return mapOf("ok" to false, "errorCode" to "not_active", "errorMessage" to "当前没有运行中的 Skydive 会话")
        }
        if (!session.params.voiceEnabled) {
            return mapOf("ok" to false, "errorCode" to "voice_not_enabled", "errorMessage" to "当前会话未开启原生实时语音")
        }
        val webrtc = session.transport.currentActive()?.first
            ?: return mapOf("ok" to false, "errorCode" to "not_connected", "errorMessage" to "WebRTC 尚未连接")
        val ok = webrtc.setSpeakerMuted(muted)
        if (ok) {
            session.speakerMuted = muted
            emitVoiceState(session)
        }
        return linkedMapOf(
            "ok" to ok,
            "voiceEnabled" to true,
            "micMuted" to session.micMuted,
            "speakerMuted" to session.speakerMuted,
            "errorCode" to if (ok) null else "voice_control_failed",
            "errorMessage" to if (ok) null else "切换扬声器静音失败",
        )
    }

    fun resolveConfirm(commandId: String?, approved: Boolean): Map<String, Any?> {
        val session = active
        if (session == null || session.stopping.get()) {
            return mapOf("ok" to false, "errorCode" to "not_active", "errorMessage" to "当前没有运行中的 Skydive 会话")
        }
        return when (val res = session.confirmGate.resolve(commandId, approved)) {
            SkydiveConfirmGate.ResolveResult.NoPending ->
                mapOf("ok" to false, "errorCode" to "no_pending_confirm", "errorMessage" to "当前没有待确认的请求")
            is SkydiveConfirmGate.ResolveResult.Mismatch ->
                mapOf("ok" to false, "errorCode" to "confirm_mismatch", "errorMessage" to "确认请求已过期")
            is SkydiveConfirmGate.ResolveResult.Resolved -> linkedMapOf(
                "ok" to res.ok,
                "commandId" to res.commandId,
                "approved" to approved,
                "errorCode" to if (res.ok) null else "already_resolved",
                "errorMessage" to if (res.ok) null else "该确认请求已处理",
            )
        }
    }

    fun sendAudioClear(): Map<String, Any?> {
        val session = active
        if (session == null || session.stopping.get()) {
            return mapOf("ok" to false, "errorCode" to "not_active", "errorMessage" to "当前没有运行中的 Skydive 会话")
        }
        val webrtc = session.transport.currentActive()?.first
            ?: return mapOf("ok" to false, "errorCode" to "not_connected", "errorMessage" to "WebRTC 尚未连接")
        webrtc.clearAudioPlayout()
        val sent = webrtc.sendDataChannelText(SkydiveEvents.buildAudioClear())
        return linkedMapOf(
            "ok" to sent,
            "errorCode" to if (sent) null else "datachannel_unavailable",
            "errorMessage" to if (sent) null else "DataChannel 尚未就绪",
        )
    }

    fun setPointerEnabled(enabled: Boolean): Boolean {
        val session = active ?: return false
        if (session.stopping.get()) return false
        if (session.foregroundFeedback) {
            session.pointerEnabled = enabled
            if (!enabled) annotationOverlay.clearPointer()
        }
        return true
    }

    fun setPointerGlides(glides: Boolean): Boolean {
        val session = active ?: return false
        if (session.stopping.get()) return false
        session.pointerGlides = glides
        return true
    }

    fun clearAnnotations(): Map<String, Any?> {
        val session = active
        if (session == null || session.stopping.get()) {
            return mapOf("ok" to false, "count" to 0, "errorCode" to "not_active", "errorMessage" to "当前没有运行中的 Skydive 会话")
        }
        onClearAnnotationsHook(session)
        session.transport.currentActive()?.first?.sendDataChannelText(SkydiveEvents.buildAnnotationsClear())
        return mapOf("ok" to true, "count" to 0, "errorCode" to null, "errorMessage" to null)
    }

    fun cancelTask(cancelled: AtomicBoolean) {
        val session = synchronized(sessionLock) {
            cancelled.set(true)
            active?.takeIf { it.params.taskCancellation === cancelled }
        } ?: return
        teardownSession(session, false, "cancelled", "cancelled", "任务已取消")
    }

    fun stopSession(reason: String = "user_stopped"): Map<String, Any?> {
        val session = synchronized(sessionLock) { active }
        if (session != null) {
            teardownSession(session, completed = false, stopReason = reason, errorCode = null, errorMessage = null)
        }
        return mapOf("ok" to true)
    }

    fun shutdown() {
        stopSession("plugin_detached")
        annotationOverlay.detach()
        hudOverlay.detach()
        a11yExecutor.close()
        runCatching { scheduler.shutdownNow() }
        runCatching { commandExecutor.shutdownNow() }
        runCatching { asyncExecutor.shutdownNow() }
    }

    // ---- Capture & backend setup -------------------------------------------

    private fun setupBackgroundVirtual(session: ActiveSession, initialPkg: String?) {
        val bg = BackgroundControl.get(appContext)
        val borrow = bg.borrowForSkydive(mayStart = { !session.stopping.get() }, allowSharedChannel = true)
            ?: throw SessionStartException("privileged_unavailable", "特权后台通道未就绪（请先在「不打扰模式」连接 Shizuku/ADB/Root）")
        session.borrowRef.set(borrow)
        if (session.stopping.get()) {
            session.borrowRef.getAndSet(null)?.let { bg.releaseSkydiveBorrow(it) }
            throw SessionStartException("cancelled", "已停止")
        }

        val baseDpi = appContext.resources.configuration.densityDpi.coerceAtLeast(160)
        val scaledDpi = (baseDpi * minOf(session.streamW, session.streamH) /
            minOf(session.physW, session.physH).coerceAtLeast(1)).coerceIn(213, 480)
        val req = Bundle().apply {
            putString(Proto.OP, Proto.OP_SKYDIVE_START)
            putString(Proto.SKYDIVE_MODE, SkydiveStreamSession.MODE_BACKGROUND_VIRTUAL)
            putInt(Proto.SKYDIVE_WIDTH, session.streamW)
            putInt(Proto.SKYDIVE_HEIGHT, session.streamH)
            putInt(Proto.SKYDIVE_DPI, scaledDpi)
            putInt(Proto.SKYDIVE_FPS, DEFAULT_FPS)
            putInt(Proto.SKYDIVE_BITRATE, DEFAULT_BITRATE)
            if (!initialPkg.isNullOrEmpty()) putString(Proto.SKYDIVE_INITIAL_PKG, initialPkg)
            putStringArrayList(
                Proto.SKYDIVE_DENY_PACKAGES,
                ArrayList(session.safetyGuard.blockedLaunchPackages(session.params.allowSettings)),
            )
        }
        val reply = borrow.channel.execute(req)
        if (!reply.getBoolean(Proto.OK)) {
            val err = reply.getString(Proto.ERROR) ?: "skydive_start_failed"
            val detail = reply.getString(Proto.ERROR_DETAIL)
            throw SessionStartException(err, detail ?: "特权虚拟屏启动失败（$err）")
        }
        session.topPackage = reply.getString(Proto.SKYDIVE_TOP_PKG)
        session.displayId = reply.getInt(Proto.DISPLAY_ID, -1).takeIf { it > 0 } ?: -1
        val socketName = reply.getString(Proto.SKYDIVE_SOCKET_NAME)
        val tcpPort = reply.getInt(Proto.SKYDIVE_TCP_PORT, -1)
        val token = reply.getString(Proto.SKYDIVE_TOKEN).orEmpty()
        if (token.isEmpty() || (socketName.isNullOrEmpty() && tcpPort <= 0)) {
            throw SessionStartException("stream_endpoint_missing", "特权进程未返回有效的视频流端点")
        }
        startPrivilegedStreamReader(session, socketName, tcpPort, token)
    }

    private fun setupMainPrivileged(session: ActiveSession, initialPkg: String?) {
        val bg = BackgroundControl.get(appContext)
        val borrow = bg.borrowForSkydive(mayStart = { !session.stopping.get() }, allowSharedChannel = true)
            ?: throw SessionStartException("privileged_unavailable", "特权通道未就绪（请先在「不打扰模式」连接 Shizuku/ADB/Root）")
        session.borrowRef.set(borrow)
        if (session.stopping.get()) {
            session.borrowRef.getAndSet(null)?.let { bg.releaseSkydiveBorrow(it) }
            throw SessionStartException("cancelled", "已停止")
        }

        val reply = borrow.channel.execute(Bundle().apply {
            putString(Proto.OP, Proto.OP_SKYDIVE_START)
            putString(Proto.SKYDIVE_MODE, SkydiveStreamSession.MODE_MAIN_PRIVILEGED)
        })
        if (!reply.getBoolean(Proto.OK)) {
            val err = reply.getString(Proto.ERROR) ?: "skydive_start_failed"
            throw SessionStartException(err, "特权主屏注入初始化失败（$err）")
        }
        session.topPackage = reply.getString(Proto.SKYDIVE_TOP_PKG)
        startMainProjection(session)

        if (!initialPkg.isNullOrEmpty()) {
            runCatching {
                borrow.channel.execute(Bundle().apply {
                    putString(Proto.OP, Proto.OP_SKYDIVE_LAUNCH)
                    putString(Proto.SKYDIVE_APP_QUERY, initialPkg)
                    putStringArray(Proto.SKYDIVE_APP_CANDIDATES, SkydiveAppAliases.resolve(initialPkg).toTypedArray())
                    putStringArrayList(
                        Proto.SKYDIVE_DENY_PACKAGES,
                        ArrayList(session.safetyGuard.blockedLaunchPackages(session.params.allowSettings)),
                    )
                })
            }.getOrNull()?.getString(Proto.SKYDIVE_TOP_PKG)?.let { session.topPackage = it }
        }
    }

    private fun setupMainA11y(session: ActiveSession, initialPkg: String?) {
        if (!a11yExecutor.isConnected()) {
            throw SessionStartException("a11y_disconnected", "无障碍服务未连接，请先在系统设置开启「DSH 手机操控」")
        }
        session.topPackage = a11yExecutor.foregroundPackage(session.physW, session.physH)
        startMainProjection(session)

        if (!initialPkg.isNullOrEmpty()) {
            val res = a11yExecutor.execute(
                ResolvedAction.LaunchApp(initialPkg),
                session.physW,
                session.physH,
                session.safetyGuard,
                session.params.allowSettings,
            )
            if (res.ok && !res.detail.isNullOrBlank()) {
                session.topPackage = res.detail
            }
        }
    }

    private fun startMainProjection(session: ActiveSession) {
        session.usesProjection = true
        val startRes = SkydiveProjectionService.startCapture(
            appContext = appContext,
            hostActivity = activityProvider(),
            width = session.streamW,
            height = session.streamH,
            fps = DEFAULT_FPS,
            bitrate = DEFAULT_BITRATE,
            sink = { bytes, isKey, isConfig, _, w, h ->
                onIncomingVideoFrame(session, bytes, isKey, isConfig, w, h)
            },
            onStopped = { reason ->
                if (!session.stopping.get()) {
                    asyncExecutor.execute {
                        teardownSession(
                            session,
                            completed = false,
                            stopReason = reason,
                            errorCode = if (reason == "screen_off") SkydiveSafetyGuard.RULE_SCREEN_OFF else reason,
                            errorMessage = if (reason == "screen_off") "屏幕已关闭，已停止录屏" else "主屏录屏已停止",
                        )
                    }
                }
            },
            withMicrophone = session.params.voiceEnabled,
        )
        if (!startRes.ok) {
            val code = startRes.errorCode ?: "projection_denied"
            val msg = if (code == "projection_denied" || code == "projection_cancelled") {
                "未授予屏幕录制权限，已取消启动"
            } else {
                "主屏采集启动失败（$code）"
            }
            throw SessionStartException(code, msg)
        }
    }

    /**
     * Connects to the privileged dual-stack H.264 stream server: prefers abstract [LocalSocket]
     * and seamlessly falls back to `127.0.0.1:tcpPort` if Android 14+/16 SELinux raises EACCES.
     */
    private fun startPrivilegedStreamReader(
        session: ActiveSession,
        socketName: String?,
        tcpPort: Int,
        token: String,
    ) {
        val (sock, input) = openStreamSocket(socketName, tcpPort, token)
        session.socketRef.set(sock)
        if (session.stopping.get()) {
            session.socketRef.getAndSet(null)?.close()
            throw SessionStartException("cancelled", "已停止")
        }
        val thread = Thread({
            val buffered = BufferedInputStream(input, 65536)
            val header = ByteArray(16)
            try {
                while (!session.stopping.get()) {
                    readFully(buffered, header, 16)
                    if (header[0] != SkydiveStreamSession.FRAME_MAGIC_0 ||
                        header[1] != SkydiveStreamSession.FRAME_MAGIC_1
                    ) {
                        throw IOException("invalid frame magic")
                    }
                    val flags = ((header[2].toInt() and 0xFF) shl 8) or (header[3].toInt() and 0xFF)
                    val len = ((header[12].toInt() and 0xFF) shl 24) or
                        ((header[13].toInt() and 0xFF) shl 16) or
                        ((header[14].toInt() and 0xFF) shl 8) or
                        (header[15].toInt() and 0xFF)
                    if (len <= 0 || len > MAX_VIDEO_FRAME_BYTES) {
                        throw IOException("invalid frame length: $len")
                    }
                    val payload = ByteArray(len)
                    readFully(buffered, payload, len)
                    val isKey = (flags and SkydiveStreamSession.FRAME_FLAG_KEYFRAME) != 0
                    val isConfig = (flags and SkydiveStreamSession.FRAME_FLAG_CONFIG) != 0
                    onIncomingVideoFrame(session, payload, isKey, isConfig, session.streamW, session.streamH)
                }
            } catch (_: Throwable) {
                if (!session.stopping.get()) {
                    asyncExecutor.execute {
                        teardownSession(
                            session,
                            completed = false,
                            stopReason = "stream_closed",
                            errorCode = "stream_closed",
                            errorMessage = "特权视频流已断开",
                        )
                    }
                }
            } finally {
                runCatching { sock.close() }
            }
        }, "dsh-skydive-rx").apply {
            isDaemon = true
            start()
        }
        session.readerThread = thread
    }

    private fun openStreamSocket(socketName: String?, tcpPort: Int, token: String): Pair<Closeable, InputStream> {
        val tokenBytes = (token + "\n").toByteArray(Charsets.UTF_8)
        var lastError: Throwable? = null

        if (!socketName.isNullOrEmpty()) {
            try {
                val local = LocalSocket()
                local.connect(LocalSocketAddress(socketName, LocalSocketAddress.Namespace.ABSTRACT))
                local.outputStream.write(tokenBytes)
                local.outputStream.flush()
                return local to local.inputStream
            } catch (e: IOException) {
                lastError = e
            } catch (e: SecurityException) {
                lastError = e
            }
        }

        if (tcpPort > 0) {
            try {
                val tcp = Socket()
                tcp.tcpNoDelay = true
                tcp.connect(InetSocketAddress("127.0.0.1", tcpPort), 3_000)
                tcp.getOutputStream().write(tokenBytes)
                tcp.getOutputStream().flush()
                return tcp to tcp.getInputStream()
            } catch (e: IOException) {
                lastError = e
            }
        }
        throw SessionStartException(
            "stream_connect_failed",
            "无法连接特权视频流（${lastError?.javaClass?.simpleName ?: "unknown"}）",
        )
    }

    private fun onIncomingVideoFrame(
        session: ActiveSession,
        bytes: ByteArray,
        isKeyFrame: Boolean,
        isConfig: Boolean,
        width: Int,
        height: Int,
    ) {
        if (session.stopping.get() || session.safetyPaused) return
        if (width > 0 && height > 0 && (width != session.currentStreamW || height != session.currentStreamH)) {
            session.currentStreamW = width
            session.currentStreamH = height
            if (session.params.drawingEnabled) {
                annotationOverlay.updateStreamSize(width, height)
            }
        }
        if (isConfig) session.cachedConfigFrame = bytes
        if (isKeyFrame && !isConfig) {
            // Check black-frame / FLAG_SECURE suspect only after streaming is active.
            if (session.phase == PHASE_STREAMING && !session.safetyPaused) {
                val verdict = session.safetyGuard.recordIdrFrame(bytes.size, session.topPackage)
                if (verdict is SkydiveSafetyGuard.Verdict.Block) {
                    handleSafetyBlock(session, verdict)
                    return
                }
            }
        }
        session.transport.currentActive()?.first?.submitH264Frame(bytes, isKeyFrame, width, height)
    }

    // ---- WebRTC & DataChannel event loop -----------------------------------

    private fun connectWebRtcTransport(session: ActiveSession): Pair<SkydiveHandshakeResponse, Long> {
        val params = session.params
        val resolvedModel = SkydiveHandshakeClient.resolveModel(params.speed, params.model)
        val config = SkydiveSessionConfig(
            platform = "macos",
            reasoningEffort = normalizeReasoning(params.reasoning),
            model = resolvedModel,
            enableDrawing = params.drawingEnabled || params.once,
            enablePreviews = true,
            enableExtensions = !params.once,
        )
        val creds = SkydiveCredentials(params.accessToken, params.accountId)
        val transportGenRef = AtomicLong(0L)
        val webrtc = createWebRtcSession(session, transportGenRef)
        val transportGen = session.transport.registerInFlight(webrtc)
            ?: run {
                runCatching { webrtc.close() }
                throw IllegalStateException("session_stopped")
            }
        transportGenRef.set(transportGen)

        try {
            val offerSdp = webrtc.createGatheredOfferSdp(
                iceGatherTimeoutMs = ICE_GATHER_TIMEOUT_MS,
                voiceEnabled = params.voiceEnabled,
                voicePlayback = !session.speakerMuted,
            )
            if (params.voiceEnabled && session.micMuted) {
                webrtc.setMicMuted(true)
            }
            if (session.stopping.get()) {
                throw IllegalStateException("session_stopped")
            }
            val handshake = SkydiveHandshakeClient.createSession(creds, offerSdp, config)
            if (session.stopping.get()) {
                throw IllegalStateException("session_stopped")
            }
            session.sessionId = handshake.sessionId

            // Keep codec parameters across reconnects, but only show newly captured content.
            session.cachedConfigFrame?.let { cfg ->
                webrtc.submitH264Frame(cfg, false, session.currentStreamW, session.currentStreamH)
            }
            when (val published = session.transport.publishInFlight(webrtc, transportGen)) {
                SkydiveTransportCoordinator.PublishResult.Stopped -> {
                    throw IllegalStateException("session_stopped")
                }
                is SkydiveTransportCoordinator.PublishResult.Published -> {
                    published.previousActive?.let { prev -> runCatching { prev.close() } }
                }
            }
            if (session.safetyPaused) webrtc.setVideoPaused(true)
            webrtc.applyAnswerSdp(handshake.answerSdp)
            // SDP success does not guarantee the business stream will ever open.
            if (session.readyGeneration != transportGen && session.transport.isCurrent(webrtc, transportGen)) {
                session.readyTimeout = scheduler.schedule({
                    if (session.readyGeneration != transportGen && session.transport.isCurrent(webrtc, transportGen)) {
                        handleTransportDisconnect(session, webrtc, transportGen, "session_created_timeout", "实时会话未就绪")
                    }
                }, 22, TimeUnit.SECONDS)
            }
            return handshake to transportGen
        } catch (t: Throwable) {
            session.transport.clearIfMatches(webrtc, transportGen)
            runCatching { webrtc.close() }
            throw t
        }
    }

    private fun createWebRtcSession(
        session: ActiveSession,
        transportGenRef: AtomicLong,
    ): SkydiveWebRtcSession {
        val selfRef = AtomicReference<SkydiveWebRtcSession?>(null)
        val created = SkydiveWebRtcSession(
            appContext,
            object : SkydiveWebRtcSession.Listener {
                override fun onVideoFrame(frame: PackedFrame) {
                    val preview = session.preview ?: return
                    if (!session.stopping.get() && !session.safetyPaused) preview.submit(frame)
                }

                private fun currentIdentity(): Pair<SkydiveWebRtcSession, Long>? {
                    val self = selfRef.get() ?: return null
                    val gen = transportGenRef.get()
                    if (gen <= 0L || session.stopping.get()) return null
                    if (!session.transport.isCurrent(self, gen)) return null
                    return self to gen
                }

                override fun onConnectionState(state: String) {
                    val (self, gen) = currentIdentity() ?: return
                    when (state.uppercase()) {
                        "CONNECTED" -> {
                            val accepted = session.transport.onConnected(
                                transport = self,
                                gen = gen,
                                nowMs = SystemClock.elapsedRealtime(),
                                backoff = session.reconnectBackoff,
                            )
                            if (!accepted) return
                            cancelDisconnectGraceFuture(session)
                        }
                        "DISCONNECTED" -> {
                            scheduleDisconnectGrace(session, self, gen)
                        }
                        "FAILED", "CLOSED" -> {
                            cancelDisconnectGraceFuture(session)
                            val code = "webrtc_${state.lowercase()}"
                            handleTransportDisconnect(session, self, gen, code, "WebRTC 连接状态：$state")
                        }
                    }
                }

                override fun onDataChannelOpen() = Unit

                override fun onDataChannelMessage(text: String) {
                    val (self, gen) = currentIdentity() ?: return
                    val event = SkydiveEvents.parseServerEvent(text)
                    handleServerEvent(session, self, gen, event)
                }

                override fun onDataChannelClosed() {
                    val (self, gen) = currentIdentity() ?: return
                    cancelDisconnectGraceFuture(session)
                    handleTransportDisconnect(session, self, gen, "datachannel_closed", "DataChannel 已断开")
                }

                override fun onKeyFrameRequested() {
                    val (self, gen) = currentIdentity() ?: return
                    asyncExecutor.execute {
                        if (session.transport.isCurrent(self, gen)) {
                            requestKeyFrame(session, force = true)
                        }
                    }
                }

                override fun onKeepaliveKeyFrameRequested() {
                    val (self, gen) = currentIdentity() ?: return
                    asyncExecutor.execute {
                        if (session.transport.isCurrent(self, gen)) {
                            requestKeyFrame(session, force = false)
                        }
                    }
                }

                override fun onError(code: String, message: String) {
                    currentIdentity() ?: return
                    emitError(code, sanitizeErrorMessage(message), fatal = false)
                }
            },
        )
        selfRef.set(created)
        return created
    }

    private fun scheduleDisconnectGrace(
        session: ActiveSession,
        webrtc: SkydiveWebRtcSession,
        transportGen: Long,
    ) {
        val graceGen = session.transport.onDisconnectedTransient(
            transport = webrtc,
            gen = transportGen,
            backoff = session.reconnectBackoff,
        ) ?: return
        synchronized(session.graceFutureLock) {
            session.disconnectGraceFuture?.cancel(false)
            if (session.stopping.get() || !session.transport.isCurrent(webrtc, transportGen)) {
                session.disconnectGraceFuture = null
                return
            }
            if (!session.safetyPaused) {
                emitPhase(session, PHASE_RECONNECTING)
            }
            session.disconnectGraceFuture = scheduler.schedule({
                handleTransportDisconnect(
                    session = session,
                    originTransport = webrtc,
                    originGen = transportGen,
                    code = "webrtc_disconnected_timeout",
                    message = "WebRTC 连接断开超过 ${DISCONNECT_GRACE_MS / 1000} 秒",
                    requireGraceGen = graceGen,
                )
            }, DISCONNECT_GRACE_MS, TimeUnit.MILLISECONDS)
        }
    }

    private fun cancelDisconnectGraceFuture(session: ActiveSession) {
        synchronized(session.graceFutureLock) {
            session.disconnectGraceFuture?.cancel(false)
            session.disconnectGraceFuture = null
        }
    }

    private fun handleTransportDisconnect(
        session: ActiveSession,
        originTransport: SkydiveWebRtcSession,
        originGen: Long,
        code: String,
        message: String?,
        requireGraceGen: Long? = null,
    ) {
        if (session.stopping.get()) return
        val recoverable = isRecoverableDisconnect(code, session.params.once)
        val action = session.transport.requestDisconnect(
            transport = originTransport,
            gen = originGen,
            code = code,
            message = message,
            recoverable = recoverable,
            requireGraceGen = requireGraceGen,
        )
        when (action) {
            SkydiveTransportCoordinator.DisconnectAction.Ignore,
            SkydiveTransportCoordinator.DisconnectAction.DeferredToActiveReconnect,
            -> return
            is SkydiveTransportCoordinator.DisconnectAction.Teardown -> {
                cancelDisconnectGraceFuture(session)
                asyncExecutor.execute {
                    // A closed channel says nothing about whether the goal was reached.
                    teardownSession(
                        session,
                        completed = false,
                        stopReason = action.code,
                        errorCode = if (action.code == "server_closed" || action.code == "datachannel_closed") null else action.code,
                        errorMessage = if (action.code == "server_closed" || action.code == "datachannel_closed") null else action.message,
                    )
                }
            }
            is SkydiveTransportCoordinator.DisconnectAction.StartReconnectWorker -> {
                cancelDisconnectGraceFuture(session)
                asyncExecutor.execute {
                    runReconnectWorker(session, action.code, action.detachedTransport)
                }
            }
        }
    }

    private fun runReconnectWorker(
        session: ActiveSession,
        initialReason: String,
        initialDetached: SkydiveWebRtcSession?,
    ) {
        var detachedToClose: SkydiveWebRtcSession? = initialDetached
        var currentReason = initialReason
        var completedCleanly = false
        try {
            while (!session.stopping.get()) {
                // Close only the dropped WebRTC transport; keep VirtualDisplay / MediaProjection / overlays alive.
                detachedToClose?.let { old -> runCatching { old.close() } }
                detachedToClose = null
                session.transport.detachActiveForReconnect()?.let { old -> runCatching { old.close() } }
                session.readyTimeout?.cancel(false)
                session.confirmGate.reset()
                session.captionDeduper.clear()
                session.streamingPreviews.clear()

                val decision = session.transport.nextBackoffDecision(
                    nowMs = SystemClock.elapsedRealtime(),
                    backoff = session.reconnectBackoff,
                )
                if (!decision.shouldRetry) {
                    teardownSession(
                        session,
                        completed = false,
                        stopReason = currentReason,
                        errorCode = currentReason,
                        errorMessage = "自动重连失败（已达最大次数 ${session.reconnectBackoff.maxAttempts}）",
                    )
                    completedCleanly = true
                    return
                }
                if (!session.safetyPaused) {
                    emitPhase(session, PHASE_RECONNECTING)
                }
                emitReconnect(
                    attempt = decision.attempt,
                    maxAttempts = session.reconnectBackoff.maxAttempts,
                    reason = currentReason,
                    delayMs = decision.delayMs,
                )

                if (!sleepInterruptibly(decision.delayMs) { session.stopping.get() }) {
                    completedCleanly = true
                    return
                }
                try {
                    val (_, newGen) = connectWebRtcTransport(session)
                    when (val finish = session.transport.finishReconnectAttempt(newGen) { isRecoverableDisconnect(it, session.params.once) }) {
                        SkydiveTransportCoordinator.ReconnectFinish.Done,
                        SkydiveTransportCoordinator.ReconnectFinish.Stopped,
                        -> {
                            completedCleanly = true
                            return
                        }
                        is SkydiveTransportCoordinator.ReconnectFinish.RetryImmediately -> {
                            currentReason = finish.code
                            detachedToClose = finish.detachedTransport
                        }
                        is SkydiveTransportCoordinator.ReconnectFinish.Teardown -> {
                            teardownSession(
                                session,
                                completed = false,
                                stopReason = finish.code,
                                errorCode = finish.code,
                                errorMessage = finish.message,
                            )
                            completedCleanly = true
                            return
                        }
                    }
                } catch (e: SkydiveHandshakeException) {
                    val errMsg = sanitizeErrorMessage(e.message ?: e.code)
                    if (!isRecoverableDisconnect(e.code, session.params.once)) {
                        emitError(e.code, errMsg, fatal = true)
                        teardownSession(
                            session,
                            completed = false,
                            stopReason = e.code,
                            errorCode = e.code,
                            errorMessage = errMsg,
                        )
                        completedCleanly = true
                        return
                    }
                    currentReason = e.code
                } catch (_: Throwable) {
                    currentReason = "transport_error"
                }
            }
        } finally {
            detachedToClose?.let { old -> runCatching { old.close() } }
            if (!completedCleanly) {
                session.transport.clearReconnecting()
            }
        }
    }

    private fun handleServerEvent(
        session: ActiveSession,
        originTransport: SkydiveWebRtcSession,
        originGen: Long,
        event: SkydiveServerEvent,
    ) {
        if (!session.transport.isCurrent(originTransport, originGen)) return
        when (event) {
            is SkydiveServerEvent.SessionCreated -> {
                event.sessionId?.let { session.sessionId = it }
                val accepted = session.transport.onConnected(
                    transport = originTransport,
                    gen = originGen,
                    nowMs = SystemClock.elapsedRealtime(),
                    backoff = session.reconnectBackoff,
                )
                if (!accepted) return
                session.readyGeneration = originGen
                session.readyTimeout?.cancel(false)
                cancelDisconnectGraceFuture(session)
                if (!session.safetyPaused) {
                    emitPhase(session, PHASE_STREAMING)
                }
                asyncExecutor.execute {
                    if (!session.transport.isCurrent(originTransport, originGen)) return@execute
                    sendInitialPromptIfPending(session, originTransport, originGen)
                }
            }
            is SkydiveServerEvent.ComputerLabelUpdated -> {
                val title = event.title?.trim()
                if (!title.isNullOrEmpty()) {
                    session.taskReport.record(title)
                    emitLabel(text = title, streaming = false, source = "label_updated", labelId = event.labelId, showSubtitle = true)
                }
            }
            SkydiveServerEvent.AudioClear -> {
                // Never call clearAudioPlayout() synchronously on signaling_thread (R1).
                asyncExecutor.execute {
                    if (session.transport.isCurrent(originTransport, originGen)) {
                        originTransport.clearAudioPlayout()
                    }
                }
            }
            is SkydiveServerEvent.ComputerCommands -> {
                if (event.previewUpdates.isNotEmpty()) {
                    handlePreviewUpdates(session, event.previewUpdates)
                }
                val stamped = if (event.updates.isNotEmpty()) {
                    session.confirmGate.stampBatchAndApplyCancellations(event.updates)
                } else {
                    emptyList()
                }
                if (stamped.isNotEmpty()) {
                    commandExecutor.execute {
                        executeCommandBatch(session, originTransport, originGen, stamped)
                    }
                }
            }
            is SkydiveServerEvent.Error -> {
                val code = event.code ?: "server_error"
                val msg = sanitizeErrorMessage(event.message ?: code)
                if (code == "session_expired") {
                    emitError(code, msg, fatal = session.params.once)
                    handleTransportDisconnect(session, originTransport, originGen, code, msg)
                    return
                }
                val fatal = code == "rate_limit_exceeded" || code == "unauthorized" || code == "forbidden"
                emitError(code, msg, fatal = fatal)
                if (fatal) {
                    asyncExecutor.execute {
                        if (session.transport.isCurrent(originTransport, originGen)) {
                            teardownSession(session, completed = false, stopReason = code, errorCode = code, errorMessage = msg)
                        }
                    }
                }
            }
            is SkydiveServerEvent.SessionClosed -> {
                val reason = event.reason?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: "server_closed"
                handleTransportDisconnect(session, originTransport, originGen, reason, event.message ?: "服务端已关闭会话")
            }
            is SkydiveServerEvent.SafetyFinished -> {
                if (event.outcome.equals("blocked", ignoreCase = true) && !event.explanation.isNullOrBlank()) {
                    emitLabel(text = event.explanation, streaming = false, source = "safety", showSubtitle = true)
                }
            }
            SkydiveServerEvent.InputAccepted,
            SkydiveServerEvent.SafetyStarted,
            SkydiveServerEvent.TelemetryReport,
            is SkydiveServerEvent.Other -> Unit
        }
    }

    private fun handlePreviewUpdates(session: ActiveSession, previews: List<SkydivePreviewUpdate>) {
        for (p in previews) {
            if (p.op == "cancelled" || p.op == "cancel") {
                session.streamingPreviews.remove(p.commandId)
                session.streamingLooks.remove(p.commandId)
                session.confirmGate.cancelById(p.commandId)
                session.captionDeduper.forgetId(p.commandId)
                annotationOverlay.cancelStreamingCallout(p.commandId)
                annotationOverlay.cancelSubtitle(p.commandId)
                annotationOverlay.endStroke(p.commandId)
                continue
            }
            if (p.appendPoints.isNotEmpty()) {
                if (session.params.drawingEnabled) annotationOverlay.previewStroke(p)
                continue
            }
            if (session.streamingLooks.size > 64) session.streamingLooks.clear()
            val before = session.streamingLooks[p.commandId]
            val look = PreviewLook(
                anchor = p.anchorPoint ?: before?.anchor,
                accentColor = p.color?.let { SkydiveAnnotationStore.parseDrawingColor(it) } ?: before?.accentColor,
                fillColor = p.fill?.let { SkydiveAnnotationStore.parseDrawingColor(it) } ?: before?.fillColor,
                textStyle = p.textStyle ?: before?.textStyle,
                size = p.size ?: before?.size,
                isPlatter = p.commandType?.lowercase()?.endsWith("platter") == true || before?.isPlatter == true,
            )
            session.streamingLooks[p.commandId] = look

            val rawNext = when (p.op) {
                "begin" -> p.preview ?: p.appendText ?: ""
                "delta" -> {
                    val prev = session.streamingPreviews[p.commandId].orEmpty()
                    // A place or a colour can come on its own, for words that are already up.
                    if (p.appendText != null) prev + p.appendText else (p.preview ?: prev)
                }
                else -> continue
            }
            val nextText = if (rawNext.length > SkydiveEvents.MAX_TEXT_CHARS) {
                rawNext.take(SkydiveEvents.MAX_TEXT_CHARS)
            } else {
                rawNext
            }
            if (session.streamingPreviews.size > 64) {
                session.streamingPreviews.clear()
            }
            if (session.streamingPreviews.put(p.commandId, nextText) == nextText && look == before) continue
            val line = SkydiveDisplayText.visible(nextText) ?: continue
            val placed = look.anchor != null && session.params.drawingEnabled
            if (placed) {
                // Written where it was put. Words the caption was already saying go there with it.
                annotationOverlay.upsertStreamingCallout(
                    commandId = p.commandId,
                    at = look.anchor!!,
                    text = line,
                    accentColor = look.accentColor ?: SkydiveAnnotationStore.DEFAULT_COLOR_ARGB,
                    textStyle = look.textStyle,
                    isPlatter = look.isPlatter,
                    fillColor = look.fillColor,
                    size = look.size,
                )
            }
            emitLabel(
                text = line,
                streaming = true,
                source = "preview",
                labelId = p.commandId,
                showSubtitle = !placed,
                accentColor = look.accentColor,
                textStyle = look.textStyle,
            )
        }
    }

    private fun sendInitialPromptIfPending(
        session: ActiveSession,
        originTransport: SkydiveWebRtcSession,
        originGen: Long,
    ) {
        val rawPrompt = session.params.prompt.trim()
        if (rawPrompt.isEmpty() || !session.initialPromptSent.compareAndSet(false, true)) return
        if (!session.transport.isCurrent(originTransport, originGen)) {
            session.initialPromptSent.set(false)
            return
        }
        val prompt = if (session.params.once) SkydiveTaskReport.prompt(rawPrompt) else rawPrompt
        val finalPrompt = session.uiAssist?.withHint(prompt, rawPrompt) ?: prompt
        if (!session.transport.isCurrent(originTransport, originGen)) {
            session.initialPromptSent.set(false)
            return
        }
        if (!originTransport.sendDataChannelText(SkydiveEvents.buildInputTextAppend(finalPrompt))) {
            session.initialPromptSent.set(false)
            handleTransportDisconnect(session, originTransport, originGen, "datachannel_closed", "首条指令未送达")
        }
    }

    private fun executeCommandBatch(
        session: ActiveSession,
        originTransport: SkydiveWebRtcSession,
        originGen: Long,
        stampedUpdates: List<SkydiveConfirmGate.StampedUpdate>,
    ) {
        fun isStillCurrent(): Boolean =
            !session.stopping.get() && session.transport.isCurrent(originTransport, originGen)

        runSkydiveCommandBatch(
            stampedUpdates = stampedUpdates,
            confirmGate = session.confirmGate,
            confirmTimeoutMs = CONFIRM_TIMEOUT_MS,
            isTransportCurrent = ::isStillCurrent,
            isSafetyPaused = { session.safetyPaused },
            sampleEnvironment = { sampleEnvironment(session) },
            onConfirmRequest = { commandId, prompt -> emitConfirmRequest(commandId, prompt) },
            onConfirmResolved = { commandId, approved, failCode -> emitConfirmResolved(commandId, approved, failCode) },
            onTaskTitle = { title ->
                session.focusTitle = title
                if (session.params.overlayEnabled && !session.params.once) {
                    hudOverlay.updateFocus(title)
                }
                emitLabel(text = title, streaming = false, source = "task", showSubtitle = true)
            },
            onTaskFinished = session.taskReport::finish,
            onHover = { move ->
                val hover = session.planner.hoverIfIdle(move)
                if (hover != null && session.pointerEnabled) {
                    annotationOverlay.showPointer(hover, session.physW, session.physH)
                }
                hover != null
            },
            onDrawingCommand = { commandId, cmd ->
                session.streamingPreviews.remove(commandId)
                session.streamingLooks.remove(commandId)
                annotationOverlay.endStroke(commandId, commit = cmd is SkydiveCommand.DrawPolyline || cmd is SkydiveCommand.DrawInk)
                handleDrawingCommand(session, commandId, cmd)
            },
            onExecuteActionCommand = { update, _, summary, initialLocked, initialTopPkg ->
                var locked = initialLocked
                var topPkg = initialTopPkg
                var needsEnvResample = false
                var sawStop = false
                var cmdError: String? = null
                val planned = session.planner.plan(update.command)

                fun refuse(verdict: SkydiveSafetyGuard.Verdict.Block) {
                    if (verdict.pauseSession) handleSafetyBlock(session, verdict) else emitSafety(session, verdict, paused = false)
                    cmdError = "safety_blocked"
                }

                for (act in planned) {
                    if (!isStillCurrent()) {
                        return@runSkydiveCommandBatch BatchActionOutcome(
                            errorCode = null,
                            locked = locked,
                            topPkg = topPkg,
                            needsEnvResample = needsEnvResample,
                            sawStop = sawStop,
                            abortedByTransportChange = true,
                        )
                    }
                    if (act is ResolvedAction.Stop) {
                        sawStop = true
                        continue
                    }
                    if (act is ResolvedAction.NoOp) continue

                    if (needsEnvResample) {
                        val fresh = sampleEnvironment(session)
                        locked = fresh.first
                        topPkg = fresh.second
                        session.topPackage = topPkg
                        needsEnvResample = false
                    }

                    val safetyVerdict = checkActionSafety(session, act, locked, topPkg)
                    if (safetyVerdict is SkydiveSafetyGuard.Verdict.Block) {
                        refuse(safetyVerdict)
                        break
                    }

                    if (act is ResolvedAction.Sleep) {
                        if (!sleepInterruptibly(act.ms) { !isStillCurrent() || session.safetyPaused }) {
                            cmdError = if (session.safetyPaused) "safety_blocked" else "cancelled"
                            break
                        }
                        needsEnvResample = true
                        continue
                    }
                    val execResult = dispatchResolvedAction(session, act, ::isStillCurrent)
                    if (!isStillCurrent()) {
                        return@runSkydiveCommandBatch BatchActionOutcome(
                            errorCode = null,
                            locked = locked,
                            topPkg = topPkg,
                            needsEnvResample = needsEnvResample,
                            sawStop = sawStop,
                            abortedByTransportChange = true,
                        )
                    }
                    if (execResult.blocked != null) {
                        refuse(execResult.blocked)
                        break
                    }
                    if (!execResult.ok) {
                        cmdError = execResult.errorCode ?: "io_error"
                        if (cmdError == "locked") {
                            locked = true
                            handleSafetyBlock(
                                session,
                                SkydiveSafetyGuard.Verdict.Block(
                                    rule = SkydiveSafetyGuard.RULE_LOCKED,
                                    reason = "设备已锁屏，操作被拒绝。",
                                ),
                            )
                        }
                        break
                    }
                    val prevTopPkg = session.topPackage
                    execResult.topPackage?.let {
                        topPkg = it
                        session.topPackage = it
                    }
                    val pageNavigated = act is ResolvedAction.LaunchApp ||
                        (act is ResolvedAction.SystemGesture && act.name.equals("home", ignoreCase = true)) ||
                        (act is ResolvedAction.Key && act.keyCode == android.view.KeyEvent.KEYCODE_HOME) ||
                        (!prevTopPkg.isNullOrBlank() && !topPkg.isNullOrBlank() && prevTopPkg != topPkg)
                    if (pageNavigated) {
                        clearDrawingsOnPageChange(session)
                    }
                    if (shouldResampleEnvironmentAfter(act)) {
                        needsEnvResample = true
                    }
                }

                if (cmdError == null && planned.any { it !is ResolvedAction.NoOp && it !is ResolvedAction.Sleep }) {
                    val steps = session.actionsExecuted.incrementAndGet()
                    session.lastActionSummary = summary
                    if (session.params.overlayEnabled && !session.params.once) {
                        hudOverlay.updateTelemetry(
                            topPackage = topPkg,
                            appLabel = resolveAppLabel(topPkg),
                            actionsExecuted = steps,
                        )
                    }
                    asyncExecutor.execute { requestKeyFrame(session, force = true) }
                }
                BatchActionOutcome(
                    errorCode = cmdError,
                    locked = locked,
                    topPkg = topPkg,
                    needsEnvResample = needsEnvResample,
                    sawStop = sawStop,
                )
            },
            onEmitAction = { commandId, cmdType, summary, status, errorCode, topPkg ->
                emitAction(commandId, cmdType, summary, status, errorCode, topPkg)
            },
            onSendAck = { results ->
                // Strictly ACK through originTransport so results never leak across reconnects (R3).
                val ackJson = SkydiveEvents.buildCommandResults(results)
                if (!originTransport.sendDataChannelText(ackJson)) {
                    handleTransportDisconnect(session, originTransport, originGen, "datachannel_closed", "操作回执未送达")
                }
            },
            onTerminalStopOrHangup = { sawHangup, sawStop ->
                if (sawHangup || (sawStop && session.params.once)) {
                    // Protocol §5.2: drain DataChannel bufferedAmount == 0 + 50ms grace (max 500ms) before closing.
                    val deadline = SystemClock.elapsedRealtime() + 500L
                    while (isStillCurrent() && SystemClock.elapsedRealtime() < deadline && originTransport.bufferedAmount() > 0L) {
                        try {
                            Thread.sleep(10L)
                        } catch (_: InterruptedException) {
                            Thread.currentThread().interrupt()
                            break
                        }
                    }
                    if (isStillCurrent()) {
                        try {
                            Thread.sleep(50L)
                        } catch (_: InterruptedException) {
                            Thread.currentThread().interrupt()
                        }
                    }
                    if (isStillCurrent()) {
                        teardownSession(
                            session,
                            completed = true,
                            stopReason = if (sawHangup) "hangup" else "computer_stop",
                            errorCode = null,
                            errorMessage = null,
                        )
                    }
                }
            },
        )
    }

    private fun handleDrawingCommand(session: ActiveSession, commandId: String, cmd: SkydiveCommand): String? {
        val isTextInk = cmd is SkydiveCommand.DrawInk &&
            cmd.tool.trim().lowercase() in setOf("text1", "text", "label")
        val caption = when {
            cmd is SkydiveCommand.DrawLabel -> cmd.text
            cmd is SkydiveCommand.DrawPlatter -> cmd.text
            isTextInk -> (cmd as SkydiveCommand.DrawInk).text
            else -> null
        }?.trim()
        if (cmd is SkydiveCommand.DrawPolyline && cmd.points.isEmpty()) return "malformed_drawing"
        if (cmd is SkydiveCommand.DrawLabel && caption.isNullOrEmpty()) return "malformed_drawing"
        if (!caption.isNullOrEmpty()) {
            session.taskReport.record(caption)
            val anchored = when (cmd) {
                is SkydiveCommand.DrawLabel -> cmd.positioned
                is SkydiveCommand.DrawPlatter -> cmd.positioned
                is SkydiveCommand.DrawInk -> cmd.points.isNotEmpty()
                else -> false
            }
            val accentColor = when (cmd) {
                is SkydiveCommand.DrawLabel -> (cmd.style.color ?: cmd.style.stroke ?: cmd.style.fill)
                is SkydiveCommand.DrawPlatter -> (cmd.style.color ?: cmd.style.stroke ?: cmd.style.fill)
                is SkydiveCommand.DrawInk -> cmd.color
                else -> null
            }?.let { SkydiveAnnotationStore.parseDrawingColor(it) }
            // Text with a place is written there and nowhere else, taking along whatever the caption
            // was already saying of it; text without one (ink text included) goes to the caption.
            if (anchored && session.params.drawingEnabled) {
                emitLabel(text = caption, streaming = false, source = "draw_label", labelId = commandId, showSubtitle = false)
            } else {
                emitLabel(
                    text = caption,
                    streaming = false,
                    source = "draw_label",
                    labelId = commandId,
                    showSubtitle = true,
                    accentColor = accentColor,
                    textStyle = when (cmd) {
                        is SkydiveCommand.DrawLabel -> cmd.style.textStyle
                        is SkydiveCommand.DrawPlatter -> cmd.style.textStyle
                        else -> null
                    },
                )
                return null
            }
        }
        if (!session.params.drawingEnabled) {
            return null
        }
        val drawing = if (!caption.isNullOrEmpty()) {
            val line = SkydiveDisplayText.visible(caption) ?: return null
            when (cmd) {
                is SkydiveCommand.DrawLabel -> cmd.copy(text = line)
                is SkydiveCommand.DrawPlatter -> cmd.copy(text = line)
                is SkydiveCommand.DrawInk -> cmd.copy(text = line)
                else -> cmd
            }
        } else cmd
        return onDrawingCommandHook(session, commandId, drawing)
    }

    private fun onDrawingCommandHook(session: ActiveSession, commandId: String, cmd: SkydiveCommand): String? {
        return when (val res = annotationOverlay.applyCommand(commandId, cmd)) {
            is SkydiveAnnotationStore.ApplyResult.Ok -> {
                if (res.changed) {
                    hudOverlay.updateDrawingCount(res.count)
                    emitDrawingState(res.count)
                    // Gently refresh a video keyframe (debounced 1500ms) so Skydive sees its rendered marks even on static screens.
                    asyncExecutor.execute { requestKeyFrame(session, force = false) }
                }
                null
            }
            is SkydiveAnnotationStore.ApplyResult.Error -> res.code
        }
    }

    private fun clearDrawingsOnPageChange(session: ActiveSession) {
        if (annotationOverlay.count() <= 0) return
        annotationOverlay.clearDrawingsOnly()
        hudOverlay.updateDrawingCount(0)
        emitDrawingState(0)
    }

    private fun onClearAnnotationsHook(session: ActiveSession) {
        annotationOverlay.clearAll()
        hudOverlay.updateDrawingCount(0)
        emitDrawingState(0)
    }

    private fun shouldResampleEnvironmentAfter(action: ResolvedAction): Boolean = when (action) {
        is ResolvedAction.LaunchApp,
        is ResolvedAction.Tap,
        is ResolvedAction.LongPress,
        is ResolvedAction.TapText,
        is ResolvedAction.TouchUp,
        is ResolvedAction.Swipe,
        is ResolvedAction.Pinch,
        is ResolvedAction.Text,
        is ResolvedAction.SystemGesture,
        is ResolvedAction.Key,
        is ResolvedAction.Sleep,
        -> true
        else -> false
    }

    private fun checkActionSafety(
        session: ActiveSession,
        action: ResolvedAction,
        isLocked: Boolean,
        topPackage: String?,
    ): SkydiveSafetyGuard.Verdict {
        if (isLocked) {
            return session.safetyGuard.checkEnvironment(true, topPackage, session.params.allowSettings)
        }
        if (action is ResolvedAction.Key) {
            val keyVerdict = session.safetyGuard.checkKeyCode(action.keyCode)
            if (keyVerdict is SkydiveSafetyGuard.Verdict.Block) return keyVerdict
            // Allow HOME key to leave own_app cleanly on main screen.
            if (action.keyCode == android.view.KeyEvent.KEYCODE_HOME) return SkydiveSafetyGuard.Verdict.Allow
        }
        if (action is ResolvedAction.SystemGesture && action.name.equals("home", ignoreCase = true)) {
            return SkydiveSafetyGuard.Verdict.Allow
        }
        if (action is ResolvedAction.LaunchApp) {
            return checkLaunchQuerySafety(session.safetyGuard, action.app, session.params.allowSettings)
        }
        if (action is ResolvedAction.Sleep || action is ResolvedAction.Stop || action is ResolvedAction.NoOp) {
            return SkydiveSafetyGuard.Verdict.Allow
        }
        return session.safetyGuard.checkEnvironment(false, topPackage, session.params.allowSettings)
    }

    private fun checkLaunchQuerySafety(
        guard: SkydiveSafetyGuard,
        query: String,
        allowSettings: Boolean,
    ): SkydiveSafetyGuard.Verdict {
        val trimmed = query.trim()
        if (PACKAGE_REGEX.matches(trimmed)) {
            val v = guard.checkPackage(trimmed, allowSettings)
            if (v is SkydiveSafetyGuard.Verdict.Block) return v
        }
        for (candidate in SkydiveAppAliases.resolve(trimmed)) {
            val v = guard.checkPackage(candidate, allowSettings)
            if (v is SkydiveSafetyGuard.Verdict.Block) return v
        }
        return SkydiveSafetyGuard.Verdict.Allow
    }

    private data class ActionExecOutcome(
        val ok: Boolean,
        val errorCode: String? = null,
        val topPackage: String? = null,
        val blocked: SkydiveSafetyGuard.Verdict.Block? = null,
    )

    private fun dispatchResolvedAction(
        session: ActiveSession, action: ResolvedAction, isCurrent: () -> Boolean,
    ): ActionExecOutcome {
        val assist = session.uiAssist
        val before = assist?.beforeAction(action)
        val resolved = when (action) {
            is ResolvedAction.TapText -> {
                if (assist == null) return ActionExecOutcome(false, "tap_text_unavailable")
                before?.findText(action.text) ?: return ActionExecOutcome(false, "text_not_found")
            }
            is ResolvedAction.Tap -> before?.refine(action) ?: action
            else -> action
        }
        if (!isCurrent() || session.safetyPaused) return ActionExecOutcome(false, "cancelled")
        val showPointer = session.pointerEnabled && when (resolved) {
            is ResolvedAction.Tap, is ResolvedAction.LongPress, is ResolvedAction.Swipe, is ResolvedAction.Pinch,
            is ResolvedAction.TouchDown, is ResolvedAction.TouchMove, is ResolvedAction.TouchUp -> true
            else -> false
        }
        if (showPointer) {
            // An accessibility gesture runs along its path at an even pace, whatever was asked for.
            val even = resolved is ResolvedAction.Swipe && session.params.captureMode == MODE_MAIN_A11Y
            val shown = if (even) (resolved as ResolvedAction.Swipe).copy(easeOut = false) else resolved
            val touchesDown = resolved is ResolvedAction.Tap || resolved is ResolvedAction.LongPress ||
                resolved is ResolvedAction.TouchDown || resolved is ResolvedAction.Swipe
            if (session.pointerGlides && touchesDown) {
                annotationOverlay.leadPointer(shown, session.physW, session.physH)
                val refused = if (!isCurrent() || session.safetyPaused) ActionExecOutcome(false, "cancelled") else {
                    // Another page may have come up while the pointer was on its way.
                    val (locked, top) = sampleEnvironment(session)
                    (checkActionSafety(session, resolved, locked, top) as? SkydiveSafetyGuard.Verdict.Block)
                        ?.let { ActionExecOutcome(false, "safety_blocked", top, blocked = it) }
                }
                if (refused != null) {
                    annotationOverlay.clearPointer()
                    return refused
                }
            } else {
                annotationOverlay.showPointer(shown, session.physW, session.physH)
            }
        }
        val result = injectAction(session, resolved)
        if (session.params.uiContext && shouldResampleEnvironmentAfter(resolved)) {
            assist?.afterAction(before.takeIf { result.ok })
        }
        if (showPointer && !result.ok) annotationOverlay.clearPointer()
        return result
    }

    private fun injectAction(session: ActiveSession, action: ResolvedAction): ActionExecOutcome {
        if (session.params.captureMode == MODE_MAIN_A11Y) {
            val r = a11yExecutor.execute(action, session.physW, session.physH, session.safetyGuard, session.params.allowSettings)
            // Re-sample before the next input, not while the previous tap's transition is starting.
            return ActionExecOutcome(r.ok, r.errorCode)
        }

        // Privileged execution (`background_virtual` or `main_privileged`).
        val borrow = session.borrowRef.get()
            ?: return ActionExecOutcome(false, "channel_unavailable")

        if (action is ResolvedAction.LaunchApp) {
            val reply = runCatching {
                borrow.channel.execute(Bundle().apply {
                    putString(Proto.OP, Proto.OP_SKYDIVE_LAUNCH)
                    putString(Proto.SKYDIVE_APP_QUERY, action.app)
                    putStringArray(Proto.SKYDIVE_APP_CANDIDATES, SkydiveAppAliases.resolve(action.app).toTypedArray())
                    putStringArrayList(
                        Proto.SKYDIVE_DENY_PACKAGES,
                        ArrayList(session.safetyGuard.blockedLaunchPackages(session.params.allowSettings)),
                    )
                })
            }.getOrNull() ?: return ActionExecOutcome(false, "ipc_error")
            val ok = reply.getBoolean(Proto.OK)
            val top = reply.getString(Proto.SKYDIVE_TOP_PKG)
            return ActionExecOutcome(ok, if (ok) null else (reply.getString(Proto.ERROR) ?: "launch_failed"), top)
        }

        val bundle = Bundle().apply { putString(Proto.OP, Proto.OP_SKYDIVE_INJECT) }
        when (action) {
            is ResolvedAction.Tap -> {
                bundle.putString(Proto.SKYDIVE_ACTION, "tap")
                bundle.putInt(Proto.X, action.x)
                bundle.putInt(Proto.Y, action.y)
            }
            is ResolvedAction.LongPress -> {
                bundle.putString(Proto.SKYDIVE_ACTION, "long_press")
                bundle.putInt(Proto.X, action.x)
                bundle.putInt(Proto.Y, action.y)
                bundle.putLong(Proto.DURATION_MS, action.durationMs)
            }
            is ResolvedAction.TouchDown -> {
                bundle.putString(Proto.SKYDIVE_ACTION, "touch_down")
                bundle.putInt(Proto.X, action.x)
                bundle.putInt(Proto.Y, action.y)
            }
            is ResolvedAction.TouchMove -> {
                bundle.putString(Proto.SKYDIVE_ACTION, "touch_move")
                bundle.putInt(Proto.X, action.x)
                bundle.putInt(Proto.Y, action.y)
            }
            is ResolvedAction.TouchUp -> {
                bundle.putString(Proto.SKYDIVE_ACTION, "touch_up")
                bundle.putInt(Proto.X, action.x)
                bundle.putInt(Proto.Y, action.y)
            }
            is ResolvedAction.Swipe -> {
                bundle.putString(Proto.SKYDIVE_ACTION, "swipe")
                bundle.putInt(Proto.X, action.x0)
                bundle.putInt(Proto.Y, action.y0)
                bundle.putInt(Proto.X2, action.x1)
                bundle.putInt(Proto.Y2, action.y1)
                bundle.putLong(Proto.DURATION_MS, action.durationMs)
                bundle.putBoolean(Proto.SKYDIVE_EASE_OUT, action.easeOut)
                if (action.settleHoldMs > 0L) {
                    bundle.putLong(Proto.SKYDIVE_SETTLE_HOLD_MS, action.settleHoldMs)
                }
            }
            is ResolvedAction.Pinch -> {
                bundle.putString(Proto.SKYDIVE_ACTION, "pinch")
                bundle.putInt(Proto.SKYDIVE_CX, action.cx)
                bundle.putInt(Proto.SKYDIVE_CY, action.cy)
                bundle.putFloat(Proto.SKYDIVE_START_SPAN, action.startHalfSpan)
                bundle.putFloat(Proto.SKYDIVE_END_SPAN, action.endHalfSpan)
                bundle.putLong(Proto.DURATION_MS, action.durationMs)
            }
            is ResolvedAction.SystemGesture -> {
                bundle.putString(Proto.SKYDIVE_ACTION, "system_gesture")
                bundle.putString(Proto.GESTURE, action.name)
            }
            is ResolvedAction.Key -> {
                bundle.putString(Proto.SKYDIVE_ACTION, "key")
                bundle.putInt(Proto.SKYDIVE_KEY_CODE, action.keyCode)
            }
            is ResolvedAction.Text -> {
                bundle.putString(Proto.SKYDIVE_ACTION, "text")
                bundle.putString(Proto.TEXT, action.text)
            }
            else -> return ActionExecOutcome(true)
        }

        val reply = runCatching { borrow.channel.execute(bundle) }.getOrNull()
            ?: return ActionExecOutcome(false, "ipc_error")
        val ok = reply.getBoolean(Proto.OK)
        val top = reply.getString(Proto.SKYDIVE_TOP_PKG)
        return ActionExecOutcome(ok, if (ok) null else (reply.getString(Proto.ERROR) ?: "inject_failed"), top)
    }

    // ---- Telemetry, screen-off & safety ------------------------------------

    private fun startTelemetryAndWatchdog(session: ActiveSession) {
        if (session.stopping.get()) return
        val telemetry = scheduler.scheduleAtFixedRate({
            if (session.stopping.get()) return@scheduleAtFixedRate
            try {
                val tick = session.telemetryTicks.incrementAndGet()
                val nowElapsed = SystemClock.elapsedRealtime()
                session.transport.checkHealthyReset(nowElapsed, session.reconnectBackoff)

                val (locked, topPkg) = sampleEnvironment(session)
                val prevTopPkg = session.topPackage
                if (!topPkg.isNullOrBlank()) {
                    session.topPackage = topPkg
                    if (!prevTopPkg.isNullOrBlank() && prevTopPkg != topPkg) {
                        clearDrawingsOnPageChange(session)
                    }
                }
                val webrtc = session.transport.currentActive()?.first
                val stats: FrameStats? = webrtc?.frameStats()
                if (tick == 1L || tick % 2L == 0L) {
                    val net = runCatching { webrtc?.collectNetworkStats(250L) }.getOrNull()
                    if (net != null) {
                        session.lastRttMs = net.rttMs
                        session.lastFractionLost = net.fractionLost
                        if (tick % 2L == 0L && session.phase == PHASE_STREAMING && !session.transport.isReconnecting()) {
                            val prevTier = session.bitrateController.currentTierIndex()
                            val adj = session.bitrateController.observe(
                                NetworkSample(rttMs = net.rttMs, fractionLost = net.fractionLost),
                            )
                            val targetBps = when (adj) {
                                is AdaptiveBitrateController.Adjustment.Decrease -> adj.targetBps
                                is AdaptiveBitrateController.Adjustment.Increase -> adj.targetBps
                                AdaptiveBitrateController.Adjustment.Hold -> null
                            }
                            if (targetBps != null) {
                                if (applyVideoBitrate(session, targetBps)) {
                                    session.appliedBitrateBps = targetBps
                                } else {
                                    session.bitrateController.revertTier(prevTier)
                                }
                            }
                        }
                    }
                }
                val rttMs = session.lastRttMs
                val elapsedSec = ((nowElapsed - session.startedAtMs) / 1000L).coerceAtLeast(0L)

                if (locked) {
                    handleSafetyBlock(
                        session,
                        SkydiveSafetyGuard.Verdict.Block(
                            rule = SkydiveSafetyGuard.RULE_LOCKED,
                            reason = "检测到设备已锁屏，已熔断停止操控。",
                        ),
                    )
                } else if (!session.safetyPaused && topPkg != null) {
                    val verdict = session.safetyGuard.checkPackage(topPkg, session.params.allowSettings)
                    // On main screen right after launch, allow the model to navigate away from own_app
                    // via launch_app/home rather than immediately killing the session before step 1.
                    val allowOwnAppStartupGrace =
                        verdict is SkydiveSafetyGuard.Verdict.Block &&
                            verdict.rule == SkydiveSafetyGuard.RULE_OWN_APP &&
                            session.params.captureMode != MODE_BACKGROUND_VIRTUAL &&
                            session.actionsExecuted.get() == 0
                    if (verdict is SkydiveSafetyGuard.Verdict.Block && !allowOwnAppStartupGrace) {
                        handleSafetyBlock(session, verdict)
                    }
                }

                if (session.params.overlayEnabled && !session.params.once) {
                    val appLabel = resolveAppLabel(topPkg)
                    session.preview?.update(appLabel, session.actionsExecuted.get())
                    hudOverlay.updateTelemetry(
                        topPackage = topPkg,
                        appLabel = appLabel,
                        actionsExecuted = session.actionsExecuted.get(),
                    )
                }

                emitEvent(
                    linkedMapOf(
                        "type" to "telemetry",
                        "fps" to (stats?.recentFps ?: 0.0),
                        "width" to (stats?.width ?: session.currentStreamW),
                        "height" to (stats?.height ?: session.currentStreamH),
                        "framesSubmitted" to (stats?.framesSubmitted ?: 0L),
                        "previewTextureId" to session.preview?.textureId,
                        "previewFloating" to (session.preview?.floating == true),
                        "previewFailed" to (session.preview?.failed == true),
                        "keyFramesSubmitted" to (stats?.keyFramesSubmitted ?: 0L),
                        "rttMs" to rttMs,
                        "fractionLost" to session.lastFractionLost,
                        "bitrateBps" to session.appliedBitrateBps,
                        "topPackage" to topPkg,
                        "actionsExecuted" to session.actionsExecuted.get(),
                        "elapsedSec" to elapsedSec,
                    ),
                )
            } catch (_: Throwable) {
            }
        }, 1_000L, 1_000L, TimeUnit.MILLISECONDS)
        session.telemetryFuture = telemetry
        if (session.stopping.get()) {
            telemetry.cancel(false)
            session.telemetryFuture = null
            return
        }

        val maxSec = session.params.maxDurationSec
        if (maxSec > 0) {
            val watchdog = scheduler.schedule({
                if (!session.stopping.get()) {
                    asyncExecutor.execute {
                        teardownSession(
                            session,
                            completed = false,
                            stopReason = "timeout",
                            errorCode = "timeout",
                            errorMessage = "已达到最大运行时长（${maxSec}s）",
                        )
                    }
                }
            }, maxSec.toLong(), TimeUnit.SECONDS)
            session.watchdogFuture = watchdog
            if (session.stopping.get()) {
                watchdog.cancel(false)
                session.watchdogFuture = null
            }
        }
    }

    private fun registerScreenOffReceiver(session: ActiveSession) {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (intent.action != Intent.ACTION_SCREEN_OFF) return
                val verdict = SkydiveSafetyGuard.Verdict.Block(
                    rule = SkydiveSafetyGuard.RULE_SCREEN_OFF,
                    reason = "检测到屏幕熄灭，已立即断流并停止操控。",
                    packageName = session.topPackage,
                )
                emitSafety(session, verdict, paused = false)
                asyncExecutor.execute {
                    teardownSession(
                        session,
                        completed = false,
                        stopReason = SkydiveSafetyGuard.RULE_SCREEN_OFF,
                        errorCode = SkydiveSafetyGuard.RULE_SCREEN_OFF,
                        errorMessage = verdict.reason,
                    )
                }
            }
        }
        val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
        runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                appContext.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                appContext.registerReceiver(receiver, filter)
            }
            session.screenOffReceiver = receiver
        }
    }

    private fun handleSafetyBlock(session: ActiveSession, verdict: SkydiveSafetyGuard.Verdict.Block) {
        if (session.stopping.get()) return
        val firstPause = !session.safetyPaused || session.safetyRule != verdict.rule
        session.safetyPaused = true
        session.uiAssist?.invalidate()
        session.transport.currentActive()?.first?.setVideoPaused(true)
        session.safetyRule = verdict.rule
        session.safetyReason = verdict.reason
        if (firstPause) {
            emitPhase(session, PHASE_PAUSED_SAFETY)
            emitSafety(session, verdict, paused = true)
        }
        if (session.params.once) {
            asyncExecutor.execute {
                teardownSession(
                    session,
                    completed = false,
                    stopReason = "safety_blocked",
                    errorCode = verdict.rule,
                    errorMessage = verdict.reason,
                )
            }
        }
    }

    private fun sampleEnvironment(session: ActiveSession): Pair<Boolean, String?> {
        var locked = isDeviceLockedOrScreenOff()
        var topPkg = session.topPackage
        if (session.params.captureMode == MODE_MAIN_A11Y) {
            topPkg = a11yExecutor.foregroundPackage(session.physW, session.physH) ?: topPkg
        } else {
            val borrow = session.borrowRef.get()
            if (borrow != null && borrow.channel.alive()) {
                val reply = runCatching {
                    borrow.channel.execute(Bundle().apply { putString(Proto.OP, Proto.OP_SKYDIVE_STATUS) })
                }.getOrNull()
                if (reply?.getBoolean(Proto.OK) == true) {
                    locked = locked || reply.getBoolean(Proto.SKYDIVE_LOCKED, false)
                    reply.getString(Proto.SKYDIVE_TOP_PKG)?.let { topPkg = it }
                }
            }
        }
        session.topPackage = topPkg
        return locked to topPkg
    }

    private fun requestKeyFrame(session: ActiveSession, force: Boolean = true) {
        if (session.stopping.get() || session.safetyPaused || active !== session) return
        val now = SystemClock.elapsedRealtime()
        val minIntervalMs = if (force) 200L else 1_500L
        val previous = session.lastIdrRequestMs.get()
        if (previous >= 0 && now - previous < minIntervalMs) return
        if (!session.lastIdrRequestMs.compareAndSet(previous, now)) return
        if (session.params.captureMode == MODE_BACKGROUND_VIRTUAL) {
            val borrow = session.borrowRef.get() ?: return
            if (borrow.channel.alive()) {
                runCatching {
                    borrow.channel.execute(Bundle().apply { putString(Proto.OP, Proto.OP_SKYDIVE_REQUEST_IDR) })
                }
            }
        } else {
            SkydiveProjectionService.requestIdr()
        }
    }

    private fun applyVideoBitrate(session: ActiveSession, targetBps: Int): Boolean {
        if (session.stopping.get()) return false
        return if (session.params.captureMode == MODE_BACKGROUND_VIRTUAL) {
            val borrow = session.borrowRef.get() ?: return false
            if (!borrow.channel.alive()) return false
            val reply = runCatching {
                borrow.channel.execute(Bundle().apply {
                    putString(Proto.OP, Proto.OP_SKYDIVE_SET_BITRATE)
                    putInt(Proto.SKYDIVE_BITRATE, targetBps)
                })
            }.getOrNull()
            reply?.getBoolean(Proto.OK) == true
        } else {
            SkydiveProjectionService.setVideoBitrate(targetBps)
        }
    }

    private fun sleepInterruptibly(durationMs: Long, shouldStop: () -> Boolean): Boolean {
        val deadline = SystemClock.elapsedRealtime() + durationMs.coerceAtLeast(0L)
        while (!shouldStop()) {
            val remaining = deadline - SystemClock.elapsedRealtime()
            if (remaining <= 0L) return true
            try {
                Thread.sleep(minOf(50L, remaining))
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return false
            }
        }
        return false
    }

    private fun teardownSession(
        session: ActiveSession,
        completed: Boolean,
        stopReason: String,
        errorCode: String?,
        errorMessage: String?,
    ) {
        if (!session.stopping.compareAndSet(false, true)) return
        session.uiAssist?.close()
        session.phase = PHASE_STOPPING
        emitPhase(session, PHASE_STOPPING)
        cancelDisconnectGraceFuture(session)
        session.confirmGate.reset()
        session.captionDeduper.clear()
        session.streamingPreviews.clear()
        val hadDrawings = annotationOverlay.count() > 0
        annotationOverlay.detach()
        hudOverlay.detach()
        if (hadDrawings) {
            emitDrawingState(0)
        }

        session.readyTimeout?.cancel(false)
        session.telemetryFuture?.cancel(false)
        session.telemetryFuture = null
        session.watchdogFuture?.cancel(false)
        session.watchdogFuture = null

        session.screenOffReceiver?.let { r ->
            session.screenOffReceiver = null
            runCatching { appContext.unregisterReceiver(r) }
        }

        val (activeWebRtc, inFlightWebRtc) = session.transport.markStoppedAndDetachAll()
        activeWebRtc?.let { w -> runCatching { w.close() } }
        inFlightWebRtc?.let { w -> runCatching { w.close() } }

        session.socketRef.getAndSet(null)?.let { s ->
            runCatching { s.close() }
        }
        session.readerThread?.let { t ->
            session.readerThread = null
            runCatching { t.interrupt() }
        }

        if (session.usesProjection) {
            session.usesProjection = false
            runCatching { SkydiveProjectionService.stop(appContext) }
        }

        session.borrowRef.getAndSet(null)?.let { borrow ->
            try {
                if (borrow.channel.alive()) {
                    runCatching {
                        borrow.channel.execute(Bundle().apply { putString(Proto.OP, Proto.OP_SKYDIVE_STOP) })
                    }
                }
            } finally {
                runCatching { BackgroundControl.get(appContext).releaseSkydiveBorrow(borrow) }
            }
        }

        synchronized(sessionLock) {
            if (active === session) active = null
        }

        val summaryText = errorMessage
            ?: session.safetyReason
            ?: session.lastActionSummary
            ?: if (completed) "任务已完成（执行 ${session.actionsExecuted.get()} 步）" else "会话已停止（$stopReason）"

        session.completionRef.set(
            CompletionSummary(
                completed = completed,
                stopReason = stopReason,
                actionsExecuted = session.actionsExecuted.get(),
                summary = session.taskReport.text.orEmpty(),
                lastAction = session.lastActionSummary,
                topPackage = session.topPackage,
                errorCode = errorCode,
                errorMessage = errorMessage,
            ),
        )
        session.phase = PHASE_IDLE
        emitEvent(
            linkedMapOf(
                "type" to "stopped",
                "reason" to stopReason,
                "completed" to completed,
                "actionsExecuted" to session.actionsExecuted.get(),
                "topPackage" to session.topPackage,
                "summary" to summaryText,
                "timestampMs" to System.currentTimeMillis(),
            ),
        )
        emitEvent(
            linkedMapOf(
                "type" to "phase",
                "phase" to PHASE_IDLE,
                "captureMode" to session.params.captureMode,
                "sessionId" to session.sessionId,
            ),
        )
        session.completionLatch.countDown()
    }

    // ---- Event helpers -----------------------------------------------------

    private fun emitPhase(session: ActiveSession, phase: String) {
        session.phase = phase
        session.preview?.setStreaming(phase == PHASE_STREAMING && !session.stopping.get() && !session.safetyPaused)
        if (session.foregroundFeedback || session.params.drawingEnabled) annotationOverlay.setStreaming(phase == PHASE_STREAMING)
        if (session.params.overlayEnabled && !session.params.once && phase != PHASE_STOPPING && phase != PHASE_IDLE) {
            hudOverlay.updatePhase(phase)
        }
        emitEvent(
            linkedMapOf(
                "type" to "phase",
                "phase" to phase,
                "captureMode" to session.params.captureMode,
                "sessionId" to session.sessionId,
            ),
        )
    }

    private fun emitAction(
        commandId: String,
        commandType: String,
        summary: String,
        status: String,
        errorCode: String?,
        topPackage: String?,
    ) {
        emitEvent(
            linkedMapOf(
                "type" to "action",
                "commandId" to commandId,
                "commandType" to commandType,
                "summary" to summary,
                "status" to status,
                "code" to errorCode,
                "errorCode" to errorCode,
                "topPackage" to topPackage,
                "timestampMs" to System.currentTimeMillis(),
            ),
        )
    }

    private fun emitSafety(session: ActiveSession, verdict: SkydiveSafetyGuard.Verdict.Block, paused: Boolean) {
        emitEvent(
            linkedMapOf(
                "type" to "safety",
                "code" to verdict.rule,
                "rule" to verdict.rule,
                "reason" to verdict.reason,
                "packageName" to verdict.packageName,
                "canHandoff" to (session.params.captureMode == MODE_BACKGROUND_VIRTUAL),
                "paused" to paused,
                "timestampMs" to System.currentTimeMillis(),
            ),
        )
    }

    private fun emitVoiceState(session: ActiveSession) {
        if (session.params.overlayEnabled && !session.params.once) {
            hudOverlay.updateVoiceState(session.params.voiceEnabled, session.micMuted)
        }
        emitEvent(
            linkedMapOf(
                "type" to "voice_state",
                "voiceEnabled" to session.params.voiceEnabled,
                "micMuted" to session.micMuted,
                "speakerMuted" to session.speakerMuted,
                "timestampMs" to System.currentTimeMillis(),
            ),
        )
    }

    private fun emitError(code: String, message: String, fatal: Boolean) {
        emitEvent(
            linkedMapOf(
                "type" to "error",
                "code" to code,
                "message" to message,
                "fatal" to fatal,
                "timestampMs" to System.currentTimeMillis(),
            ),
        )
    }

    private val appLabelCache = ConcurrentHashMap<String, String>()

    private fun resolveAppLabel(pkg: String?): String? {
        val clean = pkg?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        appLabelCache[clean]?.let { return it }
        val resolved = runCatching {
            val pm = appContext.packageManager
            val info = pm.getApplicationInfo(clean, 0)
            pm.getApplicationLabel(info)?.toString()?.trim()?.takeIf { it.isNotEmpty() }
        }.getOrNull() ?: HudFocusFormatter.friendlyAppName(clean)
        if (resolved != null) {
            if (appLabelCache.size > 64) appLabelCache.clear()
            appLabelCache[clean] = resolved
        }
        return resolved
    }

    private fun emitLabel(
        text: String,
        streaming: Boolean,
        source: String,
        labelId: String? = null,
        showSubtitle: Boolean = true,
        accentColor: Int? = null,
        textStyle: String? = null,
    ) {
        val line = SkydiveDisplayText.visible(text) ?: return
        val cur = active
        if (showSubtitle && cur != null && !cur.params.once && (cur.params.drawingEnabled || cur.params.overlayEnabled)) {
            cur.captionDeduper.record(line, labelId)
            annotationOverlay.updateSubtitle(labelId, line, streaming, accentColor, textStyle)
        }
        emitEvent(
            linkedMapOf(
                "type" to "label",
                "text" to line,
                "streaming" to streaming,
                "source" to source,
                "labelId" to labelId,
                "timestampMs" to System.currentTimeMillis(),
            ),
        )
    }

    private fun emitConfirmRequest(commandId: String, prompt: String) {
        annotationOverlay.setAsking(true)
        val cur = active
        if (cur != null && cur.params.overlayEnabled && !cur.params.once) {
            hudOverlay.showConfirm(commandId, prompt)
        }
        emitEvent(
            linkedMapOf(
                "type" to "confirm_request",
                "commandId" to commandId,
                "prompt" to prompt,
                "timestampMs" to System.currentTimeMillis(),
            ),
        )
    }

    private fun emitConfirmResolved(commandId: String, approved: Boolean, reason: String?) {
        annotationOverlay.setAsking(false)
        hudOverlay.hideConfirm(commandId)
        emitEvent(
            linkedMapOf(
                "type" to "confirm_resolved",
                "commandId" to commandId,
                "approved" to approved,
                "reason" to reason,
                "timestampMs" to System.currentTimeMillis(),
            ),
        )
    }

    private fun emitDrawingState(count: Int) {
        emitEvent(
            linkedMapOf(
                "type" to "drawing_state",
                "count" to count.coerceAtLeast(0),
                "timestampMs" to System.currentTimeMillis(),
            ),
        )
    }

    private fun emitReconnect(attempt: Int, maxAttempts: Int, reason: String, delayMs: Long) {
        val cur = active
        if (cur != null && cur.params.overlayEnabled && !cur.params.once) {
            hudOverlay.updatePhase(PHASE_RECONNECTING, statusHint = AppStrings.get(appContext, R.string.skydive_hud_reconnect_attempt, attempt, maxAttempts))
        }
        emitEvent(
            linkedMapOf(
                "type" to "reconnect",
                "attempt" to attempt,
                "maxAttempts" to maxAttempts,
                "reason" to reason,
                "delayMs" to delayMs,
                "timestampMs" to System.currentTimeMillis(),
            ),
        )
    }

    // ---- Helpers -----------------------------------------------------------

    private fun startFailure(code: String, message: String): Map<String, Any?> = linkedMapOf(
        "ok" to false,
        "sessionId" to null,
        "captureMode" to null,
        "streamWidth" to 0,
        "streamHeight" to 0,
        "errorCode" to code,
        "errorMessage" to message,
    )

    private fun isDeviceLockedOrScreenOff(): Boolean {
        val power = appContext.getSystemService(PowerManager::class.java)
        val keyguard = appContext.getSystemService(KeyguardManager::class.java)
        return (power != null && !power.isInteractive) || (keyguard != null && keyguard.isKeyguardLocked)
    }

    @Suppress("DEPRECATION")
    private fun physicalDisplaySize(): Pair<Int, Int> {
        if (Build.VERSION.SDK_INT >= 30) {
            val wm = appContext.getSystemService(WindowManager::class.java)
            if (wm != null) {
                val b = wm.maximumWindowMetrics.bounds
                if (b.width() > 0 && b.height() > 0) return b.width() to b.height()
            }
        }
        val pt = Point()
        appContext.getSystemService(DisplayManager::class.java)
            ?.getDisplay(Display.DEFAULT_DISPLAY)
            ?.getRealSize(pt)
        return if (pt.x > 0 && pt.y > 0) pt.x to pt.y else 1080 to 2400
    }

    private fun normalizeReasoning(raw: String): String = when (raw.trim().lowercase()) {
        "low", "medium", "high", "xhigh" -> raw.trim().lowercase()
        else -> "low"
    }

    private fun sanitizeErrorMessage(raw: String): String =
        raw.replace(Regex("Bearer\\s+[A-Za-z0-9._-]+", RegexOption.IGNORE_CASE), "Bearer [REDACTED]")
            .take(500)

    private fun readFully(input: InputStream, buf: ByteArray, len: Int) {
        var off = 0
        while (off < len) {
            val n = input.read(buf, off, len - off)
            if (n < 0) throw EOFException("stream closed")
            off += n
        }
    }

    private class SessionStartException(val code: String, message: String) : Exception(message)

    companion object {
        const val MODE_BACKGROUND_VIRTUAL = "background_virtual"
        const val MODE_MAIN_PRIVILEGED = "main_privileged"
        const val MODE_MAIN_A11Y = "main_a11y"

        const val PHASE_IDLE = "idle"
        const val PHASE_STARTING = "starting"
        const val PHASE_CONNECTING = "connecting"
        const val PHASE_RECONNECTING = "reconnecting"
        const val PHASE_STREAMING = "streaming"
        const val PHASE_PAUSED_SAFETY = "paused_safety"
        const val PHASE_STOPPING = "stopping"

        private val VALID_CAPTURE_MODES = setOf(
            MODE_BACKGROUND_VIRTUAL,
            MODE_MAIN_PRIVILEGED,
            MODE_MAIN_A11Y,
        )

        internal fun validateStartParams(
            params: StartParams,
            micPermissionGranted: Boolean,
        ): Pair<String, String>? {
            if (params.accessToken.isBlank() || params.accountId.isBlank()) {
                return "missing_credentials" to "请先登录有效的 ChatGPT 账号"
            }
            if (params.captureMode !in VALID_CAPTURE_MODES) {
                return "invalid_mode" to "不支持的采集模式：${params.captureMode}"
            }
            if (params.voiceEnabled && !micPermissionGranted) {
                return "mic_permission_required" to "需要麦克风权限才能开启原生实时语音控屏"
            }
            if (params.prompt.isBlank() && !(params.voiceEnabled && !params.once)) {
                return "empty_prompt" to "请输入任务指令"
            }
            return null
        }
        private val PACKAGE_REGEX = Regex("[a-zA-Z][a-zA-Z0-9_]*(\\.[a-zA-Z0-9_]+)+")

        private const val DEFAULT_MAX_LONG_EDGE = 1056
        private const val DEFAULT_FPS = 20
        private const val DEFAULT_BITRATE = 2_500_000
        private const val DEFAULT_ONCE_MAX_DURATION_SEC = 180
        private const val DISCONNECT_GRACE_MS = 7_000L
        private const val CONFIRM_TIMEOUT_MS = 60_000L
        private const val ICE_GATHER_TIMEOUT_MS = 5_000L
        private const val MAX_VIDEO_FRAME_BYTES = 8 * 1024 * 1024
    }
}
