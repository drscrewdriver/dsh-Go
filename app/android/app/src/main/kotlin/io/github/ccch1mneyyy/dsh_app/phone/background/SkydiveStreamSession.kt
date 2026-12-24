package io.github.ccch1mneyyy.dsh_app.phone.background

import android.annotation.SuppressLint
import android.app.ActivityManager
import android.app.ActivityOptions
import android.app.PendingIntent
import android.content.ClipData
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.hardware.input.InputManager
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.net.LocalServerSocket
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Process
import android.os.SystemClock
import android.system.Os
import android.system.OsConstants
import android.view.Display
import android.view.InputDevice
import android.view.InputEvent
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import io.github.ccch1mneyyy.dsh_app.phone.skydive.SkydiveAppAliases
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.InputStream
import java.io.OutputStream
import java.lang.reflect.InvocationTargetException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.ArrayDeque
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import kotlin.math.pow

/**
 * Privileged (shell/root uid) real-time Skydive session hosted alongside [PrivilegedDisplayCore]
 * without entering OwnerScopes or touching ordinary task display locks.
 *
 * Supports two privileged modes:
 * - `background_virtual`: creates a dedicated VirtualDisplay + hardware H.264 MediaCodec and
 *   streams Annex-B frames over a dual-stack (abstract LocalServerSocket + 127.0.0.1 TCP) link
 *   authenticated by a one-shot 32-byte constant-time token.
 * - `main_privileged`: allocates no virtual display or encoder (video comes from App-side
 *   MediaProjection) and injects ultra-low-latency InputManager / IClipboard / ATMS operations
 *   directly against `Display.DEFAULT_DISPLAY`.
 */
internal class SkydiveStreamSession(private val context: Context) {

    private data class StreamPacket(val flags: Int, val ptsUs: Long, val data: ByteArray)

    private val privileged: Context by lazy {
        if (Process.myUid() == Process.SHELL_UID) {
            context.createPackageContext("com.android.shell", Context.CONTEXT_IGNORE_SECURITY)
        } else {
            context
        }
    }
    private val displays by lazy { privileged.getSystemService(DisplayManager::class.java) }
    private val activities by lazy { privileged.getSystemService(ActivityManager::class.java) }
    private val inputManager by lazy { privileged.getSystemService(InputManager::class.java) }

    private val taskDisplayIdField by lazy {
        runCatching { ActivityManager.RunningTaskInfo::class.java.getField("displayId") }.getOrNull()
    }
    private val taskManager by lazy {
        Class.forName("android.app.ActivityTaskManager").getMethod("getService").invoke(null)
    }
    private val rootTasksMethod by lazy {
        Class.forName("android.app.IActivityTaskManager")
            .getMethod("getAllRootTaskInfosOnDisplay", Int::class.javaPrimitiveType)
    }
    private val rootTaskInfoType by lazy {
        Class.forName("android.app.ActivityTaskManager\$RootTaskInfo")
    }
    private val windowManagerType by lazy { Class.forName("android.view.IWindowManager") }
    private val windowManager by lazy {
        val binder = Class.forName("android.os.ServiceManager")
            .getMethod("getService", String::class.java)
            .invoke(null, "window") as? IBinder
            ?: throw IllegalStateException("window_service_unavailable")
        Class.forName("android.view.IWindowManager\$Stub")
            .getMethod("asInterface", IBinder::class.java)
            .invoke(null, binder)
    }
    private val keyguardLockedQuery by lazy { windowManagerType.getMethod("isKeyguardLocked") }
    private val setDisplayIdMethod by lazy { resolveSetDisplayIdMethod() }
    private val injectInputEventMethod by lazy {
        InputManager::class.java.getMethod("injectInputEvent", InputEvent::class.java, Int::class.javaPrimitiveType)
    }

    // Runs in the shell/root privileged process (Shizuku UserService or app_process),
    // which the app hidden-API policy that lint models does not apply to.
    @SuppressLint("BlockedPrivateApi")
    private fun resolveSetDisplayIdMethod() =
        InputEvent::class.java.getDeclaredMethod("setDisplayId", Int::class.javaPrimitiveType)
            .apply { isAccessible = true }

    @Volatile private var clipboardCache: Any? = null

