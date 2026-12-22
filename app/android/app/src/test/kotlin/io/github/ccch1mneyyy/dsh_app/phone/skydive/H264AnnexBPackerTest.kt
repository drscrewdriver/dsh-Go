package io.github.ccch1mneyyy.dsh_app.phone.skydive

import org.junit.Assert.*
import org.junit.Test

class H264AnnexBPackerTest {
    private val sc4 = byteArrayOf(0, 0, 0, 1)
    private val sc3 = byteArrayOf(0, 0, 1)
    private val sps = byteArrayOf(0x67, 0x42, 0xE0.toByte(), 0x1F)
    private val pps = byteArrayOf(0x68, 0xCE.toByte(), 0x3C, 0x80.toByte())
    private val sei = byteArrayOf(0x06, 0x05, 0x01, 0xAA.toByte())
    private val idr = byteArrayOf(0x65, 0x88.toByte(), 0x84.toByte(), 0x21)
    private val pSlice = byteArrayOf(0x41, 0x9A.toByte(), 0x22, 0x33)

    private fun concat(vararg chunks: ByteArray): ByteArray {
        val total = chunks.sumOf { it.size }
        val out = ByteArray(total)
        var pos = 0
        for (c in chunks) {
            c.copyInto(out, pos)
            pos += c.size
        }
        return out
    }

    @Test fun dropsPreIdrDeltaAndPrependsCachedSpsPpsToIdr() {
        val packer = H264AnnexBPacker()

        // Non-IDR before any IDR must be dropped.
        assertNull(packer.processFrame(concat(sc4, pSlice), isKeyFrameHint = false, width = 480, height = 1056))
        assertNull(packer.lastIdrFrame())

        // IDR without SPS/PPS seen yet must also be dropped.
        assertNull(packer.processFrame(concat(sc4, idr), isKeyFrameHint = true, width = 480, height = 1056))

        // Codec config packet (3-byte start codes) caches SPS + PPS and returns null.
        assertNull(packer.processFrame(concat(sc3, sps, sc3, pps), isKeyFrameHint = false, width = 480, height = 1056))

        // Still drops P-frame until first IDR arrives.
        assertNull(packer.processFrame(concat(sc3, pSlice), isKeyFrameHint = false, width = 480, height = 1056))

        // IDR with 3-byte start code gets normalized 4-byte SPS + PPS + IDR.
        val packedIdr = packer.processFrame(concat(sc3, idr), isKeyFrameHint = true, width = 480, height = 1056)
        assertNotNull(packedIdr)
        assertTrue(packedIdr!!.isKeyFrame)
        assertEquals(480, packedIdr.width)
        assertEquals(1056, packedIdr.height)
        assertArrayEquals(concat(sc4, sps, sc4, pps, sc4, idr), packedIdr.bytes)
        assertEquals(packedIdr, packer.lastIdrFrame())

        // Subsequent P-frame passes through with normalized 4-byte start code; lastIdr remains unchanged.
        val packedP = packer.processFrame(concat(sc3, pSlice), isKeyFrameHint = false, width = 480, height = 1056)
        assertNotNull(packedP)
        assertFalse(packedP!!.isKeyFrame)
        assertArrayEquals(concat(sc4, pSlice), packedP.bytes)
        assertEquals(packedIdr, packer.lastIdrFrame())
    }

    @Test fun doesNotDuplicateInlineSpsPpsOnIdrAndPreservesSei() {
        val packer = H264AnnexBPacker()

        // Simulates KEY_PREPEND_HEADER_TO_SYNC_FRAMES=1 where encoder already puts SPS+PPS before SEI+IDR.
        val inlineFrame = concat(sc4, sps, sc4, pps, sc4, sei, sc4, idr)
        val first = packer.processFrame(inlineFrame, isKeyFrameHint = true, width = 480, height = 1056)
        assertNotNull(first)
        assertArrayEquals(concat(sc4, sps, sc4, pps, sc4, sei, sc4, idr), first!!.bytes)

        // Second inline IDR must still contain SPS and PPS exactly once.
        val second = packer.processFrame(inlineFrame, isKeyFrameHint = true, width = 480, height = 1056)
        assertNotNull(second)
        assertArrayEquals(concat(sc4, sps, sc4, pps, sc4, sei, sc4, idr), second!!.bytes)
    }

    @Test fun normalDeltaReusesCaptureBufferAndResumeRequiresFreshIdr() {
        val packer = H264AnnexBPacker()
        packer.processFrame(concat(sc4, sps, sc4, pps, sc4, idr), true, 480, 1056)
        val delta = concat(sc4, sei, sc4, pSlice)
        assertSame(delta, packer.processFrame(delta, false, 480, 1056)!!.bytes)
        assertArrayEquals(delta, packer.processFrame(concat(sc3, sei, sc4, pSlice), false, 480, 1056)!!.bytes)
        packer.requireNewIdr()
        assertNull(packer.lastIdrFrame())
        assertNull(packer.processFrame(delta, false, 480, 1056))
        assertArrayEquals(concat(sc4, sps, sc4, pps, sc4, idr),
            packer.processFrame(concat(sc4, idr), true, 480, 1056)!!.bytes)
    }

