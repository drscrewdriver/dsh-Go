package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaRecorder
import org.webrtc.ContextUtils
import org.webrtc.PeerConnectionFactory
import org.webrtc.audio.JavaAudioDeviceModule
import java.nio.ByteBuffer
import java.util.concurrent.locks.LockSupport

/**
 * Safely initializes libwebrtc without clobbering flutter_webrtc's global LogSink, and creates
 * either:
 * - a silent 48kHz AudioDeviceModule (default / POC 1 probe: never opens AudioRecord, zero
 *   RECORD_AUDIO permission, never touches Bluetooth SCO or audio focus), or
 * - a full-duplex 48kHz voice AudioDeviceModule (live voice control: VOICE_COMMUNICATION input
 *   with hardware AEC/NS when available, and USAGE_MEDIA + CONTENT_TYPE_SPEECH output so remote
 *   audio routes cleanly to loudspeaker/Bluetooth media without MODIFY_AUDIO_SETTINGS).
 */
object SilentAudioDeviceFactory {
    private const val SAMPLE_RATE_HZ = 48_000
    private const val FRAME_INTERVAL_NS = 10_000_000L // WebRtcAudioRecord pumps 10ms chunks -> 20ms Opus frames.
    private const val MAX_DRIFT_NS = 100_000_000L

    @Synchronized
    @Suppress("DEPRECATION") // ContextUtils.getApplicationContext() is the only way to detect prior flutter_webrtc init.
    fun ensureWebRtcInitialized(appContext: Context) {
        if (ContextUtils.getApplicationContext() != null) return
        val options = PeerConnectionFactory.InitializationOptions
            .builder(appContext.applicationContext)
            .createInitializationOptions()
        PeerConnectionFactory.initialize(options)
    }

    fun createSilentAudioDeviceModule(appContext: Context): JavaAudioDeviceModule {
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
        val adm = JavaAudioDeviceModule.builder(appContext.applicationContext)
            .setSampleRate(SAMPLE_RATE_HZ)
            .setUseHardwareAcousticEchoCanceler(false)
            .setUseHardwareNoiseSuppressor(false)
            .setEnableVolumeLogger(false)
            .setAudioAttributes(attributes)
            .setAudioBufferCallback(SilentPacingAudioBufferCallback())
            .createAudioDeviceModule()
        // Skip android.media.AudioRecord entirely; WebRtcAudioRecord fills emptyBytes and relies on
        // SilentPacingAudioBufferCallback to pace 10ms ticks into Opus 48000/2 silence packets.
        adm.setAudioRecordEnabled(false)
        adm.setSpeakerMute(true)
        return adm
    }

    fun createVoiceAudioDeviceModule(
        appContext: Context,
        startMuted: Boolean = false,
        voicePlayback: Boolean = true,
        onAudioError: (code: String, message: String) -> Unit = { _, _ -> },
    ): JavaAudioDeviceModule {
        // Manifest removes MODIFY_AUDIO_SETTINGS, so USAGE_MEDIA + CONTENT_TYPE_SPEECH ensures
        // remote model speech plays out of loudspeaker / Bluetooth media rather than earpiece.
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
        val aecSupported = runCatching { JavaAudioDeviceModule.isBuiltInAcousticEchoCancelerSupported() }.getOrDefault(false)
        val nsSupported = runCatching { JavaAudioDeviceModule.isBuiltInNoiseSuppressorSupported() }.getOrDefault(false)

        val recordErrorCallback = object : JavaAudioDeviceModule.AudioRecordErrorCallback {
            override fun onWebRtcAudioRecordInitError(errorMessage: String?) {
                onAudioError("audio_record_init_error", errorMessage ?: "AudioRecord init failed")
            }

            override fun onWebRtcAudioRecordStartError(
                errorCode: JavaAudioDeviceModule.AudioRecordStartErrorCode?,
                errorMessage: String?,
            ) {
                onAudioError(
                    "audio_record_start_error",
                    errorMessage ?: "AudioRecord start failed (${errorCode?.name ?: "unknown"})",
                )
            }

            override fun onWebRtcAudioRecordError(errorMessage: String?) {
                onAudioError("audio_record_error", errorMessage ?: "AudioRecord runtime error")
            }
        }
        val trackErrorCallback = object : JavaAudioDeviceModule.AudioTrackErrorCallback {
            override fun onWebRtcAudioTrackInitError(errorMessage: String?) {
                onAudioError("audio_track_init_error", errorMessage ?: "AudioTrack init failed")
            }

            override fun onWebRtcAudioTrackStartError(
                errorCode: JavaAudioDeviceModule.AudioTrackStartErrorCode?,
                errorMessage: String?,
            ) {
                onAudioError(
                    "audio_track_start_error",
                    errorMessage ?: "AudioTrack start failed (${errorCode?.name ?: "unknown"})",
                )
            }

            override fun onWebRtcAudioTrackError(errorMessage: String?) {
                onAudioError("audio_track_error", errorMessage ?: "AudioTrack runtime error")
            }
        }

        val adm = JavaAudioDeviceModule.builder(appContext.applicationContext)
            .setSampleRate(SAMPLE_RATE_HZ)
            .setAudioSource(MediaRecorder.AudioSource.VOICE_COMMUNICATION)
            .setUseHardwareAcousticEchoCanceler(aecSupported)
            .setUseHardwareNoiseSuppressor(nsSupported)
            .setEnableVolumeLogger(false)
            .setAudioAttributes(attributes)
            .setAudioRecordErrorCallback(recordErrorCallback)
            .setAudioTrackErrorCallback(trackErrorCallback)
            .createAudioDeviceModule()

        // Keep real AudioRecord active so mic input flows (and mute still sends 20ms silence keepalive).
        adm.setMicrophoneMute(startMuted)
        adm.setSpeakerMute(!voicePlayback)
        return adm
    }

    private class SilentPacingAudioBufferCallback : JavaAudioDeviceModule.AudioBufferCallback {
        private var nextTickNs: Long = 0L

        override fun onBuffer(
            buffer: ByteBuffer,
            audioFormat: Int,
            channelCount: Int,
            sampleRate: Int,
            samplesRead: Int,
            captureTimeNs: Long,
        ): Long {
            val now = System.nanoTime()
            if (nextTickNs == 0L || now - nextTickNs > MAX_DRIFT_NS) {
                nextTickNs = now + FRAME_INTERVAL_NS
            } else {
                nextTickNs += FRAME_INTERVAL_NS
            }
            val remaining = nextTickNs - now
            if (remaining > 0L) {
                LockSupport.parkNanos(remaining)
            }
            return System.nanoTime()
        }
    }
}