    private val stateLock = Any()
    private val inputLock = Any()
    private val txLock = ReentrantLock()
    private val txReady = txLock.newCondition()
    private val sessionGen = AtomicLong(0)
    private val pasteGen = AtomicLong(0)
    private val restoreExecutor by lazy {
        Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "dsh-skydive-clip").apply { isDaemon = true }
        }
    }

    @Volatile private var active = false
    @Volatile private var activeMode: String? = null
    @Volatile private var targetDisplayId: Int = -1
    @Volatile private var streamWidth: Int = 0
    @Volatile private var streamHeight: Int = 0
    @Volatile private var virtualDisplay: VirtualDisplay? = null
    @Volatile private var encoder: MediaCodec? = null
    @Volatile private var inputSurface: Surface? = null
    @Volatile private var encoderThread: HandlerThread? = null

    @Volatile private var localServer: LocalServerSocket? = null
    @Volatile private var tcpServer: ServerSocket? = null
    @Volatile private var clientSocket: Closeable? = null
    @Volatile private var clientOut: OutputStream? = null
    private val clientAccepted = AtomicBoolean(false)

    private val txQueue = ArrayDeque<StreamPacket>()
    @Volatile private var cachedConfig: StreamPacket? = null
    @Volatile private var cachedIdr: StreamPacket? = null

    private var activeTouchDownTime: Long = 0L

    fun handle(op: String, request: Bundle): Bundle {
        return try {
            when (op) {
                Proto.OP_SKYDIVE_START -> handleStart(request)
                Proto.OP_SKYDIVE_STOP -> handleStop()
                Proto.OP_SKYDIVE_INJECT -> handleInject(request)
                Proto.OP_SKYDIVE_LAUNCH -> handleLaunch(request)
                Proto.OP_SKYDIVE_REQUEST_IDR -> handleRequestIdr()
                Proto.OP_SKYDIVE_SET_BITRATE -> handleSetBitrate(request)
                Proto.OP_SKYDIVE_HANDOFF -> handleHandoff()
                Proto.OP_SKYDIVE_STATUS -> handleStatus()
                else -> failure("invalidArguments")
            }
        } catch (e: SessionFault) {
            failure(e.code, e.detail)
        } catch (e: SecurityException) {
            failure("systemOperationDenied", e.message)
        } catch (e: Throwable) {
            failure("skydiveFailed", e.javaClass.simpleName + (e.message?.let { ": $it" } ?: ""))
        }
    }

    private fun handleStart(request: Bundle): Bundle = synchronized(stateLock) {
        stopLocked()
        val mode = request.getString(Proto.SKYDIVE_MODE) ?: MODE_BACKGROUND_VIRTUAL
        if (mode != MODE_BACKGROUND_VIRTUAL && mode != MODE_MAIN_PRIVILEGED) {
            throw SessionFault("invalidArguments", "unsupported mode: $mode")
        }
        val locked = runCatching { isKeyguardLocked() }.getOrDefault(false)
        if (locked) throw SessionFault("locked")

        if (mode == MODE_MAIN_PRIVILEGED) {
            active = true
            activeMode = MODE_MAIN_PRIVILEGED
            targetDisplayId = Display.DEFAULT_DISPLAY
            val (physW, physH) = defaultDisplaySize()
            streamWidth = physW
            streamHeight = physH
            activeTouchDownTime = 0L
            return@synchronized Bundle().apply {
                putBoolean(Proto.OK, true)
                putString(Proto.SKYDIVE_MODE, MODE_MAIN_PRIVILEGED)
                putInt(Proto.DISPLAY_ID, Display.DEFAULT_DISPLAY)
                putInt(Proto.SKYDIVE_WIDTH, physW)
                putInt(Proto.SKYDIVE_HEIGHT, physH)
                queryTopPackage(Display.DEFAULT_DISPLAY)?.let { putString(Proto.SKYDIVE_TOP_PKG, it) }
                putBoolean(Proto.SKYDIVE_LOCKED, false)
            }
        }

        if (Build.VERSION.SDK_INT < BackgroundPolicy.MIN_SDK) {
            throw SessionFault("displayUnsupported", "requires Android 14+")
        }
        withSkydiveSettings(Process.myUid(), { installShellSettings(context, it) }) {
            startBackgroundLocked(request)
        }
    }

    private fun startBackgroundLocked(request: Bundle): Bundle {
        val gen = sessionGen.incrementAndGet()
        val width = align16(request.getInt(Proto.SKYDIVE_WIDTH, 480).coerceIn(160, 1440))
        val height = align16(request.getInt(Proto.SKYDIVE_HEIGHT, 1056).coerceIn(160, 2160))
        val dpi = request.getInt(Proto.SKYDIVE_DPI, 240).coerceIn(160, 480)
        val fps = request.getInt(Proto.SKYDIVE_FPS, 20).coerceIn(5, 60)
        val bitrate = request.getInt(Proto.SKYDIVE_BITRATE, 2_500_000).coerceIn(400_000, 12_000_000)
        val initialPkg = request.getString(Proto.SKYDIVE_INITIAL_PKG)?.trim().orEmpty()
        val denyPackages = request.getStringArrayList(Proto.SKYDIVE_DENY_PACKAGES)?.toSet().orEmpty()

        val flags = try {
            // TARGET_SELF_CHECK flags = PUBLIC | OWN_CONTENT_ONLY | SUPPORTS_TOUCH | TRUSTED |
            // OWN_FOCUS | STEAL_TOP_FOCUS_DISABLED | DESTROY_CONTENT_ON_REMOVAL (no SECURE).
            BackgroundDisplayPurpose.TARGET_SELF_CHECK.flags { name ->
                DisplayManager::class.java.getDeclaredField("VIRTUAL_DISPLAY_FLAG_$name").getInt(null)
            }
        } catch (_: ReflectiveOperationException) {
            throw SessionFault("displayUnsupported", "virtual display flags unavailable")
        }

        val token = randomHex(32)
        val expectedUid = expectedAppUid()
        var socketName: String? = null
        var tcpPort = -1

        return try {
            val encThread = HandlerThread("dsh-skydive-enc").apply { start() }
            encoderThread = encThread
            val encHandler = Handler(encThread.looper)

            val encCallback = object : MediaCodec.Callback() {
                override fun onInputBufferAvailable(mc: MediaCodec, index: Int) = Unit
                override fun onOutputBufferAvailable(mc: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                    try {
                        if (gen != sessionGen.get()) return
                        if (info.size > 0) {
                            val buf = mc.getOutputBuffer(index)
                            if (buf != null) {
                                buf.position(info.offset)
                                buf.limit(info.offset + info.size)
                                val bytes = ByteArray(info.size)
                                buf.get(bytes)
                                val isKey = (info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
                                val isConfig = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                                val frameFlags = (if (isKey) FRAME_FLAG_KEYFRAME else 0) or
                                    (if (isConfig) FRAME_FLAG_CONFIG else 0)
                                enqueuePacket(gen, StreamPacket(frameFlags, info.presentationTimeUs, bytes))
                            }
                        }
                    } catch (_: Throwable) {
                    } finally {
                        runCatching { mc.releaseOutputBuffer(index, false) }
                    }
                }
                override fun onError(mc: MediaCodec, e: MediaCodec.CodecException) {
                    // Closing the socket wakes the reader. Release the codec off its callback thread.
                    restoreExecutor.execute {
                        synchronized(stateLock) {
                            if (gen == sessionGen.get()) stopLocked()
                        }
                    }
                }
                override fun onOutputFormatChanged(mc: MediaCodec, format: MediaFormat) = Unit
            }

            // Asynchronous MediaCodec contract requires setCallback() before configure().
            val codec = createAndConfigureEncoder(width, height, fps, bitrate, encCallback, encHandler)
            encoder = codec
            val surface = codec.createInputSurface()
            inputSurface = surface

            val vd = displays.createVirtualDisplay("dsh-skydive", width, height, dpi, surface, flags)
                ?: throw SessionFault("displayUnsupported", "createVirtualDisplay returned null")
            virtualDisplay = vd
            val displayId = vd.display.displayId
            if (!vd.display.isValid || displayId <= Display.DEFAULT_DISPLAY) {
                throw SessionFault("displayUnsupported", "invalid virtual display")
            }
            runCatching { setImePolicyHide(displayId) }

            // Dual-stack listener: abstract LocalServerSocket + 127.0.0.1 TCP fallback for SELinux EACCES.
            for (attempt in 0 until 3) {
                val candidate = "dsh_skydive_" + randomHex(8)
                val bound = runCatching { LocalServerSocket(candidate) }.getOrNull()
                if (bound != null) {
                    localServer = bound
                    socketName = candidate
                    break
                }
            }
            val tcp = runCatching { ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")) }.getOrNull()
            if (tcp != null) {
                tcpServer = tcp
                tcpPort = tcp.localPort
            }
            if (localServer == null && tcpServer == null) {
                throw SessionFault("socketBindFailed", "unable to bind local or loopback socket")
            }

            clientAccepted.set(false)
            active = true
            activeMode = MODE_BACKGROUND_VIRTUAL
            targetDisplayId = displayId
            streamWidth = width
            streamHeight = height
            activeTouchDownTime = 0L

            startAcceptThreads(gen, token, expectedUid)
            startTxWriterThread(gen)
            codec.start()

            val topPackage = if (initialPkg.isEmpty()) {
                queryTopPackage(displayId)
            } else {
                val target = launchAppOnDisplay(initialPkg, emptyList(), denyPackages, vd.display)
                // A successful PendingIntent.send can still leave this display empty.
                observeSkydiveLaunch(target, SystemClock::uptimeMillis, { sleepChecked(it, gen) }, timeoutMs = 2_000L) {
                    queryTopPackage(displayId)
                }?.takeIf { it == target } ?: throw SessionFault("launchNotVisible", target)
            }

            Bundle().apply {
                putBoolean(Proto.OK, true)
                putString(Proto.SKYDIVE_MODE, MODE_BACKGROUND_VIRTUAL)
                putInt(Proto.DISPLAY_ID, displayId)
                putInt(Proto.SKYDIVE_WIDTH, width)
                putInt(Proto.SKYDIVE_HEIGHT, height)
                socketName?.let { putString(Proto.SKYDIVE_SOCKET_NAME, it) }
                if (tcpPort > 0) putInt(Proto.SKYDIVE_TCP_PORT, tcpPort)
                putString(Proto.SKYDIVE_TOKEN, token)
                topPackage?.let { putString(Proto.SKYDIVE_TOP_PKG, it) }
                putBoolean(Proto.SKYDIVE_LOCKED, false)
            }
        } catch (e: Throwable) {
            stopLocked()
            throw e
        }
    }

    private fun handleStop(): Bundle {
        stop()
        return Bundle().apply { putBoolean(Proto.OK, true) }
    }

    fun stop() = synchronized(stateLock) {
        stopLocked()
    }

    private fun stopLocked() {
        sessionGen.incrementAndGet()
        active = false
        activeMode = null
        targetDisplayId = -1
        streamWidth = 0
        streamHeight = 0
        activeTouchDownTime = 0L
        clientAccepted.set(true)

        closeListenersLocked()
        val client = clientSocket
        clientSocket = null
        clientOut = null
        runCatching { client?.close() }

        txLock.withLock {
            txQueue.clear()
            cachedConfig = null
            cachedIdr = null
            txReady.signalAll()
        }

        val vd = virtualDisplay
        virtualDisplay = null
        runCatching { vd?.release() }

        val codec = encoder
        encoder = null
        if (codec != null) {
            runCatching { codec.stop() }
            runCatching { codec.release() }
        }

        val surface = inputSurface
        inputSurface = null
        runCatching { surface?.release() }

        val thread = encoderThread
        encoderThread = null
        runCatching { thread?.quitSafely() }
    }

    private fun closeListenersLocked() {
        val local = localServer
        localServer = null
        if (local != null) {
            // Wake accept() cleanly on Android before closing the fd to prevent thread leaks.
            runCatching { Os.shutdown(local.fileDescriptor, OsConstants.SHUT_RDWR) }
            runCatching { local.close() }
        }
        val tcp = tcpServer
        tcpServer = null
        runCatching { tcp?.close() }
    }

    private fun handleStatus(): Bundle {
        val isActive = active
        val dispId = targetDisplayId
        val locked = runCatching { isKeyguardLocked() }.getOrDefault(false)
        val topPkg = if (isActive && dispId >= 0) queryTopPackage(dispId) else null
        return Bundle().apply {
            putBoolean(Proto.OK, true)
            putBoolean(Proto.SKYDIVE_ACTIVE, isActive)
            activeMode?.let { putString(Proto.SKYDIVE_MODE, it) }
            if (dispId >= 0) putInt(Proto.DISPLAY_ID, dispId)
            putInt(Proto.SKYDIVE_WIDTH, streamWidth)
            putInt(Proto.SKYDIVE_HEIGHT, streamHeight)
            topPkg?.let { putString(Proto.SKYDIVE_TOP_PKG, it) }
            putBoolean(Proto.SKYDIVE_LOCKED, locked)
        }
    }

    private fun handleRequestIdr(): Bundle {
        val codec = encoder
        if (!active || codec == null) return failure("notActive")
        runCatching {
            codec.setParameters(Bundle().apply {
                putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
            })
        }
        return Bundle().apply { putBoolean(Proto.OK, true) }
    }

    private fun handleSetBitrate(request: Bundle): Bundle {
        val codec = encoder
        if (!active || codec == null) return failure("notActive")
        val bps = request.getInt(Proto.SKYDIVE_BITRATE, 0).coerceIn(300_000, 12_000_000)
        val applied = runCatching {
            codec.setParameters(Bundle().apply {
                putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, bps)
            })
            true
        }.getOrDefault(false)
        if (!applied) return failure("bitrate_update_failed")
        return Bundle().apply {
            putBoolean(Proto.OK, true)
            putInt(Proto.SKYDIVE_BITRATE, bps)
        }
    }

    private fun handleHandoff(): Bundle = synchronized(stateLock) {
        val vd = virtualDisplay
        if (!active || activeMode != MODE_BACKGROUND_VIRTUAL || vd == null) {
            throw SessionFault("notActive", "no active virtual display to hand off")
        }
        val dispId = vd.display.displayId
        if (runCatching { isKeyguardLocked() }.getOrDefault(false)) throw SessionFault("locked")
        val rows = runCatching { rootTasksMethod.invoke(taskManager, dispId) as? List<*> }.getOrNull().orEmpty()
        val chosen = rows.firstOrNull {
            runCatching {
                rootTaskInfoType.getField("isFocused").getBoolean(it) &&
                    rootTaskInfoType.getField("isVisible").getBoolean(it)
            }.getOrDefault(false)
        } ?: rows.firstOrNull {
            runCatching { rootTaskInfoType.getField("isVisible").getBoolean(it) }.getOrDefault(false)
        } ?: rows.firstOrNull()

        if (chosen == null) {
            return@synchronized Bundle().apply {
                putBoolean(Proto.OK, true)
                putBoolean(Proto.SKYDIVE_HANDOFF_MOVED, false)
            }
        }
        val taskId = rootTaskInfoType.getField("taskId").getInt(chosen)
        val topPkg = (rootTaskInfoType.getField("topActivity").get(chosen) as? ComponentName)?.packageName
        try {
            Class.forName("android.app.IActivityTaskManager")
                .getMethod("moveRootTaskToDisplay", Int::class.javaPrimitiveType, Int::class.javaPrimitiveType)
                .invoke(taskManager, taskId, Display.DEFAULT_DISPLAY)
        } catch (e: InvocationTargetException) {
            throw SessionFault("handoffFailed", e.targetException?.message)
        }
        Bundle().apply {
            putBoolean(Proto.OK, true)
            putBoolean(Proto.SKYDIVE_HANDOFF_MOVED, true)
            topPkg?.let { putString(Proto.SKYDIVE_TOP_PKG, it) }
        }
    }

    private fun handleLaunch(request: Bundle): Bundle = synchronized(inputLock) {
        val gen = sessionGen.get()
        if (!active || targetDisplayId < 0) throw SessionFault("notActive")
        if (runCatching { isKeyguardLocked() }.getOrDefault(false)) throw SessionFault("locked")

        val query = request.getString(Proto.SKYDIVE_APP_QUERY)?.trim().orEmpty()
        if (query.isEmpty()) throw SessionFault("invalidArguments")
        val extraCandidates = request.getStringArray(Proto.SKYDIVE_APP_CANDIDATES)?.toList().orEmpty()
        val denyPackages = request.getStringArrayList(Proto.SKYDIVE_DENY_PACKAGES)?.toSet().orEmpty()

        val targetDisplay = (if (activeMode == MODE_BACKGROUND_VIRTUAL) {
            virtualDisplay?.display
        } else {
            displays.getDisplay(Display.DEFAULT_DISPLAY)
        }) ?: throw SessionFault("displayMissing")
        val displayId = targetDisplay.displayId
        fun checkTarget() {
            if (!active || sessionGen.get() != gen || targetDisplayId != displayId) throw SessionFault("cancelled")
        }
        checkTarget()
        val launchedPkg = launchAppOnDisplay(query, extraCandidates, denyPackages, targetDisplay)
        val topPkg = observeSkydiveLaunch(launchedPkg, SystemClock::uptimeMillis, { sleepChecked(it, gen) }) {
            checkTarget()
            queryTopPackage(displayId)
        }
        checkTarget()
        Bundle().apply {
            putBoolean(Proto.OK, true)
            putString(Proto.PKG, launchedPkg)
            topPkg?.let { putString(Proto.SKYDIVE_TOP_PKG, it) }
            putBoolean(Proto.SKYDIVE_LOCKED, false)
        }
    }

    private fun handleInject(request: Bundle): Bundle = synchronized(inputLock) {
        val gen = sessionGen.get()
        val dispId = targetDisplayId
        if (!active || dispId < 0) throw SessionFault("notActive")
        if (runCatching { isKeyguardLocked() }.getOrDefault(false)) throw SessionFault("locked")

        val action = request.getString(Proto.SKYDIVE_ACTION) ?: throw SessionFault("invalidArguments")
        when (action) {
            "tap" -> {
                val x = request.getInt(Proto.X)
                val y = request.getInt(Proto.Y)
                injectTap(dispId, x, y, gen)
            }
            "long_press" -> {
                val x = request.getInt(Proto.X)
                val y = request.getInt(Proto.Y)
                val dur = request.getLong(Proto.DURATION_MS, 650L).coerceIn(100L, 10_000L)
                injectLongPress(dispId, x, y, dur, gen)
            }
            "touch_down" -> {
                val x = request.getInt(Proto.X)
                val y = request.getInt(Proto.Y)
                val down = SystemClock.uptimeMillis()
                activeTouchDownTime = down
                sendSingleMotion(dispId, MotionEvent.ACTION_DOWN, x.toFloat(), y.toFloat(), down)
            }
            "touch_move" -> {
                val x = request.getInt(Proto.X)
                val y = request.getInt(Proto.Y)
                val down = if (activeTouchDownTime > 0L) activeTouchDownTime else {
                    val now = SystemClock.uptimeMillis()
                    activeTouchDownTime = now
                    sendSingleMotion(dispId, MotionEvent.ACTION_DOWN, x.toFloat(), y.toFloat(), now)
                    now
                }
                sendSingleMotion(dispId, MotionEvent.ACTION_MOVE, x.toFloat(), y.toFloat(), down)
            }
            "touch_up" -> {
                val x = request.getInt(Proto.X)
                val y = request.getInt(Proto.Y)
                val down = if (activeTouchDownTime > 0L) activeTouchDownTime else SystemClock.uptimeMillis()
                activeTouchDownTime = 0L
                sendSingleMotion(dispId, MotionEvent.ACTION_UP, x.toFloat(), y.toFloat(), down)
            }
            "swipe" -> {
                val x0 = request.getInt(Proto.X)
                val y0 = request.getInt(Proto.Y)
                val x1 = request.getInt(Proto.X2)
                val y1 = request.getInt(Proto.Y2)
                val dur = request.getLong(Proto.DURATION_MS, 240L)
                val easeOut = request.getBoolean(Proto.SKYDIVE_EASE_OUT, false)
                val settleHoldMs = request.getLong(Proto.SKYDIVE_SETTLE_HOLD_MS, 0L).coerceIn(0L, 400L)
                injectSwipe(dispId, x0, y0, x1, y1, dur, easeOut, settleHoldMs, gen)
            }
            "pinch" -> {
                val cx = request.getInt(Proto.SKYDIVE_CX)
                val cy = request.getInt(Proto.SKYDIVE_CY)
                val startHalf = request.getFloat(Proto.SKYDIVE_START_SPAN, 60f)
                val endHalf = request.getFloat(Proto.SKYDIVE_END_SPAN, 100f)
                val dur = request.getLong(Proto.DURATION_MS, 240L).coerceIn(120L, 600L)
                injectPinch(dispId, cx, cy, startHalf, endHalf, dur, gen)
            }
            "system_gesture" -> {
                val gesture = request.getString(Proto.GESTURE)?.trim()?.lowercase().orEmpty()
                injectSystemGesture(dispId, gesture, gen)
            }
            "key" -> {
                val keyCode = request.getInt(Proto.SKYDIVE_KEY_CODE, -1)
                if (keyCode <= 0) throw SessionFault("invalidArguments")
                if (keyCode == KeyEvent.KEYCODE_SLEEP || keyCode == KeyEvent.KEYCODE_POWER) {
                    throw SessionFault("safety_blocked", "forbidden key: $keyCode")
                }
                injectKeyPress(dispId, keyCode, gen)
            }
            "text" -> {
                val text = request.getString(Proto.TEXT).orEmpty()
                if (text.isNotEmpty()) injectText(dispId, text, gen)
            }
            else -> throw SessionFault("invalidArguments", "unknown action: $action")
        }

        val topPkg = queryTopPackage(dispId)
        Bundle().apply {
            putBoolean(Proto.OK, true)
            topPkg?.let { putString(Proto.SKYDIVE_TOP_PKG, it) }
            putBoolean(Proto.SKYDIVE_LOCKED, false)
        }
    }

    // ---- MediaCodec setup --------------------------------------------------

    private fun createAndConfigureEncoder(
        width: Int,
        height: Int,
        fps: Int,
        bitrate: Int,
        callback: MediaCodec.Callback,
        handler: Handler,
    ): MediaCodec {
        val attempts = listOf(
            // 0: Baseline profile + Level 4 + zero B-frames + prepend SPS/PPS + realtime priority
            buildFormat(width, height, fps, bitrate, profile = MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline,
                level = MediaCodecInfo.CodecProfileLevel.AVCLevel4, maxBFrames = 0, prependHeaders = true, priorityRealtime = true),
            // 1: Baseline profile without explicit level + zero B-frames + prepend SPS/PPS
            buildFormat(width, height, fps, bitrate, profile = MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline,
                level = null, maxBFrames = 0, prependHeaders = true, priorityRealtime = false),
            // 2: Default profile + zero B-frames + prepend SPS/PPS
            buildFormat(width, height, fps, bitrate, profile = null,
                level = null, maxBFrames = 0, prependHeaders = true, priorityRealtime = false),
            // 3: Bare minimum Surface H.264 format
            buildFormat(width, height, fps, bitrate, profile = null,
                level = null, maxBFrames = null, prependHeaders = false, priorityRealtime = false),
        )
        var lastError: Throwable? = null
        for (format in attempts) {
            val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            try {
                codec.setCallback(callback, handler)
                codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                return codec
            } catch (e: Throwable) {
                lastError = e
                runCatching { codec.release() }
                // Changing AVC profiles cannot fix a Settings provider lookup.
                if (e is SecurityException && e.isSkydiveSettingsFailure(Process.myUid())) throw e
            }
        }
        throw SessionFault("encoderInitFailed", lastError?.message)
    }

    private fun buildFormat(
        width: Int,
        height: Int,
        fps: Int,
        bitrate: Int,
        profile: Int?,
        level: Int?,
        maxBFrames: Int?,
        prependHeaders: Boolean,
        priorityRealtime: Boolean,
    ): MediaFormat = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
        setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
        setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
        setInteger(MediaFormat.KEY_FRAME_RATE, fps)
        setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        setLong(MediaFormat.KEY_REPEAT_PREVIOUS_FRAME_AFTER, 100_000L)
        if (profile != null) setInteger(MediaFormat.KEY_PROFILE, profile)
        if (level != null) setInteger(MediaFormat.KEY_LEVEL, level)
        if (maxBFrames != null && Build.VERSION.SDK_INT >= 29) {
            setInteger(MediaFormat.KEY_MAX_B_FRAMES, maxBFrames)
        }
        if (prependHeaders && Build.VERSION.SDK_INT >= 29) {
            setInteger(MediaFormat.KEY_PREPEND_HEADER_TO_SYNC_FRAMES, 1)
        }
        if (priorityRealtime) {
            setInteger(MediaFormat.KEY_PRIORITY, 0)
        }
    }

    // ---- Dual-stack video stream server ------------------------------------

    private fun startAcceptThreads(gen: Long, token: String, expectedUid: Int?) {
        localServer?.let { server ->
            Thread({
                acceptLoopLocal(gen, server, token, expectedUid)
            }, "dsh-skydive-acc-unix").apply { isDaemon = true; start() }
        }
        tcpServer?.let { server ->
            Thread({
                acceptLoopTcp(gen, server, token)
            }, "dsh-skydive-acc-tcp").apply { isDaemon = true; start() }
        }
    }

    private fun acceptLoopLocal(gen: Long, server: LocalServerSocket, token: String, expectedUid: Int?) {
        while (gen == sessionGen.get() && !clientAccepted.get()) {
            val sock = try {
                server.accept()
            } catch (_: Throwable) {
                return
            }
            if (gen != sessionGen.get() || clientAccepted.get()) {
                runCatching { sock.close() }
                return
            }
            val uid = runCatching { sock.peerCredentials.uid }.getOrDefault(-1)
            if (expectedUid != null && uid != expectedUid) {
                runCatching { sock.close() }
                continue
            }
            if (authenticateAndAttach(gen, sock, sock.inputStream, sock.outputStream, token) { ms ->
                runCatching { sock.soTimeout = ms }
            }) return
        }
    }

    private fun acceptLoopTcp(gen: Long, server: ServerSocket, token: String) {
        while (gen == sessionGen.get() && !clientAccepted.get()) {
            val sock = try {
                server.accept()
            } catch (_: Throwable) {
                return
            }
            if (gen != sessionGen.get() || clientAccepted.get()) {
                runCatching { sock.close() }
                return
            }
            runCatching { sock.tcpNoDelay = true }
            if (authenticateAndAttach(gen, sock, sock.getInputStream(), sock.getOutputStream(), token) { ms ->
                runCatching { sock.soTimeout = ms }
            }) return
        }
    }

    private fun authenticateAndAttach(
        gen: Long,
        sock: Closeable,
        input: InputStream,
        output: OutputStream,
        token: String,
        setTimeout: (Int) -> Unit,
    ): Boolean {
        try {
            setTimeout(AUTH_TIMEOUT_MS)
            val line = readAuthLine(BufferedInputStream(input), MAX_AUTH_LINE)
            if (line == null || !MessageDigest.isEqual(line.toByteArray(Charsets.UTF_8), token.toByteArray(Charsets.UTF_8))) {
                runCatching { sock.close() }
                return false
            }
            setTimeout(0)
            if (gen != sessionGen.get() || !clientAccepted.compareAndSet(false, true)) {
                runCatching { sock.close() }
                return false
            }
            synchronized(stateLock) {
                if (gen != sessionGen.get()) {
                    runCatching { sock.close() }
                    return false
                }
                clientSocket = sock
                clientOut = BufferedOutputStream(output, 65536)
                // Single-client rule: close both listeners immediately once authenticated.
                closeListenersLocked()
            }
            txLock.withLock {
                // Re-seed config + latest IDR right at the head so the peer gets pixels at once.
                val seed = ArrayList<StreamPacket>(2)
                cachedConfig?.let { seed += it }
                cachedIdr?.let { seed += it }
                if (seed.isNotEmpty()) {
                    for (pkt in seed.asReversed()) txQueue.addFirst(pkt)
                }
                txReady.signalAll()
            }
            runCatching { handleRequestIdr() }
            return true
        } catch (_: Throwable) {
            runCatching { sock.close() }
            return false
        }
    }

    private fun enqueuePacket(gen: Long, packet: StreamPacket) {
        txLock.withLock {
            if (gen != sessionGen.get()) return
            if ((packet.flags and FRAME_FLAG_CONFIG) != 0) {
                cachedConfig = packet
            }
            if ((packet.flags and FRAME_FLAG_KEYFRAME) != 0) {
                cachedIdr = packet
            }
            if (clientOut == null) return
            // Bounded backpressure: drop oldest non-key/non-config P-frame to keep latency near 0.
            while (txQueue.size >= MAX_TX_QUEUE) {
                val iter = txQueue.iterator()
                var dropped = false
                while (iter.hasNext()) {
                    val item = iter.next()
                    if ((item.flags and (FRAME_FLAG_KEYFRAME or FRAME_FLAG_CONFIG)) == 0) {
                        iter.remove()
                        dropped = true
                        break
                    }
                }
                if (!dropped) txQueue.pollFirst()
            }
            txQueue.addLast(packet)
            txReady.signalAll()
        }
    }

    private fun startTxWriterThread(gen: Long) {
        Thread({
            val header = ByteArray(16)
            header[0] = FRAME_MAGIC_0
            header[1] = FRAME_MAGIC_1
            while (gen == sessionGen.get()) {
                val pkt: StreamPacket?
                val out: OutputStream?
                txLock.withLock {
                    while (gen == sessionGen.get() && (clientOut == null || txQueue.isEmpty())) {
                        try {
                            txReady.await(200L, TimeUnit.MILLISECONDS)
                        } catch (_: InterruptedException) {
                            return@Thread
                        }
                    }
                    if (gen != sessionGen.get()) return@Thread
                    out = clientOut
                    pkt = txQueue.pollFirst()
                }
                if (out == null || pkt == null) continue
                try {
                    val flags = pkt.flags and 0xFFFF
                    header[2] = (flags ushr 8).toByte()
                    header[3] = flags.toByte()
                    val pts = pkt.ptsUs
                    header[4] = (pts ushr 56).toByte()
                    header[5] = (pts ushr 48).toByte()
                    header[6] = (pts ushr 40).toByte()
                    header[7] = (pts ushr 32).toByte()
                    header[8] = (pts ushr 24).toByte()
                    header[9] = (pts ushr 16).toByte()
                    header[10] = (pts ushr 8).toByte()
                    header[11] = pts.toByte()
                    val len = pkt.data.size
                    header[12] = (len ushr 24).toByte()
                    header[13] = (len ushr 16).toByte()
                    header[14] = (len ushr 8).toByte()
                    header[15] = len.toByte()
                    out.write(header)
                    out.write(pkt.data)
                    out.flush()
                } catch (_: Throwable) {
                    val sock = clientSocket
                    clientOut = null
                    clientSocket = null
                    runCatching { sock?.close() }
                    return@Thread
                }
            }
        }, "dsh-skydive-tx").apply { isDaemon = true; start() }
    }

    // ---- Atomic input injections -------------------------------------------

    private fun injectTap(displayId: Int, x: Int, y: Int, gen: Long) {
        val down = SystemClock.uptimeMillis()
        sendSingleMotion(displayId, MotionEvent.ACTION_DOWN, x.toFloat(), y.toFloat(), down)
        sleepChecked(45L, gen)
        sendSingleMotion(displayId, MotionEvent.ACTION_UP, x.toFloat(), y.toFloat(), down)
    }

    private fun injectLongPress(displayId: Int, x: Int, y: Int, durationMs: Long, gen: Long) {
        val down = SystemClock.uptimeMillis()
        sendSingleMotion(displayId, MotionEvent.ACTION_DOWN, x.toFloat(), y.toFloat(), down)
        sleepChecked(durationMs, gen)
        sendSingleMotion(displayId, MotionEvent.ACTION_UP, x.toFloat(), y.toFloat(), down)
    }

    private fun injectSwipe(
        displayId: Int,
        x0: Int,
        y0: Int,
        x1: Int,
        y1: Int,
        durationMs: Long,
        easeOut: Boolean,
        settleHoldMs: Long,
        gen: Long,
    ) {
        val down = SystemClock.uptimeMillis()
        if (easeOut) {
            val dur = durationMs.coerceIn(140L, 1_500L)
            val steps = (dur / 12L).toInt().coerceIn(10, 40)
            val stepMs = (dur / steps).coerceAtLeast(8L)
            sendSingleMotion(displayId, MotionEvent.ACTION_DOWN, x0.toFloat(), y0.toFloat(), down)
            sleepChecked(maxOf(stepMs, 16L), gen)
            for (i in 1..steps) {
                val t = i.toDouble() / steps.toDouble()
                val ease = 1.0 - (1.0 - t).pow(3.0)
                val px = (x0 + (x1 - x0) * ease).toFloat()
                val py = (y0 + (y1 - y0) * ease).toFloat()
                sendSingleMotion(displayId, MotionEvent.ACTION_MOVE, px, py, down)
                if (i < steps) sleepChecked(stepMs, gen)
            }
        } else {
            val dur = durationMs.coerceIn(50L, 3_000L)
            val steps = if (dur <= 200L) 10 else (dur / 15L).toInt().coerceIn(8, 30)
            val stepMs = (dur / steps).coerceAtLeast(8L)
            sendSingleMotion(displayId, MotionEvent.ACTION_DOWN, x0.toFloat(), y0.toFloat(), down)
            for (i in 1 until steps) {
                sleepChecked(stepMs, gen)
                val t = i.toFloat() / steps.toFloat()
                val px = x0 + (x1 - x0) * t
                val py = y0 + (y1 - y0) * t
                sendSingleMotion(displayId, MotionEvent.ACTION_MOVE, px, py, down)
            }
            sleepChecked(stepMs, gen)
        }
        // Zero-fling anchor hold: flush Android VelocityTracker's trailing window to 0 px/s before ACTION_UP.
        if (settleHoldMs > 0L) {
            val hold = settleHoldMs.coerceIn(20L, 400L)
            val half = (hold / 2L).coerceAtLeast(15L)
            sleepChecked(half, gen)
            sendSingleMotion(displayId, MotionEvent.ACTION_MOVE, x1.toFloat(), y1.toFloat(), down)
            sleepChecked((hold - half).coerceAtLeast(15L), gen)
        }
        sendSingleMotion(displayId, MotionEvent.ACTION_UP, x1.toFloat(), y1.toFloat(), down)
    }

    private fun injectPinch(
        displayId: Int,
        cx: Int,
        cy: Int,
        startHalfSpan: Float,
        endHalfSpan: Float,
        durationMs: Long,
        gen: Long,
    ) {
        val (w, h) = activeDisplayBounds(displayId)
        val maxX = (w - 1).coerceAtLeast(1).toFloat()
        val maxY = (h - 1).coerceAtLeast(1).toFloat()
        val cyClamped = cy.toFloat().coerceIn(0f, maxY)
        val steps = (durationMs / 20L).toInt().coerceIn(6, 24)
        val stepMs = (durationMs / steps).coerceAtLeast(10L)

        val props = arrayOf(
            MotionEvent.PointerProperties().apply {
                id = 0
                toolType = MotionEvent.TOOL_TYPE_FINGER
            },
            MotionEvent.PointerProperties().apply {
                id = 1
                toolType = MotionEvent.TOOL_TYPE_FINGER
            },
        )
        val coords = arrayOf(
            MotionEvent.PointerCoords().apply { pressure = 1f; size = 1f },
            MotionEvent.PointerCoords().apply { pressure = 1f; size = 1f },
        )

        fun setSpan(half: Float) {
            coords[0].x = (cx - half).coerceIn(0f, maxX)
            coords[0].y = cyClamped
            coords[1].x = (cx + half).coerceIn(0f, maxX)
            coords[1].y = cyClamped
        }

        val down = SystemClock.uptimeMillis()
        setSpan(startHalfSpan.coerceAtLeast(4f))
        sendMultiMotion(displayId, MotionEvent.ACTION_DOWN, 1, props, coords, down)
        sendMultiMotion(
            displayId,
            MotionEvent.ACTION_POINTER_DOWN or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT),
            2,
            props,
            coords,
            down,
        )
        sleepChecked(stepMs, gen)

        for (i in 1..steps) {
            val t = i.toDouble() / steps.toDouble()
            val ease = t * t * (3.0 - 2.0 * t)
            val half = (startHalfSpan + (endHalfSpan - startHalfSpan) * ease).toFloat().coerceAtLeast(4f)
            setSpan(half)
            sendMultiMotion(displayId, MotionEvent.ACTION_MOVE, 2, props, coords, down)
            sleepChecked(stepMs, gen)
        }

        sendMultiMotion(
            displayId,
            MotionEvent.ACTION_POINTER_UP or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT),
            2,
            props,
            coords,
            down,
        )
        sendMultiMotion(displayId, MotionEvent.ACTION_UP, 1, props, coords, down)
    }

    private fun injectSystemGesture(displayId: Int, gesture: String, gen: Long) {
        // Virtual displays have no SystemUI edge gesture bar: back maps cleanly to KEYCODE_BACK.
        if (displayId > Display.DEFAULT_DISPLAY && (gesture == "back_right" || gesture == "back_left" || gesture == "back")) {
            injectKeyPress(displayId, KeyEvent.KEYCODE_BACK, gen)
            return
        }
        val (w, h) = activeDisplayBounds(displayId)
        val x0: Float
        val y0: Float
        val x1: Float
        val y1: Float
        var holdMs = 0L
        when (gesture) {
            "back_right", "back" -> {
                x0 = (w - 2).coerceAtLeast(1).toFloat()
                y0 = h * 0.50f
                x1 = w * 0.72f
                y1 = h * 0.50f
            }
            "back_left" -> {
                x0 = 2f
                y0 = h * 0.50f
                x1 = w * 0.28f
                y1 = h * 0.50f
            }
            "home" -> {
                x0 = w * 0.50f
                y0 = (h - 2).coerceAtLeast(1).toFloat()
                x1 = w * 0.50f
                y1 = h * 0.72f
            }
            "recents", "overview", "multitask" -> {
                x0 = w * 0.50f
                y0 = (h - 2).coerceAtLeast(1).toFloat()
                x1 = w * 0.50f
                y1 = h * 0.72f
                holdMs = 650L
            }
            "notifications", "notification", "shade" -> {
                x0 = w * 0.50f
                y0 = 2f
                x1 = w * 0.50f
                y1 = h * 0.35f
            }
            else -> throw SessionFault("invalidArguments", "unknown gesture: $gesture")
        }

        val steps = 14
        val down = SystemClock.uptimeMillis()
        sendSingleMotion(displayId, MotionEvent.ACTION_DOWN, x0, y0, down)
        sleepChecked(24L, gen)
        for (i in 1..steps) {
            val t = i.toFloat() / steps.toFloat()
            val px = x0 + (x1 - x0) * t
            val py = y0 + (y1 - y0) * t
            sendSingleMotion(displayId, MotionEvent.ACTION_MOVE, px, py, down)
            sleepChecked(18L, gen)
        }
        if (holdMs > 0L) {
            sleepChecked(holdMs, gen)
        }
        sendSingleMotion(displayId, MotionEvent.ACTION_UP, x1, y1, down)
    }

    private fun injectKeyPress(displayId: Int, keyCode: Int, gen: Long) {
        val now = SystemClock.uptimeMillis()
        val down = KeyEvent(
            now, now, KeyEvent.ACTION_DOWN, keyCode, 0, 0,
            KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD,
        )
        injectEvent(displayId, down)
        sleepChecked(12L, gen)
        val up = KeyEvent(
            now, SystemClock.uptimeMillis(), KeyEvent.ACTION_UP, keyCode, 0, 0,
            KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD,
        )
        injectEvent(displayId, up)
    }

    private fun injectText(displayId: Int, text: String, gen: Long) {
        val remaining = if (isPureAsciiPrintable(text)) {
            val kcm = KeyCharacterMap.load(KeyCharacterMap.VIRTUAL_KEYBOARD)
            typeSkydiveAsciiPrefix(text) { chunk ->
                val events = kcm.getEvents(chunk.toCharArray()) ?: return@typeSkydiveAsciiPrefix false
                for (ev in events) {
                    val now = SystemClock.uptimeMillis()
                    val key = KeyEvent(
                        now, now, ev.action, ev.keyCode, 0, ev.metaState,
                        KeyCharacterMap.VIRTUAL_KEYBOARD, ev.scanCode, ev.flags, InputDevice.SOURCE_KEYBOARD,
                    )
                    injectEvent(displayId, key)
                }
                true
            }
        } else text
        if (remaining.isEmpty()) return

        // Non-ASCII (Chinese / Emoji / unmapped chars): IClipboard write + KEYCODE_PASTE + 250ms async restore.
        val limited = truncateUtf8(remaining, MAX_PASTE_BYTES)
        val myGen = pasteGen.incrementAndGet()
        val previousClip = runCatching { getPrimaryClip() }.getOrNull()
        val wrote = setPrimaryClip(ClipData.newPlainText("dsh_skydive", limited))
        if (!wrote) throw SessionFault("clipboardUnavailable", "failed to write privileged clipboard")
        sleepChecked(20L, gen)
        injectKeyPress(displayId, KeyEvent.KEYCODE_PASTE, gen)
        if (previousClip != null) {
            restoreExecutor.schedule({
                if (pasteGen.get() == myGen) {
                    runCatching { setPrimaryClip(previousClip) }
                }
            }, 250L, TimeUnit.MILLISECONDS)
        }
    }

    private fun sendSingleMotion(displayId: Int, action: Int, x: Float, y: Float, downTime: Long) {
        val event = MotionEvent.obtain(downTime, SystemClock.uptimeMillis(), action, x, y, 0)
        event.source = InputDevice.SOURCE_TOUCHSCREEN
        try {
            injectEvent(displayId, event)
        } finally {
            event.recycle()
        }
    }

    private fun sendMultiMotion(
        displayId: Int,
        action: Int,
        pointerCount: Int,
        props: Array<MotionEvent.PointerProperties>,
        coords: Array<MotionEvent.PointerCoords>,
        downTime: Long,
    ) {
        val event = MotionEvent.obtain(
            downTime,
            SystemClock.uptimeMillis(),
            action,
            pointerCount,
            props,
            coords,
            0,
            0,
            1f,
            1f,
            0,
            0,
            InputDevice.SOURCE_TOUCHSCREEN,
            0,
        )
        try {
            injectEvent(displayId, event)
        } finally {
            event.recycle()
        }
    }

    @SuppressLint("BlockedPrivateApi")
    private fun injectEvent(displayId: Int, event: InputEvent) {
        try {
            setDisplayIdMethod.invoke(event, displayId)
            val accepted = injectInputEventMethod.invoke(inputManager, event, INJECT_MODE_WAIT_FOR_FINISH) == true
            if (!accepted) throw SessionFault("inputRejected")
        } catch (e: InvocationTargetException) {
            val cause = e.targetException
            if (cause is SecurityException) throw cause
            throw SessionFault("inputFailed", cause?.message)
        } catch (e: ReflectiveOperationException) {
            throw SessionFault("inputApiUnavailable", e.message)
        }
    }

    // ---- Launch app --------------------------------------------------------

    private fun launchAppOnDisplay(
        query: String,
        extraCandidates: List<String>,
        denyPackages: Set<String>,
        display: Display,
    ): String {
        val resolved = resolveLaunchPackage(query, extraCandidates)
            ?: throw SessionFault("appNotFound", query)
        val (pkg, intent) = resolved
        if (pkg in denyPackages) throw SessionFault("safety_blocked", pkg)

        val flags = if (display.displayId > Display.DEFAULT_DISPLAY) {
            Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK
        } else {
            Intent.FLAG_ACTIVITY_NEW_TASK
        }
        intent.addFlags(flags)
        val options = ActivityOptions.makeBasic().apply { launchDisplayId = display.displayId }.toBundle()
        val launchCtx = if (display.displayId > Display.DEFAULT_DISPLAY) {
            privileged.createDisplayContext(display)
        } else {
            privileged
        }
        var pending: PendingIntent? = null
        try {
            pending = PendingIntent.getActivity(
                launchCtx,
                display.displayId,
                intent,
                PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE,
            )
            pending.send(privileged, 0, null, null, null, null, options)
        } catch (_: SecurityException) {
            throw SessionFault("launchDenied", pkg)
        } catch (_: PendingIntent.CanceledException) {
            throw SessionFault("launchCancelled", pkg)
        } finally {
            pending?.let { runCatching { it.cancel() } }
        }
        return pkg
    }

    private fun resolveLaunchPackage(query: String, extraCandidates: List<String>): Pair<String, Intent>? {
        val pm = privileged.packageManager
        val trimmed = query.trim()

        // A missing explicit package must not open a similarly named app.
        if (PACKAGE_REGEX.matches(trimmed)) {
            return pm.getLaunchIntentForPackage(trimmed)?.let { trimmed to it }
        }

        // 2. Caller candidates + built-in alias table
        val candidates = LinkedHashSet<String>().apply {
            addAll(extraCandidates)
            addAll(SkydiveAppAliases.resolve(trimmed))
        }
        for (pkg in candidates) {
            pm.getLaunchIntentForPackage(pkg)?.let { return pkg to it }
        }

        // 3. Fuzzy match against all launchable activities (exact label first, then contains)
        val mainIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val apps = runCatching { pm.queryIntentActivities(mainIntent, 0) }.getOrDefault(emptyList())
        val needle = trimmed.lowercase()
        var containsMatch: String? = null
        for (info in apps) {
            val pkg = info.activityInfo?.packageName ?: continue
            val label = runCatching { info.loadLabel(pm).toString() }.getOrDefault("")
            val labelLower = label.trim().lowercase()
            if (labelLower == needle || pkg.lowercase() == needle) {
                pm.getLaunchIntentForPackage(pkg)?.let { return pkg to it }
            }
            if (containsMatch == null && (labelLower.contains(needle) || pkg.lowercase().contains(needle))) {
                containsMatch = pkg
            }
        }
        if (containsMatch != null) {
            pm.getLaunchIntentForPackage(containsMatch)?.let { return containsMatch to it }
        }
        return null
    }

    // ---- Privileged system queries & IClipboard ----------------------------

    private fun queryTopPackage(displayId: Int): String? {
        runCatching {
            val rows = rootTasksMethod.invoke(taskManager, displayId) as? List<*>
            if (!rows.isNullOrEmpty()) {
                val chosen = rows.firstOrNull {
                    runCatching {
                        rootTaskInfoType.getField("isFocused").getBoolean(it) &&
                            rootTaskInfoType.getField("isVisible").getBoolean(it)
                    }.getOrDefault(false)
                } ?: rows.firstOrNull {
                    runCatching { rootTaskInfoType.getField("isVisible").getBoolean(it) }.getOrDefault(false)
                } ?: rows.first()
                val comp = chosen?.let { rootTaskInfoType.getField("topActivity").get(it) as? ComponentName }
                if (comp != null) return comp.packageName
            }
        }
        return runCatching {
            val field = taskDisplayIdField ?: return@runCatching null
            @Suppress("DEPRECATION")
            activities.getRunningTasks(25)
                .firstOrNull { runCatching { field.getInt(it) }.getOrDefault(-1) == displayId }
                ?.topActivity?.packageName
        }.getOrNull()
    }

    private fun isKeyguardLocked(): Boolean = try {
        keyguardLockedQuery.invoke(windowManager) as Boolean
    } catch (e: InvocationTargetException) {
        throw e.targetException
    }

    private fun setImePolicyHide(displayId: Int) {
        // DISPLAY_IME_POLICY_HIDE == 2
        windowManagerType.getMethod("setDisplayImePolicy", Int::class.javaPrimitiveType, Int::class.javaPrimitiveType)
            .invoke(windowManager, displayId, 2)
    }

    private fun expectedAppUid(): Int? = runCatching {
        privileged.packageManager.getApplicationInfo(Proto.APP_PACKAGE, 0).uid
    }.getOrNull()

    private fun currentUserId(): Int {
        val uid = expectedAppUid() ?: Process.myUid()
        return (uid / 100_000).coerceAtLeast(0)
    }

    private fun activeDisplayBounds(displayId: Int): Pair<Int, Int> {
        if (displayId > Display.DEFAULT_DISPLAY && streamWidth > 0 && streamHeight > 0) {
            return streamWidth to streamHeight
        }
        return defaultDisplaySize()
    }

    private fun defaultDisplaySize(): Pair<Int, Int> {
        val disp = displays.getDisplay(Display.DEFAULT_DISPLAY)
        if (disp != null) {
            val mode = disp.mode
            if (mode != null && mode.physicalWidth > 0 && mode.physicalHeight > 0) {
                val rot = disp.rotation
                return if (rot == Surface.ROTATION_90 || rot == Surface.ROTATION_270) {
                    mode.physicalHeight to mode.physicalWidth
                } else {
                    mode.physicalWidth to mode.physicalHeight
                }
            }
        }
        return 1080 to 2400
    }

    @SuppressLint("PrivateApi")
    private fun clipboardService(): Any? {
        clipboardCache?.let { return it }
        return runCatching {
            val binder = Class.forName("android.os.ServiceManager")
                .getMethod("getService", String::class.java)
                .invoke(null, "clipboard") as? IBinder ?: return@runCatching null
            Class.forName("android.content.IClipboard\$Stub")
                .getMethod("asInterface", IBinder::class.java)
                .invoke(null, binder)
                ?.also { clipboardCache = it }
        }.getOrNull()
    }

    private fun clipboardCallingPackages(): List<String> =
        if (Process.myUid() == Process.SHELL_UID) listOf("com.android.shell")
        else listOf("com.android.shell", "android")

    private fun setPrimaryClip(clip: ClipData): Boolean {
        val cb = clipboardService() ?: return false
        val methods = cb.javaClass.methods.filter { it.name == "setPrimaryClip" }
            .sortedByDescending { it.parameterTypes.size }
        val userId = currentUserId()
        for (pkg in clipboardCallingPackages()) {
            for (m in methods) {
                val types = m.parameterTypes
                if (types.isEmpty() || types[0] != ClipData::class.java) continue
                val args = arrayOfNulls<Any>(types.size)
                args[0] = clip
                var strIdx = 0
                var intIdx = 0
                var supported = true
                for (i in 1 until types.size) {
                    when (types[i]) {
                        String::class.java -> {
                            args[i] = if (strIdx == 0) pkg else null
                            strIdx++
                        }
                        Int::class.javaPrimitiveType, Int::class.javaObjectType -> {
                            args[i] = if (intIdx == 0) userId else 0
                            intIdx++
                        }
                        Boolean::class.javaPrimitiveType, Boolean::class.javaObjectType -> {
                            args[i] = false
                        }
                        else -> { supported = false; break }
                    }
                }
                if (!supported) continue
                val ok = runCatching { m.invoke(cb, *args); true }.getOrDefault(false)
                if (ok) return true
            }
        }
        return false
    }

    private fun getPrimaryClip(): ClipData? {
        val cb = clipboardService() ?: return null
        val methods = cb.javaClass.methods.filter { it.name == "getPrimaryClip" }
            .sortedByDescending { it.parameterTypes.size }
        val userId = currentUserId()
        for (pkg in clipboardCallingPackages()) {
            for (m in methods) {
                val types = m.parameterTypes
                val args = arrayOfNulls<Any>(types.size)
                var strIdx = 0
                var intIdx = 0
                var supported = true
                for (i in types.indices) {
                    when (types[i]) {
                        String::class.java -> {
                            args[i] = if (strIdx == 0) pkg else null
                            strIdx++
                        }
                        Int::class.javaPrimitiveType, Int::class.javaObjectType -> {
                            args[i] = if (intIdx == 0) userId else 0
                            intIdx++
                        }
                        Boolean::class.javaPrimitiveType, Boolean::class.javaObjectType -> {
                            args[i] = false
                        }
                        else -> { supported = false; break }
                    }
                }
                if (!supported) continue
                val clip = runCatching { m.invoke(cb, *args) as? ClipData }.getOrNull()
                if (clip != null) return clip
            }
        }
        return null
    }

    // ---- Utilities ---------------------------------------------------------

    private fun sleepChecked(ms: Long, expectedGen: Long) {
        if (ms <= 0L) return
        val end = SystemClock.uptimeMillis() + ms
        while (true) {
            if (sessionGen.get() != expectedGen) throw SessionFault("cancelled")
            val left = end - SystemClock.uptimeMillis()
            if (left <= 0L) return
            try {
                Thread.sleep(minOf(left, 50L))
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                throw SessionFault("cancelled")
            }
        }
    }

    private fun failure(code: String, detail: String? = null) = Bundle().apply {
        putBoolean(Proto.OK, false)
        putString(Proto.ERROR, code)
        detail?.let { putString(Proto.ERROR_DETAIL, it) }
    }

    private class SessionFault(val code: String, val detail: String? = null) : Exception(detail ?: code)

    companion object {
        const val MODE_BACKGROUND_VIRTUAL = "background_virtual"
        const val MODE_MAIN_PRIVILEGED = "main_privileged"

        const val FRAME_MAGIC_0: Byte = 0x53 // 'S'
        const val FRAME_MAGIC_1: Byte = 0x44 // 'D'
        const val FRAME_FLAG_KEYFRAME = 1
        const val FRAME_FLAG_CONFIG = 2

        private const val INJECT_MODE_WAIT_FOR_FINISH = 2
        private const val AUTH_TIMEOUT_MS = 3_000
        private const val MAX_AUTH_LINE = 256
        private const val MAX_TX_QUEUE = 6
        private const val MAX_PASTE_BYTES = 262_139

        private val PACKAGE_REGEX = Regex("[a-zA-Z][a-zA-Z0-9_]*(\\.[a-zA-Z0-9_]+)+")
        private val RANDOM = SecureRandom()

        private fun align16(v: Int): Int = (v and 15.inv()).coerceAtLeast(16)

        private fun randomHex(bytes: Int): String {
            val buf = ByteArray(bytes)
            RANDOM.nextBytes(buf)
            return buf.joinToString("") { "%02x".format(it) }
        }

        private fun readAuthLine(input: InputStream, maxBytes: Int): String? {
            val out = ByteArrayOutputStream()
            while (true) {
                val b = input.read()
                if (b < 0) return if (out.size() == 0) null else out.toString("UTF-8")
                if (b == '\n'.code) return out.toString("UTF-8").removeSuffix("\r")
                if (out.size() >= maxBytes) return null
                out.write(b)
            }
        }

        private fun isPureAsciiPrintable(text: String): Boolean {
            for (ch in text) {
                val c = ch.code
                if (c !in 0x20..0x7E && ch != '\n' && ch != '\t') return false
            }
            return true
        }

        private fun truncateUtf8(text: String, maxBytes: Int): String {
            val bytes = text.toByteArray(Charsets.UTF_8)
            if (bytes.size <= maxBytes) return text
            val sb = StringBuilder()
            var used = 0
            var i = 0
            while (i < text.length) {
                val cp = text.codePointAt(i)
                val count = Character.charCount(cp)
                val part = text.substring(i, i + count)
                val partLen = part.toByteArray(Charsets.UTF_8).size
                if (used + partLen > maxBytes) break
                sb.append(part)
                used += partLen
                i += count
            }
            return sb.toString()
        }
    }
}

/** The launch was already sent. Only a package observed on that display belongs in the reply. */
internal inline fun observeSkydiveLaunch(
    target: String,
    nowMs: () -> Long,
    waitMs: (Long) -> Unit,
    timeoutMs: Long = 150L,
    topPackage: () -> String?,
): String? {
    val deadline = nowMs() + timeoutMs
    var observed = topPackage()
    while (observed != target) {
        val remaining = deadline - nowMs()
        if (remaining <= 0L) break
        waitMs(minOf(50L, remaining))
        observed = topPackage()
    }
    return observed
}

/** An unmappable chunk has emitted no events. Only it and the following text need pasting. */
internal inline fun typeSkydiveAsciiPrefix(text: String, typeChunk: (String) -> Boolean): String {
    var offset = 0
    while (offset < text.length) {
        val end = minOf(offset + 300, text.length)
        if (!typeChunk(text.substring(offset, end))) return text.substring(offset)
        offset = end
    }
    return ""
}