    @Test fun resolutionChangeResetsCacheAndWaitsForNewIdr() {
        val packer = H264AnnexBPacker()
        val idrPortrait = packer.processFrame(
            concat(sc4, sps, sc4, pps, sc4, idr),
            isKeyFrameHint = true,
            width = 480,
            height = 1056,
        )
        assertNotNull(idrPortrait)

        // Landscape rotation: old SPS/PPS & lastIdr are cleared; P-frame is dropped.
        assertNull(packer.processFrame(concat(sc4, pSlice), isKeyFrameHint = false, width = 1056, height = 480))
        assertNull(packer.lastIdrFrame())

        val newSps = byteArrayOf(0x67, 0x42, 0xE0.toByte(), 0x20)
        val newPps = byteArrayOf(0x68, 0xCE.toByte(), 0x3C, 0x81.toByte())
        assertNull(packer.processFrame(concat(sc4, newSps, sc4, newPps), isKeyFrameHint = false, width = 1056, height = 480))

        val idrLandscape = packer.processFrame(concat(sc4, idr), isKeyFrameHint = true, width = 1056, height = 480)
        assertNotNull(idrLandscape)
        assertEquals(1056, idrLandscape!!.width)
        assertEquals(480, idrLandscape.height)
        assertArrayEquals(concat(sc4, newSps, sc4, newPps, sc4, idr), idrLandscape.bytes)

        packer.reset()
        assertNull(packer.lastIdrFrame())
        assertNull(packer.processFrame(concat(sc4, pSlice), isKeyFrameHint = false, width = 1056, height = 480))
    }

    @Test fun passthroughFactoryAdvertisesOnlyBaselineH264WithScalingOff() {
        val factory = PassthroughH264EncoderFactory {}
        val codecs = factory.supportedCodecs
        assertEquals(1, codecs.size)
        assertEquals("H264", codecs[0].name)
        assertEquals("42e01f", codecs[0].params["profile-level-id"])
        assertEquals("1", codecs[0].params["packetization-mode"])
        assertEquals("1", codecs[0].params["level-asymmetry-allowed"])

        assertNull(factory.createEncoder(org.webrtc.VideoCodecInfo("VP8", emptyMap(), emptyList())))
        val encoder = factory.createEncoder(codecs[0])
        assertNotNull(encoder)
        assertEquals(org.webrtc.VideoEncoder.ScalingSettings.OFF, encoder!!.scalingSettings)
        assertEquals("SkydivePassthroughH264", encoder.implementationName)
    }

    @Test fun pollMatchingFrameDropsFrameDropperSkippedPacketsAndAlignsTimestamps() {
        val factory = PassthroughH264EncoderFactory {}
        val idr1 = PackedFrame(concat(sc4, sps, sc4, pps, sc4, idr), isKeyFrame = true, width = 480, height = 1056)
        val p2 = PackedFrame(concat(sc4, pSlice, byteArrayOf(2)), isKeyFrame = false, width = 480, height = 1056)
        val p3 = PackedFrame(concat(sc4, pSlice, byteArrayOf(3)), isKeyFrame = false, width = 480, height = 1056)
        val p4 = PackedFrame(concat(sc4, pSlice, byteArrayOf(4)), isKeyFrame = false, width = 480, height = 1056)

        factory.enqueueFrame(idr1, 10_000_000L) // 10_000 us
        factory.enqueueFrame(p2, 20_000_000L)   // 20_000 us (dropped by FrameDropper)
        factory.enqueueFrame(p3, 30_000_000L)   // 30_000 us (dropped by FrameDropper)
        factory.enqueueFrame(p4, 40_000_000L)   // 40_000 us

        // Frame 1 encoded normally (sub-microsecond rounding tolerated via / 1000L).
        assertEquals(idr1, factory.pollMatchingFrame(10_000_500L, keyFrameRequested = false))

        // FrameDropper skipped 20ms and 30ms trigger frames; encode() receives 40ms directly.
        assertEquals(p4, factory.pollMatchingFrame(40_000_000L, keyFrameRequested = false))

        // Queue is now empty; stale or missing frame yields null (NO_OUTPUT).
        assertNull(factory.pollMatchingFrame(50_000_000L, keyFrameRequested = false))

        // If an older trigger frame arrives after its packet was evicted, do NOT consume newer packet.
        factory.enqueueFrame(p4, 80_000_000L)
        assertNull(factory.pollMatchingFrame(70_000_000L, keyFrameRequested = false))
        assertEquals(p4, factory.pollMatchingFrame(80_000_000L, keyFrameRequested = false))
    }

    @Test fun keyRequestPrefersQueuedIdrAndNeverReplaysAnAlreadyPresentedScreen() {
        val factory = PassthroughH264EncoderFactory {}
        val idr1 = PackedFrame(concat(sc4, sps, sc4, pps, sc4, idr, byteArrayOf(1)), isKeyFrame = true, width = 480, height = 1056)
        val p2 = PackedFrame(concat(sc4, pSlice, byteArrayOf(2)), isKeyFrame = false, width = 480, height = 1056)
        val idr3 = PackedFrame(concat(sc4, sps, sc4, pps, sc4, idr, byteArrayOf(3)), isKeyFrame = true, width = 480, height = 1056)
        val p4 = PackedFrame(concat(sc4, pSlice, byteArrayOf(4)), isKeyFrame = false, width = 480, height = 1056)

        // PLI arrives with both P-frame and a newer IDR queued: consumes up through latest IDR.
        factory.enqueueFrame(idr1, 10_000_000L)
        assertEquals(idr1, factory.pollMatchingFrame(10_000_000L, keyFrameRequested = false))

        factory.enqueueFrame(p2, 20_000_000L)
        factory.enqueueFrame(idr3, 30_000_000L)
        assertEquals(idr3, factory.pollMatchingFrame(20_000_000L, keyFrameRequested = true))

        // A later PLI must wait for new content, even if the previous IDR had the same size.
        factory.enqueueFrame(p4, 40_000_000L)
        assertNull(factory.pollMatchingFrame(40_000_000L, keyFrameRequested = true))
        assertNull(factory.pollMatchingFrame(40_000_000L, keyFrameRequested = false))

        factory.releaseResources()
        assertNull(factory.pollMatchingFrame(50_000_000L, keyFrameRequested = true))
    }
}
