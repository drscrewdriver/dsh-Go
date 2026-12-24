package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.SystemClock
import org.webrtc.AudioSource
import org.webrtc.AudioTrack
import org.webrtc.BuiltinAudioDecoderFactoryFactory
import org.webrtc.BuiltinAudioEncoderFactoryFactory
import org.webrtc.DataChannel
import org.webrtc.IceCandidate
import org.webrtc.MediaConstraints
import org.webrtc.MediaStream
import org.webrtc.MediaStreamTrack
import org.webrtc.PeerConnection
import org.webrtc.PeerConnectionFactory
import org.webrtc.RtpReceiver
import org.webrtc.RtpTransceiver
import org.webrtc.SdpObserver
import org.webrtc.SessionDescription
import org.webrtc.VideoCodecInfo
import org.webrtc.VideoDecoder
import org.webrtc.VideoDecoderFactory
import org.webrtc.VideoSource
import org.webrtc.VideoTrack
import org.webrtc.audio.JavaAudioDeviceModule
import java.nio.ByteBuffer
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

typealias FrameStats = SkydiveWebRtcSession.FrameStats
typealias Listener = SkydiveWebRtcSession.Listener

/**
 * Self-contained Skydive WebRTC session:
 * - Isolated PeerConnectionFactory (never shares flutter_webrtc's mFactory)
 * - Strict m=audio (Opus silence, zero mic/focus/BT) -> m=video (passthrough H.264) -> m=application (skydive_v1)
 * - Request a fresh keyframe when capture stalls, without replaying older pixels
 */
