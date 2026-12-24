package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.view.Surface
import io.flutter.view.TextureRegistry
import java.util.concurrent.ConcurrentLinkedQueue

/** The virtual display has a fixed size. Only the platform thread owns its Flutter texture. */
internal class SkydivePreview(
    private val textures: TextureRegistry,
    private val width: Int,
    private val height: Int,
    private val host: SkydiveOverlayHost?,
    private val onStop: () -> Unit,
) {
    private val main = Handler(Looper.getMainLooper())
    private var producer: TextureRegistry.SurfaceProducer? = null
    @Volatile private var window: SkydivePreviewWindow? = null
    val floating: Boolean get() = window != null
    @Volatile private var decoder: SkydivePreviewDecoder? = null
    @Volatile var failed = false
        private set

    val textureId: Long? get() = decoder?.let { if (it.rendered) it.textureId else null }

    fun submit(frame: PackedFrame) {
        decoder?.submit(frame)
    }

    fun update(app: String?, steps: Int) {
        if (floating) main.post { window?.update(app, steps) }
    }

    fun setStreaming(streaming: Boolean) {
        main.post {
            if (!streaming) {
                release()
                failed = false
            } else if (!floating && producer == null && !failed) {
                if (!showWindow()) showInApp()
            }
        }
    }

    private fun showWindow(): Boolean {
        if (host == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false
        for (target in host.resolveTargets()) {
            val candidate = runCatching {
                SkydivePreviewWindow(target, width, height, onStop) { surface ->
                    if (surface == null) unbind() else bind(surface, null)
                }
            }.getOrNull() ?: continue
            if (runCatching { candidate.show() }.getOrDefault(false)) {
                window = candidate
                return true
            }
            candidate.close()
        }
        return false
    }

    private fun showInApp() {
        try {
            val output = textures.createSurfaceProducer()
            producer = output
            output.setSize(width, height)
            output.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                override fun onSurfaceAvailable() {
                    if (producer === output) bind(output.surface, output.id())
                }

                override fun onSurfaceCleanup() {
                    if (producer === output) unbind()
                }
            })
            bind(output.surface, output.id())
        } catch (_: Exception) {
            fail()
        }
    }

    private fun bind(surface: Surface, id: Long?) {
        if (decoder != null) return
        try {
            decoder = SkydivePreviewDecoder(id, surface, width, height) { source ->
                main.post { if (decoder === source) fail() }
            }
        } catch (_: Exception) {
            fail()
        }
    }

    private fun fail() {
        val fallback = floating
        release()
        if (fallback) showInApp() else failed = true
    }

    private fun unbind() {
        decoder?.close()
        decoder = null
    }

    private fun release() {
        window?.close()
        window = null
        unbind()
        val old = producer
        producer = null
        old?.release()
    }
}

/** Only accept frames for buffers the codec has already offered. Never stall WebRTC or
 * queue a backlog. After a drop only an IDR with in-band SPS/PPS can restart decoding. */
internal class SkydivePreviewDecoder(
    val textureId: Long?,
    surface: Surface,
    width: Int,
    height: Int,
    private val onFailure: (SkydivePreviewDecoder) -> Unit,
) : MediaCodec.Callback() {
    private val thread = HandlerThread("dsh-skydive-preview").apply { start() }
    private val worker = Handler(thread.looper)
    private val inputs = ConcurrentLinkedQueue<Int>()
    private var codec: MediaCodec? = null
    private var needsKey = true
    @Volatile var rendered = false
        private set

    init {
        worker.post {
            try {
                val decoder = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
                codec = decoder
                decoder.setCallback(this, worker)
                decoder.configure(MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height), surface, null, 0)
                decoder.start()
            } catch (_: Exception) {
                onFailure(this)
            }
        }
    }

    override fun onInputBufferAvailable(codec: MediaCodec, index: Int) {
        inputs.offer(index)
    }

    @Synchronized
    fun submit(frame: PackedFrame) {
        if (needsKey && !frame.isKeyFrame) return
        val index = inputs.poll()
        needsKey = index == null
        if (index == null) return
        worker.post {
            val decoder = codec ?: return@post
            try {
                decoder.getInputBuffer(index)!!.put(frame.bytes)
                decoder.queueInputBuffer(index, 0, frame.bytes.size, System.nanoTime() / 1000L, 0)
            } catch (_: Exception) {
                onFailure(this)
            }
        }
    }

    override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
        if (codec !== this.codec) return
        try {
            codec.releaseOutputBuffer(index, true)
            rendered = true
        } catch (_: Exception) {
            onFailure(this)
        }
    }

    override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) = Unit
    override fun onError(codec: MediaCodec, e: MediaCodec.CodecException) = onFailure(this)

    fun close() {
        worker.post {
            runCatching { codec?.release() }
            codec = null
            thread.quit()
        }
    }
}
