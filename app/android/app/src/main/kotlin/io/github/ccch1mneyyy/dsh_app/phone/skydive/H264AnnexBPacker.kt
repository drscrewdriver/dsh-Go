package io.github.ccch1mneyyy.dsh_app.phone.skydive

data class PackedFrame(
    val bytes: ByteArray,
    val isKeyFrame: Boolean,
    val width: Int,
    val height: Int,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is PackedFrame) return false
        return isKeyFrame == other.isKeyFrame &&
            width == other.width &&
            height == other.height &&
            bytes.contentEquals(other.bytes)
    }

    override fun hashCode(): Int {
        var result = bytes.contentHashCode()
        result = 31 * result + isKeyFrame.hashCode()
        result = 31 * result + width
        result = 31 * result + height
        return result
    }
}

/**
 * Normalizes raw Annex-B H.264 access units to 4-byte start codes (`00 00 00 01`), caches SPS/PPS,
 * drops pre-IDR delta frames on start or resize, and prepends SPS+PPS onto every IDR without
 * duplicating parameter sets when the encoder already prepends them.
 */
class H264AnnexBPacker {
    private var cachedSps: ByteArray? = null
    private var cachedPps: ByteArray? = null
    private var awaitingIdr: Boolean = true
    private var lastIdr: PackedFrame? = null
    private var lastWidth: Int = 0
    private var lastHeight: Int = 0

    @Synchronized
    fun requireNewIdr() {
        awaitingIdr = true
        lastIdr = null
    }

    @Synchronized
    fun reset() {
        cachedSps = null
        cachedPps = null
        requireNewIdr()
        lastWidth = 0
        lastHeight = 0
    }

    @Synchronized
    fun lastIdrFrame(): PackedFrame? = lastIdr

    @Synchronized
    fun processFrame(data: ByteArray, isKeyFrameHint: Boolean, width: Int, height: Int): PackedFrame? {
        if (data.isEmpty() || width <= 0 || height <= 0) return null

        if (lastWidth != 0 && lastHeight != 0 && (lastWidth != width || lastHeight != height)) {
            reset()
        }

        var hasIdr = false
        var hasVcl = false
        var bodySize = 0
        var parameterSize = 0
        var canonical = true
        var nextOffset = 0
        forEachNalu(data) { start, end ->
            val type = data[start].toInt() and 0x1f
            canonical = canonical && start == nextOffset + 4 && data[start - 4] == ZERO
            nextOffset = end
            when (type) {
                NAL_SPS -> cachedSps = data.copyOfRange(start, end)
                NAL_PPS -> cachedPps = data.copyOfRange(start, end)
                else -> {
                    bodySize += 4 + end - start
                    if (type == NAL_IDR_SLICE) hasIdr = true
                    if (type in NAL_NON_IDR_SLICE..NAL_IDR_SLICE) hasVcl = true
                }
            }
            if (type == NAL_SPS || type == NAL_PPS) parameterSize += 4 + end - start
        }
        lastWidth = width
        lastHeight = height
        if (!hasVcl || (!hasIdr && awaitingIdr)) return null
        // Capture owns a distinct immutable byte array per access unit, including the socket path.
        if (!hasIdr && canonical && nextOffset == data.size) {
            return PackedFrame(data, false, width, height)
        }

        val sps = if (hasIdr) cachedSps ?: return null else null
        val pps = if (hasIdr) cachedPps ?: return null else null
        val prefixSize = if (sps != null && pps != null) sps.size + pps.size + 8 else 0
        val out = ByteArray(bodySize + if (hasIdr) prefixSize else parameterSize)
        var offset = 0
        fun append(bytes: ByteArray, start: Int, end: Int) {
            out[offset + 3] = ONE
            bytes.copyInto(out, offset + 4, start, end)
            offset += 4 + end - start
        }
        if (sps != null && pps != null) {
            append(sps, 0, sps.size)
            append(pps, 0, pps.size)
        }
        forEachNalu(data) { start, end ->
            val type = data[start].toInt() and 0x1f
            if (!hasIdr || (type != NAL_SPS && type != NAL_PPS)) append(data, start, end)
        }
        val packed = PackedFrame(out, hasIdr, width, height)
        if (hasIdr) {
            awaitingIdr = false
            lastIdr = packed
        }
        return packed
    }

    private inline fun forEachNalu(data: ByteArray, visit: (Int, Int) -> Unit) {
        var start = -1
        var i = 0
        while (i + 2 < data.size) {
            if (data[i] == ZERO && data[i + 1] == ZERO) {
                val length = when {
                    data[i + 2] == ONE -> 3
                    data[i + 2] == ZERO && i + 3 < data.size && data[i + 3] == ONE -> 4
                    else -> 0
                }
                if (length > 0) {
                    if (start >= 0 && start < i) visit(start, i)
                    i += length
                    start = i
                    continue
                }
            }
            i++
        }
        if (start >= 0 && start < data.size) visit(start, data.size)
    }

    private companion object {
        private const val ZERO: Byte = 0
        private const val ONE: Byte = 1

        private const val NAL_NON_IDR_SLICE = 1
        private const val NAL_IDR_SLICE = 5
        private const val NAL_SPS = 7
        private const val NAL_PPS = 8
    }
}