class SkydiveWebRtcSession(
    private val appContext: Context,
    private val listener: Listener,
) {
    data class FrameStats(
        val framesSubmitted: Long,
        val keyFramesSubmitted: Long,
        val width: Int,
        val height: Int,
        val recentFps: Double,
    )

    interface Listener {
        fun onVideoFrame(frame: PackedFrame) {}
        fun onConnectionState(state: String)
        fun onDataChannelOpen()
        fun onDataChannelMessage(text: String)
        fun onDataChannelClosed()
        fun onKeyFrameRequested()
        /** Static-screen keepalive IDR request (separate from urgent PLI / connect IDR). */
        fun onKeepaliveKeyFrameRequested() = onKeyFrameRequested()
        fun onError(code: String, message: String)
    }

    private val closed = AtomicBoolean(false)
    private val connected = AtomicBoolean(false)
    private val dcOpenNotified = AtomicBoolean(false)
    private val dcClosedNotified = AtomicBoolean(false)
    private val emitLock = Any()
    // Strictly disjoint leaf locks (never nested with one another, never acquired on signaling_thread):
    // - dataChannelLock serializes DataChannel send/bufferedAmount against close/dispose (R8).
    // - audioControlLock serializes ADM mute/focus against ADM release and focus abandon (R1).
    // - playoutLock serializes PeerConnection playout toggles against PeerConnection close/dispose (R1).
    private val dataChannelLock = Any()
    private val audioControlLock = Any()
    private val playoutLock = Any()

    private val packer = H264AnnexBPacker()
    @Volatile private var videoPaused = false
    private val lastEmitElapsedNs = AtomicLong(0L)
    private val lastEmitUptimeMs = AtomicLong(0L)
    private val lastTimestampNs = AtomicLong(0L)
    private val framesSubmitted = AtomicLong(0L)
    private val keyFramesSubmitted = AtomicLong(0L)
    private val lastWidth = AtomicInteger(0)
    private val lastHeight = AtomicInteger(0)

    private val fpsLock = Any()
    private val recentFrameTimesNs = ArrayDeque<Long>()

    @Volatile
    private var iceGatheringLatch = CountDownLatch(1)

    @Volatile
    private var audioDeviceModule: JavaAudioDeviceModule? = null

    @Volatile
    private var encoderFactory: PassthroughH264EncoderFactory? = null

    @Volatile
    private var factory: PeerConnectionFactory? = null

    @Volatile
    private var peerConnection: PeerConnection? = null

    @Volatile
    private var audioSource: AudioSource? = null

    @Volatile
    private var audioTrack: AudioTrack? = null

    @Volatile
    private var videoSource: VideoSource? = null

    @Volatile
    private var videoTrack: VideoTrack? = null

    @Volatile
    private var dataChannel: DataChannel? = null

    @Volatile
    private var keepaliveExecutor: ScheduledExecutorService? = null

    @Volatile
    private var audioManager: AudioManager? = null

    @Volatile
    private var audioFocusRequest: AudioFocusRequest? = null

    @Volatile
    private var voiceEnabledFlag: Boolean = false

    @Volatile
    private var micMutedFlag: Boolean = false

    @Volatile
    private var speakerMutedFlag: Boolean = true

    val isVoiceEnabled: Boolean get() = voiceEnabledFlag
    val isMicMuted: Boolean get() = micMutedFlag
    val isSpeakerMuted: Boolean get() = speakerMutedFlag

    fun createGatheredOfferSdp(
        iceGatherTimeoutMs: Long = 5_000L,
        voiceEnabled: Boolean = false,
        voicePlayback: Boolean = true,
    ): String {
        check(!closed.get()) { "SkydiveWebRtcSession is closed" }
        check(peerConnection == null) { "Offer has already been created for this session" }

        voiceEnabledFlag = voiceEnabled
        micMutedFlag = false
        speakerMutedFlag = if (voiceEnabled) !voicePlayback else true

        try {
            SilentAudioDeviceFactory.ensureWebRtcInitialized(appContext)
            if (voiceEnabled) {
                requestVoiceAudioFocus()
                check(!closed.get()) { "SkydiveWebRtcSession closed during audio focus setup" }
            }
            val adm = if (voiceEnabled) {
                SilentAudioDeviceFactory.createVoiceAudioDeviceModule(
                    appContext = appContext,
                    startMuted = false,
                    voicePlayback = voicePlayback,
                    onAudioError = { code, message ->
                        if (!closed.get()) {
                            listener.onError(code, message)
                        }
                    },
                )
            } else {
                SilentAudioDeviceFactory.createSilentAudioDeviceModule(appContext)
            }
            audioDeviceModule = adm
            check(!closed.get()) { "SkydiveWebRtcSession closed during ADM setup" }

            val encFactory = PassthroughH264EncoderFactory {
                if (!closed.get()) {
                    listener.onKeyFrameRequested()
                }
            }
            encoderFactory = encFactory

            val pcf = PeerConnectionFactory.builder()
                .setAudioDeviceModule(adm)
                .setAudioEncoderFactoryFactory(BuiltinAudioEncoderFactoryFactory())
                .setAudioDecoderFactoryFactory(BuiltinAudioDecoderFactoryFactory())
                .setVideoEncoderFactory(encFactory)
                .setVideoDecoderFactory(EmptyVideoDecoderFactory)
                .createPeerConnectionFactory()
            factory = pcf
            check(!closed.get()) { "SkydiveWebRtcSession closed during factory setup" }

            val rtcConfig = PeerConnection.RTCConfiguration(emptyList()).apply {
                sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN
                bundlePolicy = PeerConnection.BundlePolicy.MAXBUNDLE
                rtcpMuxPolicy = PeerConnection.RtcpMuxPolicy.REQUIRE
                enableCpuOveruseDetection = false
            }
            val pc = pcf.createPeerConnection(rtcConfig, pcObserver)
                ?: throw IllegalStateException("PeerConnectionFactory.createPeerConnection returned null")
            peerConnection = pc
            check(!closed.get()) { "SkydiveWebRtcSession closed during PeerConnection setup" }
            // In silent mode keep remote audio drained without opening AudioTrack; in voice mode honor voicePlayback.
            pc.setAudioPlayout(if (voiceEnabled) voicePlayback else false)

            // Strict media section order: 1. m=audio, 2. m=video, 3. m=application.
            val aSource = pcf.createAudioSource(buildAudioConstraints(voiceEnabled))
            val aTrack = pcf.createAudioTrack(AUDIO_TRACK_ID, aSource)
            audioSource = aSource
            audioTrack = aTrack
            val audioTx = pc.addTransceiver(
                aTrack,
                RtpTransceiver.RtpTransceiverInit(
                    RtpTransceiver.RtpTransceiverDirection.SEND_RECV,
                    listOf(STREAM_ID),
                ),
            )
            val audioCaps = pcf.getRtpSenderCapabilities(MediaStreamTrack.MediaType.MEDIA_TYPE_AUDIO)
            val opusCodecs = audioCaps?.codecs?.filter {
                it.mimeType.equals("audio/opus", ignoreCase = true) ||
                    it.name.equals("opus", ignoreCase = true)
            }.orEmpty()
            if (opusCodecs.isNotEmpty()) {
                audioTx?.setCodecPreferences(opusCodecs)
            }

            // alignTimestamps=false preserves our monotonic CLOCK_MONOTONIC timestamps verbatim
            // so PassthroughH264Encoder can match each VideoFrame to its queued Annex-B packet.
            val vSource = pcf.createVideoSource(/* isScreencast = */ true, /* alignTimestamps = */ false)
            val vTrack = pcf.createVideoTrack(VIDEO_TRACK_ID, vSource)
            videoSource = vSource
            videoTrack = vTrack
            pc.addTransceiver(
                vTrack,
                RtpTransceiver.RtpTransceiverInit(
                    RtpTransceiver.RtpTransceiverDirection.SEND_ONLY,
                    listOf(STREAM_ID),
                ),
            )

            val dcInit = DataChannel.Init().apply { ordered = true }
            val dc = pc.createDataChannel(DATA_CHANNEL_LABEL, dcInit)
                ?: throw IllegalStateException("createDataChannel returned null")
            dc.registerObserver(dcObserver)
            dataChannel = dc

            val offer = awaitCreateOffer(pc)
            iceGatheringLatch = CountDownLatch(1)
            check(!closed.get()) { "SkydiveWebRtcSession closed before ICE gathering" }
            awaitSetLocalDescription(pc, offer)

            if (!closed.get() && pc.iceGatheringState() != PeerConnection.IceGatheringState.COMPLETE) {
                iceGatheringLatch.await(iceGatherTimeoutMs.coerceAtLeast(100L), TimeUnit.MILLISECONDS)
            }

            val rawOffer = pc.localDescription?.description ?: offer.description
            check(!closed.get()) { "SkydiveWebRtcSession closed during ICE gathering" }
            return filterLinkLocalCandidates(rawOffer)
        } catch (t: Throwable) {
            closed.set(true)
            connected.set(false)
            iceGatheringLatch.countDown()
            disposeRemainingResources()
            throw t
        }
    }

    fun applyAnswerSdp(answerSdp: String) {
        check(!closed.get()) { "SkydiveWebRtcSession is closed" }
        val pc = peerConnection ?: throw IllegalStateException("createGatheredOfferSdp must be called first")
        if (!SkydiveHandshakeClient.hasValidH264VideoAnswer(answerSdp)) {
            throw IllegalArgumentException("Answer SDP lacks active m=video section with H264/90000")
        }
        awaitSetRemoteDescription(pc, SessionDescription(SessionDescription.Type.ANSWER, answerSdp))
    }

    fun submitH264Frame(annexB: ByteArray, isKeyFrame: Boolean, width: Int, height: Int) {
        synchronized(emitLock) {
            if (closed.get() || videoPaused) return
            val packed = packer.processFrame(annexB, isKeyFrame, width, height) ?: return
            if (connected.get()) emitPackedFrame(packed)
        }
    }

    fun setVideoPaused(paused: Boolean) = synchronized(emitLock) {
        videoPaused = paused
        if (paused) {
            packer.requireNewIdr()
            encoderFactory?.discardPendingFrames()
        }
    }

    fun sendDataChannelText(json: String): Boolean = synchronized(dataChannelLock) {
        if (closed.get()) return false
        val dc = dataChannel ?: return false
        runCatching {
            if (dc.state() != DataChannel.State.OPEN) return false
            val bytes = json.toByteArray(Charsets.UTF_8)
            dc.send(DataChannel.Buffer(ByteBuffer.wrap(bytes), false))
        }.getOrDefault(false)
    }

    fun bufferedAmount(): Long = synchronized(dataChannelLock) {
        if (closed.get()) return 0L
        val dc = dataChannel ?: return 0L
        runCatching { dc.bufferedAmount() }.getOrDefault(0L)
    }

    data class NetworkStats(
        val rttMs: Double?,
        val fractionLost: Double?,
    )

    fun collectRttMs(timeoutMs: Long = 1_000L): Double? = collectNetworkStats(timeoutMs).rttMs

    fun collectNetworkStats(timeoutMs: Long = 1_000L): NetworkStats {
        if (closed.get()) return NetworkStats(rttMs = null, fractionLost = null)
        val latch = CountDownLatch(1)
        val result = AtomicReference(NetworkStats(rttMs = null, fractionLost = null))
        val dispatched = synchronized(playoutLock) {
            if (closed.get()) return NetworkStats(rttMs = null, fractionLost = null)
            val pc = peerConnection ?: return NetworkStats(rttMs = null, fractionLost = null)
            runCatching {
                pc.getStats { report ->
                    try {
                        var rttSec: Double? = null
                        var nominatedRtt = false
                        var lossFraction: Double? = null
                        var videoLoss = false
                        for (stats in report.statsMap.values) {
                            when (stats.type) {
                                "candidate-pair" -> {
                                    val curRtt = (stats.members["currentRoundTripTime"] as? Number)?.toDouble()
                                    if (curRtt != null && curRtt.isFinite() && curRtt >= 0.0) {
                                        val state = stats.members["state"] as? String
                                        val nominated = stats.members["nominated"] as? Boolean ?: false
                                        if (state == "succeeded" || nominated) {
                                            rttSec = curRtt
                                            nominatedRtt = true
                                        } else if (!nominatedRtt && rttSec == null) {
                                            rttSec = curRtt
                                        }
                                    }
                                }
                                "remote-inbound-rtp" -> {
                                    val kind = (stats.members["kind"] as? String)
                                        ?: (stats.members["mediaType"] as? String)
                                    val rawLoss = (stats.members["fractionLost"] as? Number)?.toDouble()
                                    if (rawLoss != null && rawLoss.isFinite() && rawLoss >= 0.0) {
                                        val clamped = rawLoss.coerceIn(0.0, 1.0)
                                        if (kind.equals("video", ignoreCase = true)) {
                                            lossFraction = clamped
                                            videoLoss = true
                                        } else if (!videoLoss && lossFraction == null) {
                                            lossFraction = clamped
                                        }
                                    }
                                }
                            }
                        }
                        result.set(NetworkStats(rttMs = rttSec?.times(1000.0), fractionLost = lossFraction))
                    } finally {
                        latch.countDown()
                    }
                }
            }.isSuccess
        }
        if (!dispatched) return NetworkStats(rttMs = null, fractionLost = null)
        runCatching { latch.await(timeoutMs.coerceAtLeast(1L), TimeUnit.MILLISECONDS) }
        return result.get()
    }

    /** Same [SystemClock.uptimeMillis] clock source as [SkydiveUiAssist]'s pending action timestamp. */
    internal fun sentFrameSince(uptimeMs: Long): Boolean = lastEmitUptimeMs.get() >= uptimeMs

    fun frameStats(): FrameStats {
        val now = System.nanoTime()
        val fps = synchronized(fpsLock) {
            pruneFpsWindow(now)
            recentFrameTimesNs.size.toDouble()
        }
        return FrameStats(
            framesSubmitted = framesSubmitted.get(),
            keyFramesSubmitted = keyFramesSubmitted.get(),
            width = lastWidth.get(),
            height = lastHeight.get(),
            recentFps = fps,
        )
    }

    /**
     * Toggles microphone mute without disabling the audio track so Skydive continues receiving
     * its required 20ms Opus silence keepalive frames.
     */
    fun setMicMuted(muted: Boolean): Boolean = synchronized(audioControlLock) {
        if (closed.get() || !voiceEnabledFlag) return false
        val adm = audioDeviceModule ?: return false
        val ok = runCatching { adm.setMicrophoneMute(muted) }.isSuccess
        if (ok) micMutedFlag = muted
        ok
    }

    /**
     * Toggles remote model voice playout (speaker mute + PeerConnection audio playout).
     */
    fun setSpeakerMuted(muted: Boolean): Boolean {
        var hasTarget = false
        val admOk = synchronized(audioControlLock) {
            if (closed.get() || !voiceEnabledFlag) return false
            val adm = audioDeviceModule
            if (adm != null) {
                hasTarget = true
                runCatching { adm.setSpeakerMute(muted) }.isSuccess
            } else {
                true
            }
        }
        val pcOk = synchronized(playoutLock) {
            if (closed.get() || !voiceEnabledFlag) return false
            val pc = peerConnection
            if (pc != null) {
                hasTarget = true
                runCatching { pc.setAudioPlayout(!muted) }.isSuccess
            } else {
                true
            }
        }
        if (!hasTarget) return false
        if (admOk && pcOk) speakerMutedFlag = muted
        return admOk && pcOk
    }

    /**
     * Flushes stale remote voice playout buffers on server/user `audio_clear` while preserving
     * the user's current speaker-mute setting. Must never be called synchronously on signaling_thread.
     */
    fun clearAudioPlayout(): Boolean = synchronized(playoutLock) {
        if (closed.get() || !voiceEnabledFlag) return false
        val pc = peerConnection ?: return false
        val offOk = runCatching { pc.setAudioPlayout(false) }.isSuccess
        val onOk = if (speakerMutedFlag) true else runCatching { pc.setAudioPlayout(true) }.isSuccess
        offOk && onOk
    }

    private fun requestVoiceAudioFocus() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        synchronized(audioControlLock) {
            if (closed.get()) return
            val am = appContext.getSystemService(AudioManager::class.java) ?: return
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ASSISTANT)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build(),
                )
                .setOnAudioFocusChangeListener { /* Keep live Skydive session alive across transient prompts. */ }
                .build()
            val granted = runCatching { am.requestAudioFocus(request) }.getOrNull() ==
                AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            if (granted && !closed.get()) {
                audioManager = am
                audioFocusRequest = request
            } else {
                runCatching { am.abandonAudioFocusRequest(request) }
            }
        }
    }

    fun close() {
        closed.set(true)
        connected.set(false)
        iceGatheringLatch.countDown()
        disposeRemainingResources()
    }

    /**
     * Idempotently detaches and releases all native handles and audio focus. Safe to call even if
     * a concurrent close() raced with createGatheredOfferSdp() allocating late resources.
     */
    private fun disposeRemainingResources() {
        var keepaliveToStop: ScheduledExecutorService? = null
        var dcToClose: DataChannel? = null
        var pcToClose: PeerConnection? = null
        var vTrack: VideoTrack? = null
        var vSource: VideoSource? = null
        var aTrack: AudioTrack? = null
        var aSource: AudioSource? = null
        var encFactory: PassthroughH264EncoderFactory? = null
        var adm: JavaAudioDeviceModule? = null
        var pcFactory: PeerConnectionFactory? = null

        synchronized(emitLock) {
            keepaliveToStop = keepaliveExecutor
            keepaliveExecutor = null

            dcToClose = dataChannel
            dataChannel = null

            pcToClose = peerConnection
            peerConnection = null

            vTrack = videoTrack
            videoTrack = null

            vSource = videoSource
            videoSource = null

            aTrack = audioTrack
            audioTrack = null

            aSource = audioSource
            audioSource = null

            encFactory = encoderFactory
            encoderFactory = null

            adm = audioDeviceModule
            audioDeviceModule = null

            pcFactory = factory
            factory = null

            packer.reset()
        }

        // Dispose native libwebrtc objects with strictly disjoint leaf locks so signaling_thread
        // callbacks cannot ABBA-deadlock with teardown while send/bufferedAmount/mute/playout calls
        // remain race-free against native disposal.
        runCatching { keepaliveToStop?.shutdownNow() }

        // 1. Detach DC observer outside every lock so signaling_thread drains freely.
        dcToClose?.let { dc ->
            runCatching { dc.unregisterObserver() }
        }
        // 2. Serialize DC close/dispose against sendDataChannelText/bufferedAmount.
        synchronized(dataChannelLock) {
            dcToClose?.let { dc ->
                runCatching { dc.close() }
                runCatching { dc.dispose() }
            }
        }
        // 3. Serialize PeerConnection close/dispose against playout toggles (never nested with audioControlLock).
        synchronized(playoutLock) {
            pcToClose?.let { pc ->
                runCatching { pc.close() }
                runCatching { pc.dispose() }
            }
        }
        // 4. Dispose tracks, sources, and encoder factory outside locks.
        vTrack?.let { runCatching { it.dispose() } }
        vSource?.let { runCatching { it.dispose() } }
        aTrack?.let { runCatching { it.dispose() } }
        aSource?.let { runCatching { it.dispose() } }
        encFactory?.let { runCatching { it.releaseResources() } }

        // 5. Serialize ADM release and audio focus teardown against mic/speaker ADM mute calls.
        synchronized(audioControlLock) {
            adm?.let { runCatching { it.release() } }
            val focusToAbandon = audioFocusRequest
            val amToAbandon = audioManager
            audioFocusRequest = null
            audioManager = null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && focusToAbandon != null) {
                runCatching { amToAbandon?.abandonAudioFocusRequest(focusToAbandon) }
            }
        }
        pcFactory?.let { runCatching { it.dispose() } }
    }

    private fun emitPackedFrame(packed: PackedFrame) {
        synchronized(emitLock) {
            if (closed.get() || !connected.get()) return
            val observer = videoSource?.capturerObserver ?: return
            val encFactory = encoderFactory ?: return
            val tsNs = nextMonotonicTimestampNs()
            encFactory.enqueueAndTrigger(packed, tsNs, observer)
            listener.onVideoFrame(packed)
            val now = System.nanoTime()
            lastEmitElapsedNs.set(now)
            lastEmitUptimeMs.set(SystemClock.uptimeMillis())
            framesSubmitted.incrementAndGet()
            if (packed.isKeyFrame) {
                keyFramesSubmitted.incrementAndGet()
            }
            lastWidth.set(packed.width)
            lastHeight.set(packed.height)
            synchronized(fpsLock) {
                recentFrameTimesNs.addLast(now)
                pruneFpsWindow(now)
            }
        }
    }

    private fun nextMonotonicTimestampNs(): Long {
        while (true) {
            val prev = lastTimestampNs.get()
            val candidate = maxOf(System.nanoTime(), prev + 1_000_000L)
            if (lastTimestampNs.compareAndSet(prev, candidate)) return candidate
        }
    }

    private fun pruneFpsWindow(nowNs: Long) {
        val cutoff = nowNs - FPS_WINDOW_NS
        while (recentFrameTimesNs.isNotEmpty() && recentFrameTimesNs.first() < cutoff) {
            recentFrameTimesNs.removeFirst()
        }
    }

    private fun onTransportConnected() {
        if (closed.get()) return
        synchronized(emitLock) {
            if (closed.get() || connected.get()) return
            // Deltas produced before the connection opened may have missing references.
            packer.requireNewIdr()
            connected.set(true)
        }
        startKeepalive()
        if (!videoPaused) listener.onKeyFrameRequested()
    }

    private fun startKeepalive() {
        synchronized(emitLock) {
            if (closed.get() || keepaliveExecutor != null) return
            val exec = Executors.newSingleThreadScheduledExecutor { r ->
                Thread(r, "skydive-idr-keepalive").apply { isDaemon = true }
            }
            keepaliveExecutor = exec
            exec.scheduleAtFixedRate(
                {
                    if (closed.get() || !connected.get()) return@scheduleAtFixedRate
                    // MediaCodec already repeats static frames. Never stamp an old frame as new.
                    if (!videoPaused && System.nanoTime() - lastEmitElapsedNs.get() >= KEEPALIVE_INTERVAL_NS) {
                        listener.onKeepaliveKeyFrameRequested()
                    }
                },
                KEEPALIVE_POLL_MS,
                KEEPALIVE_POLL_MS,
                TimeUnit.MILLISECONDS,
            )
        }
    }

    private fun stopKeepalive() {
        val exec = synchronized(emitLock) {
            val current = keepaliveExecutor
            keepaliveExecutor = null
            current
        }
        exec?.shutdownNow()
    }

    private fun awaitCreateOffer(pc: PeerConnection): SessionDescription {
        val latch = CountDownLatch(1)
        val descRef = AtomicReference<SessionDescription?>(null)
        val errRef = AtomicReference<String?>(null)
        pc.createOffer(
            object : SdpObserver {
                override fun onCreateSuccess(sdp: SessionDescription) {
                    descRef.set(sdp)
                    latch.countDown()
                }

                override fun onCreateFailure(error: String?) {
                    errRef.set(error ?: "createOffer failed")
                    latch.countDown()
                }

                override fun onSetSuccess() = Unit
                override fun onSetFailure(error: String?) = Unit
            },
            MediaConstraints(),
        )
        if (!latch.await(SDP_OP_TIMEOUT_MS, TimeUnit.MILLISECONDS)) {
            throw IllegalStateException("createOffer timed out")
        }
        errRef.get()?.let { throw IllegalStateException("createOffer failed: $it") }
        return descRef.get() ?: throw IllegalStateException("createOffer returned null SDP")
    }

    private fun awaitSetLocalDescription(pc: PeerConnection, sdp: SessionDescription) {
        val latch = CountDownLatch(1)
        val errRef = AtomicReference<String?>(null)
        pc.setLocalDescription(
            object : SdpObserver {
                override fun onCreateSuccess(desc: SessionDescription?) = Unit
                override fun onCreateFailure(error: String?) = Unit
                override fun onSetSuccess() = latch.countDown()
                override fun onSetFailure(error: String?) {
                    errRef.set(error ?: "setLocalDescription failed")
                    latch.countDown()
                }
            },
            sdp,
        )
        if (!latch.await(SDP_OP_TIMEOUT_MS, TimeUnit.MILLISECONDS)) {
            throw IllegalStateException("setLocalDescription timed out")
        }
        errRef.get()?.let { throw IllegalStateException("setLocalDescription failed: $it") }
    }

    private fun awaitSetRemoteDescription(pc: PeerConnection, sdp: SessionDescription) {
        val latch = CountDownLatch(1)
        val errRef = AtomicReference<String?>(null)
        pc.setRemoteDescription(
            object : SdpObserver {
                override fun onCreateSuccess(desc: SessionDescription?) = Unit
                override fun onCreateFailure(error: String?) = Unit
                override fun onSetSuccess() = latch.countDown()
                override fun onSetFailure(error: String?) {
                    errRef.set(error ?: "setRemoteDescription failed")
                    latch.countDown()
                }
            },
            sdp,
        )
        if (!latch.await(SDP_OP_TIMEOUT_MS, TimeUnit.MILLISECONDS)) {
            throw IllegalStateException("setRemoteDescription timed out")
        }
        errRef.get()?.let { throw IllegalStateException("setRemoteDescription failed: $it") }
    }

    private val pcObserver = object : PeerConnection.Observer {
        override fun onSignalingChange(newState: PeerConnection.SignalingState?) = Unit
        override fun onIceConnectionChange(newState: PeerConnection.IceConnectionState?) = Unit
        override fun onIceConnectionReceivingChange(receiving: Boolean) = Unit
        override fun onIceCandidate(candidate: IceCandidate?) = Unit
        override fun onIceCandidatesRemoved(candidates: Array<out IceCandidate>?) = Unit
        override fun onAddStream(stream: MediaStream?) = Unit
        override fun onRemoveStream(stream: MediaStream?) = Unit
        override fun onDataChannel(dc: DataChannel?) = Unit
        override fun onRenegotiationNeeded() = Unit
        override fun onAddTrack(receiver: RtpReceiver?, streams: Array<out MediaStream>?) = Unit

        override fun onIceGatheringChange(newState: PeerConnection.IceGatheringState?) {
            if (newState == PeerConnection.IceGatheringState.COMPLETE) {
                iceGatheringLatch.countDown()
            }
        }

        override fun onConnectionChange(newState: PeerConnection.PeerConnectionState?) {
            if (newState == null || closed.get()) return
            when (newState) {
                PeerConnection.PeerConnectionState.CONNECTED -> onTransportConnected()
                PeerConnection.PeerConnectionState.DISCONNECTED,
                PeerConnection.PeerConnectionState.FAILED,
                PeerConnection.PeerConnectionState.CLOSED,
                -> {
                    connected.set(false)
                    stopKeepalive()
                }
                else -> Unit
            }
            listener.onConnectionState(newState.name.lowercase(Locale.ROOT))
            if (newState == PeerConnection.PeerConnectionState.FAILED) {
                listener.onError("webrtc_failed", "PeerConnection entered failed state")
            }
        }
    }

    private val dcObserver = object : DataChannel.Observer {
        override fun onBufferedAmountChange(previousAmount: Long) = Unit

        override fun onStateChange() {
            if (closed.get()) return
            val state = runCatching { dataChannel?.state() }.getOrNull() ?: return
            when (state) {
                DataChannel.State.OPEN -> {
                    onTransportConnected()
                    if (dcOpenNotified.compareAndSet(false, true)) {
                        listener.onDataChannelOpen()
                    }
                }
                DataChannel.State.CLOSED -> {
                    if (dcClosedNotified.compareAndSet(false, true)) {
                        listener.onDataChannelClosed()
                    }
                }
                else -> Unit
            }
        }

        override fun onMessage(buffer: DataChannel.Buffer) {
            if (closed.get()) return
            val data = buffer.data
            val bytes = ByteArray(data.remaining())
            data.get(bytes)
            listener.onDataChannelMessage(String(bytes, Charsets.UTF_8))
        }
    }

    private object EmptyVideoDecoderFactory : VideoDecoderFactory {
        override fun createDecoder(info: VideoCodecInfo): VideoDecoder? = null
        override fun getSupportedCodecs(): Array<VideoCodecInfo> = emptyArray()
    }

    internal companion object {
        private const val AUDIO_TRACK_ID = "audio0"
        private const val VIDEO_TRACK_ID = "video0"
        private const val STREAM_ID = "stream0"
        private const val DATA_CHANNEL_LABEL = "skydive_v1"
        private const val SDP_OP_TIMEOUT_MS = 10_000L
        private const val KEEPALIVE_INTERVAL_NS = 1_200_000_000L
        private const val KEEPALIVE_POLL_MS = 200L
        private const val FPS_WINDOW_NS = 1_000_000_000L
        private val LINK_LOCAL_IPV6_REGEX = Regex("(?i)(?:^|\\s)fe[89ab][0-9a-f]:")

        internal fun buildAudioConstraints(voiceEnabled: Boolean): MediaConstraints {
            val constraints = MediaConstraints()
            if (voiceEnabled) {
                constraints.mandatory.add(MediaConstraints.KeyValuePair("googEchoCancellation", "true"))
                constraints.mandatory.add(MediaConstraints.KeyValuePair("googNoiseSuppression", "true"))
                constraints.mandatory.add(MediaConstraints.KeyValuePair("googAutoGainControl", "true"))
                constraints.mandatory.add(MediaConstraints.KeyValuePair("googHighpassFilter", "true"))
            }
            return constraints
        }

        internal fun filterLinkLocalCandidates(sdp: String): String {
            val filtered = sdp.lineSequence()
                .map { it.trimEnd('\r') }
                .filter { line ->
                    !(line.startsWith("a=candidate:", ignoreCase = true) &&
                        LINK_LOCAL_IPV6_REGEX.containsMatchIn(line))
                }
                .toList()
            val trimmed = if (filtered.isNotEmpty() && filtered.last().isEmpty()) {
                filtered.dropLast(1)
            } else {
                filtered
            }
            return trimmed.joinToString("\r\n", postfix = "\r\n")
        }
    }
}
