package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.view.Surface
import io.github.ccch1mneyyy.dsh_app.R
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Foreground service (`mediaProjection`) that mirrors the default physical display straight into
 * a hardware H.264 [MediaCodec] input surface and delivers Annex-B frames in-process to Skydive.
 * Used by both `main_privileged` and `main_a11y` modes.
 */
class SkydiveProjectionService : Service() {

    fun interface FrameSink {
        fun onFrame(bytes: ByteArray, isKeyFrame: Boolean, isConfig: Boolean, ptsUs: Long, width: Int, height: Int)
    }

    private val main = Handler(Looper.getMainLooper())
    private lateinit var workerThread: HandlerThread
    private lateinit var worker: Handler
    private val captureGen = AtomicLong(0)
    private val stopped = AtomicBoolean(false)
    private var foregroundStarted = false
    private var activeFgsType = 0
    private var receiverRegistered = false
    private var activeRequestId = 0L
    private var lastStartId = 0

    @Volatile private var boundCapture: PendingCapture? = null
    @Volatile private var projection: MediaProjection? = null
    @Volatile private var virtualDisplay: VirtualDisplay? = null
    @Volatile private var encoder: MediaCodec? = null
    @Volatile private var inputSurface: Surface? = null

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            teardown("projection_stopped", captureGen.get())
        }
    }

    private val screenOffReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_SCREEN_OFF) {
                teardown("screen_off", captureGen.get())
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        workerThread = HandlerThread("dsh-skydive-mp").apply { start() }
        worker = Handler(workerThread.looper)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    @Suppress("DEPRECATION")
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val requestId = intent?.getLongExtra(SkydiveProjectionActivity.EXTRA_REQUEST_ID, 0L) ?: 0L
        val resultCode = intent?.getIntExtra(SkydiveProjectionActivity.EXTRA_RESULT_CODE, Activity.RESULT_CANCELED)
            ?: Activity.RESULT_CANCELED
        val resultData = if (Build.VERSION.SDK_INT >= 33) {
            intent?.getParcelableExtra(SkydiveProjectionActivity.EXTRA_RESULT_DATA, Intent::class.java)
        } else {
            intent?.getParcelableExtra(SkydiveProjectionActivity.EXTRA_RESULT_DATA)
        }
        val width = intent?.getIntExtra(SkydiveProjectionActivity.EXTRA_WIDTH, 480) ?: 480
        val height = intent?.getIntExtra(SkydiveProjectionActivity.EXTRA_HEIGHT, 1056) ?: 1056
        val fps = intent?.getIntExtra(SkydiveProjectionActivity.EXTRA_FPS, 20) ?: 20
        val bitrate = intent?.getIntExtra(SkydiveProjectionActivity.EXTRA_BITRATE, 2_500_000) ?: 2_500_000
        val withMicrophone = intent?.getBooleanExtra(SkydiveProjectionActivity.EXTRA_WITH_MICROPHONE, false) == true

        val gen = captureGen.incrementAndGet()
        lastStartId = startId
        stopped.set(false)
        boundCapture?.let { prev ->
            boundCapture = null
            prev.complete(ok = false, error = "replaced")
            prev.notifyStopped("replaced")
        }
        activeRequestId = requestId
        instance = this

        // Always enter foreground before any early return so rapid stop->start reuse or stale
        // startForegroundService intents never trip ForegroundServiceDidNotStartInTimeException.
        try {
            val micGranted = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
            val desiredType = resolveForegroundServiceTypes(Build.VERSION.SDK_INT, withMicrophone, micGranted)
            if (!foregroundStarted || activeFgsType != desiredType) {
                startProjectionForeground(includeMic = withMicrophone && micGranted, fgsType = desiredType)
            }
        } catch (_: Exception) {
            onConsentFailed(requestId, "projection_foreground_failed")
            teardown("projection_foreground_failed", gen)
            return START_NOT_STICKY
        }

        if (resultCode != Activity.RESULT_OK || resultData == null || !isPendingRequest(requestId)) {
            onConsentFailed(requestId, "projection_invalid")
            teardown("projection_invalid", gen)
            return START_NOT_STICKY
        }

        try {
            if (!receiverRegistered) {
                val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
                if (Build.VERSION.SDK_INT >= 33) {
                    registerReceiver(screenOffReceiver, filter, RECEIVER_NOT_EXPORTED)
                } else {
                    registerReceiver(screenOffReceiver, filter)
                }
                receiverRegistered = true
            }
            worker.post { startCapture(gen, requestId, resultCode, resultData, width, height, fps, bitrate) }
        } catch (_: Exception) {
            onConsentFailed(requestId, "projection_foreground_failed")
            teardown("projection_foreground_failed", gen)
        }
        return START_NOT_STICKY
    }

    private fun startProjectionForeground(includeMic: Boolean, fgsType: Int) {
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            nm.createNotificationChannel(
                NotificationChannel(
                    NOTIFICATION_CHANNEL_ID,
                    "Skydive 实时屏幕采集",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    setShowBadge(false)
                },
            )
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, NOTIFICATION_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setSmallIcon(R.drawable.ic_stat_dsh)
            .setContentTitle(if (includeMic) "Skydive 正在采集主屏与实时语音" else "Skydive 正在采集主屏画面")
            .setContentText("实时视觉控屏试验进行中，熄屏或停止后自动结束")
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(NOTIFICATION_ID, notification, fgsType)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        foregroundStarted = true
        activeFgsType = fgsType
    }

    private fun startCapture(
        gen: Long,
        requestId: Long,
        resultCode: Int,
        resultData: Intent,
        width: Int,
        height: Int,
        fps: Int,
        bitrate: Int,
    ) {
        // Release any leftover media resources if this Service instance was reused after a rapid stop.
        releaseMediaResources()
        val session = pendingSession?.takeIf { it.requestId == requestId && it.claim() }
        if (stopped.get() || gen != captureGen.get() || session == null) {
            teardown("projection_cancelled", gen)
            return
        }
        boundCapture = session
        if (pendingSession === session) pendingSession = null
        try {
            val manager = getSystemService(MediaProjectionManager::class.java)
            val mp = manager.getMediaProjection(resultCode, resultData)
                ?: throw IllegalStateException("getMediaProjection returned null")
            projection = mp
            mp.registerCallback(projectionCallback, worker)

            val alignedW = (width and 15.inv()).coerceAtLeast(16)
            val alignedH = (height and 15.inv()).coerceAtLeast(16)
            val encCallback = object : MediaCodec.Callback() {
                override fun onInputBufferAvailable(mc: MediaCodec, index: Int) = Unit
                override fun onOutputBufferAvailable(mc: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                    try {
                        if (stopped.get() || gen != captureGen.get()) return
                        if (info.size > 0) {
                            val buf = mc.getOutputBuffer(index)
                            if (buf != null) {
                                buf.position(info.offset)
                                buf.limit(info.offset + info.size)
                                val bytes = ByteArray(info.size)
                                buf.get(bytes)
                                val isKey = (info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
                                val isConfig = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                                session.sink.onFrame(bytes, isKey, isConfig, info.presentationTimeUs, alignedW, alignedH)
                            }
                        }
                    } catch (_: Throwable) {
                    } finally {
                        runCatching { mc.releaseOutputBuffer(index, false) }
                    }
                }
                override fun onError(mc: MediaCodec, e: MediaCodec.CodecException) {
                    teardown("encoder_error", gen)
                }
                override fun onOutputFormatChanged(mc: MediaCodec, format: MediaFormat) = Unit
            }

            // Asynchronous MediaCodec contract requires setCallback() before configure().
            val codec = createAndConfigureEncoder(alignedW, alignedH, fps, bitrate, encCallback, worker)
            encoder = codec
            val surface = codec.createInputSurface()
            inputSurface = surface

            val dpi = resources.configuration.densityDpi.coerceIn(160, 480)
            virtualDisplay = mp.createVirtualDisplay(
                "dsh-skydive-main",
                alignedW,
                alignedH,
                dpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                surface,
                null,
                worker,
            )
            codec.start()
            session.complete(ok = true, error = null)
        } catch (e: Exception) {
            session.complete(ok = false, error = "projection_start_failed:${e.javaClass.simpleName}")
            teardown("projection_start_failed", gen)
        }
    }

    private fun createAndConfigureEncoder(
        width: Int,
        height: Int,
        fps: Int,
        bitrate: Int,
        callback: MediaCodec.Callback,
        handler: Handler,
    ): MediaCodec {
        val attempts = listOf(
            buildFormat(width, height, fps, bitrate, MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline,
                MediaCodecInfo.CodecProfileLevel.AVCLevel4, 0, prepend = true, realtime = true),
            buildFormat(width, height, fps, bitrate, MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline,
                null, 0, prepend = true, realtime = false),
            buildFormat(width, height, fps, bitrate, null, null, 0, prepend = true, realtime = false),
            buildFormat(width, height, fps, bitrate, null, null, null, prepend = false, realtime = false),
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
            }
        }
        throw IllegalStateException("encoder configure failed: ${lastError?.message}", lastError)
    }

    private fun buildFormat(
        width: Int,
        height: Int,
        fps: Int,
        bitrate: Int,
        profile: Int?,
        level: Int?,
        maxBFrames: Int?,
        prepend: Boolean,
        realtime: Boolean,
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
        if (prepend && Build.VERSION.SDK_INT >= 29) {
            setInteger(MediaFormat.KEY_PREPEND_HEADER_TO_SYNC_FRAMES, 1)
        }
        if (realtime) {
            setInteger(MediaFormat.KEY_PRIORITY, 0)
        }
    }

    private fun requestSyncFrame() {
        val codec = encoder ?: return
        runCatching {
            codec.setParameters(Bundle().apply {
                putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
            })
        }
    }

    private fun updateVideoBitrate(bps: Int): Boolean {
        val codec = encoder ?: return false
        val clamped = bps.coerceIn(300_000, 12_000_000)
        return runCatching {
            codec.setParameters(Bundle().apply {
                putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, clamped)
            })
            true
        }.getOrDefault(false)
    }

    private fun releaseMediaResources() {
        runCatching { virtualDisplay?.release() }
        virtualDisplay = null
        encoder?.let { mc ->
            runCatching { mc.stop() }
            runCatching { mc.release() }
        }
        encoder = null
        runCatching { inputSurface?.release() }
        inputSurface = null
        projection?.let { mp ->
            runCatching { mp.unregisterCallback(projectionCallback) }
            runCatching { mp.stop() }
        }
        projection = null
    }

    private fun teardown(reason: String, expectedGen: Long = captureGen.get()) {
        if (expectedGen != captureGen.get()) return
        if (!stopped.compareAndSet(false, true)) return
        if (instance === this) instance = null
        val session = boundCapture ?: pendingSession?.takeIf { it.requestId == activeRequestId }
        boundCapture = null
        if (session != null && pendingSession === session) {
            pendingSession = null
        }
        session?.complete(ok = false, error = reason)
        session?.notifyStopped(reason)

        worker.post {
            if (captureGen.get() == expectedGen) {
                releaseMediaResources()
                main.post {
                    if (captureGen.get() == expectedGen) {
                        if (foregroundStarted) {
                            runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
                            foregroundStarted = false
                            activeFgsType = 0
                        }
                        stopSelf(lastStartId)
                    }
                }
            }
        }
    }

    override fun onDestroy() {
        teardown("service_destroyed", captureGen.get())
        if (receiverRegistered) {
            runCatching { unregisterReceiver(screenOffReceiver) }
            receiverRegistered = false
        }
        if (foregroundStarted) {
            runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
            foregroundStarted = false
            activeFgsType = 0
        }
        workerThread.quitSafely()
        super.onDestroy()
    }

    private class PendingCapture(
        val requestId: Long,
        val sink: FrameSink,
        private val onStopped: (String) -> Unit,
    ) {
        val latch = CountDownLatch(1)
        @Volatile var startedOk = false
        @Volatile var errorCode: String? = null
        private val claimed = AtomicBoolean(false)
        private val stopNotified = AtomicBoolean(false)

        fun claim(): Boolean = claimed.compareAndSet(false, true)
        fun isUnclaimed(): Boolean = !claimed.get()

        fun complete(ok: Boolean, error: String?) {
            if (latch.count > 0) {
                startedOk = ok
                errorCode = error
                latch.countDown()
            }
        }

        fun notifyStopped(reason: String) {
            if (stopNotified.compareAndSet(false, true)) {
                runCatching { onStopped(reason) }
            }
        }
    }

    data class StartResult(val ok: Boolean, val errorCode: String? = null)

    companion object {
        private const val NOTIFICATION_CHANNEL_ID = "dsh-skydive-projection"
        private const val NOTIFICATION_ID = 4391

        private val requestIds = AtomicLong(1)
        @Volatile private var instance: SkydiveProjectionService? = null
        @Volatile private var pendingSession: PendingCapture? = null

        internal fun isPendingRequest(requestId: Long): Boolean =
            requestId > 0L && pendingSession?.let { it.requestId == requestId && it.isUnclaimed() } == true

        internal fun onConsentFailed(requestId: Long, errorCode: String) {
            val current = pendingSession?.takeIf { it.requestId == requestId } ?: return
            if (pendingSession === current) pendingSession = null
            current.complete(ok = false, error = errorCode)
        }

        internal fun resolveForegroundServiceTypes(
            sdkInt: Int,
            withMicrophone: Boolean,
            micPermissionGranted: Boolean,
        ): Int {
            if (sdkInt < 29) return 0
            val base = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            return if (sdkInt >= 30 && withMicrophone && micPermissionGranted) {
                base or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            } else {
                base
            }
        }

        /**
         * Launches the transparent consent Activity and waits for the MediaProjection encoder
         * pipeline to come online (up to [timeoutMs]). Must be called off the main thread.
         */
        fun startCapture(
            appContext: Context,
            hostActivity: Activity?,
            width: Int,
            height: Int,
            fps: Int,
            bitrate: Int,
            sink: FrameSink,
            onStopped: (String) -> Unit,
            withMicrophone: Boolean = false,
            timeoutMs: Long = 35_000L,
        ): StartResult {
            stop(appContext)
            val id = requestIds.incrementAndGet()
            val pending = PendingCapture(id, sink, onStopped)
            pendingSession = pending
            val intent = Intent(appContext, SkydiveProjectionActivity::class.java)
                .putExtra(SkydiveProjectionActivity.EXTRA_REQUEST_ID, id)
                .putExtra(SkydiveProjectionActivity.EXTRA_WIDTH, width)
                .putExtra(SkydiveProjectionActivity.EXTRA_HEIGHT, height)
                .putExtra(SkydiveProjectionActivity.EXTRA_FPS, fps)
                .putExtra(SkydiveProjectionActivity.EXTRA_BITRATE, bitrate)
                .putExtra(SkydiveProjectionActivity.EXTRA_WITH_MICROPHONE, withMicrophone)
            try {
                if (hostActivity != null) {
                    hostActivity.startActivity(intent)
                } else {
                    intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    appContext.startActivity(intent)
                }
            } catch (_: Exception) {
                onConsentFailed(id, "projection_launch_failed")
                return StartResult(false, "projection_launch_failed")
            }

            val completed = try {
                pending.latch.await(timeoutMs, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                stop(appContext)
                return StartResult(false, "cancelled")
            }
            if (!completed) {
                stop(appContext)
                return StartResult(false, "projection_timeout")
            }
            return StartResult(pending.startedOk, pending.errorCode)
        }

        fun requestIdr() {
            instance?.requestSyncFrame()
        }

        fun setVideoBitrate(bps: Int): Boolean =
            instance?.updateVideoBitrate(bps) == true

        fun stop(context: Context) {
            val current = pendingSession
            pendingSession = null
            current?.complete(ok = false, error = "stopped")
            instance?.teardown("stopped")
            runCatching { context.stopService(Intent(context, SkydiveProjectionService::class.java)) }
        }
    }
}
