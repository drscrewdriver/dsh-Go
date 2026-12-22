package io.github.ccch1mneyyy.dsh_app.phone.skydive

import java.util.Locale
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Physical parameters for an analytical damped harmonic oscillator.
 *
 * - [SNAPPY]: crisp, subtly buoyant, for whatever a finger has let go of.
 * - [CRITICALLY_DAMPED]: monotonic, zero-overshoot, for things that move to a new place by themselves.
 */
internal data class SpringSpec(
    val stiffness: Float,
    val dampingRatio: Float,
) {
    init {
        require(stiffness > 0f) { "stiffness must be positive" }
        require(dampingRatio > 0f) { "dampingRatio must be positive" }
    }

    companion object {
        val SNAPPY = SpringSpec(stiffness = 420f, dampingRatio = 0.82f)
        val CRITICALLY_DAMPED = SpringSpec(stiffness = 340f, dampingRatio = 1.0f)

        /** The capsule changing size: arrives in a third of a second with next to no overshoot. */
        val ISLAND = SpringSpec(stiffness = 330f, dampingRatio = 0.88f)

        /** A bubble making room for the next words: ahead of them, with a hint of give. */
        val BUBBLE = SpringSpec(stiffness = 640f, dampingRatio = 0.84f)
    }
}

/**
 * Pure-Kotlin analytical damped spring solver. Unconditionally stable across arbitrary frame
 * deltas (60/90/120Hz or hiccups) and fully interruptible mid-flight with optional gesture velocity.
 */
internal class SpringValue(
    initial: Float = 0f,
    var spec: SpringSpec = SpringSpec.SNAPPY,
    private val positionEpsilon: Float = 0.35f,
    private val velocityEpsilon: Float = 1.5f,
) {
    var value: Float = initial
        private set
    var velocity: Float = 0f
        private set
    var target: Float = initial
        private set

    val isSettled: Boolean
        get() = abs(value - target) <= positionEpsilon && abs(velocity) <= velocityEpsilon

    fun snapTo(position: Float) {
        value = position
        target = position
        velocity = 0f
    }

    fun setTarget(newTarget: Float, initialVelocity: Float? = null) {
        target = newTarget
        if (initialVelocity != null && initialVelocity.isFinite()) {
            velocity = initialVelocity
        }
    }

    /**
     * Advances the oscillator by [dtSec] seconds using the closed-form analytical solution.
     * Returns `true` while motion is still active, or `false` once snapped cleanly to [target].
     */
    fun step(dtSec: Float): Boolean {
        if (isSettled) {
            value = target
            velocity = 0f
            return false
        }
        val dt = dtSec.coerceIn(0.0001f, 0.05f)
        val omega = sqrt(spec.stiffness)
        val zeta = spec.dampingRatio
        val x0 = value - target
        val v0 = velocity

        val newX: Float
        val newV: Float
        when {
            zeta < 0.9999f -> {
                val omegaD = omega * sqrt(1f - zeta * zeta)
                val decay = exp(-zeta * omega * dt)
                val cosT = cos(omegaD * dt)
                val sinT = sin(omegaD * dt)
                val b = (v0 + zeta * omega * x0) / omegaD
                newX = decay * (x0 * cosT + b * sinT)
                newV = decay * ((b * omegaD - x0 * zeta * omega) * cosT - (x0 * omegaD + b * zeta * omega) * sinT)
            }
            zeta <= 1.0001f -> {
                val decay = exp(-omega * dt)
                val b = v0 + omega * x0
                newX = decay * (x0 + b * dt)
                newV = decay * (b - omega * (x0 + b * dt))
            }
            else -> {
                val s = omega * sqrt(zeta * zeta - 1f)
                val r1 = -zeta * omega + s
                val r2 = -zeta * omega - s
                val c1 = (v0 - r2 * x0) / (r1 - r2)
                val c2 = x0 - c1
                val e1 = exp(r1 * dt)
                val e2 = exp(r2 * dt)
                newX = c1 * e1 + c2 * e2
                newV = c1 * r1 * e1 + c2 * r2 * e2
            }
        }

        value = target + newX
        velocity = newV
        if (isSettled) {
            value = target
            velocity = 0f
            return false
        }
        return true
    }
}

/**
 * Time-windowed caption deduplicator that prevents identical or punctuation-variant messages
 * (e.g., streaming preview -> final label -> label.updated) from popping twice within [windowMs].
 */
internal class SkydiveCaptionDeduper(
    private val windowMs: Long = DEFAULT_WINDOW_MS,
    private val maxEntries: Int = 32,
    private val clock: () -> Long = { System.nanoTime() / 1_000_000L },
) {
    enum class Verdict {
        /** Distinct new text outside the recent deduplication window. */
        NEW,
        /** Continuation or finalization of the same `commandId`/`labelId`: update in place. */
        REFRESH_IN_PLACE,
        /** Identical normalized text already presented within [windowMs]: extend lifetime without re-popping. */
        DUPLICATE,
    }

    private data class Entry(
        var normalized: String,
        var id: String?,
        var lastSeenMs: Long,
    )

    private val lock = Any()
    private val recent = ArrayList<Entry>()

    fun record(text: String, id: String? = null): Verdict {
        val norm = normalize(text)
        if (norm.isEmpty()) return Verdict.DUPLICATE
        val now = clock()
        synchronized(lock) {
            pruneLocked(now)
            val cleanId = id?.takeIf { it.isNotBlank() }
            if (cleanId != null) {
                val byId = recent.firstOrNull { it.id == cleanId }
                if (byId != null) {
                    byId.normalized = norm
                    byId.lastSeenMs = now
                    return Verdict.REFRESH_IN_PLACE
                }
            }
            val byText = recent.firstOrNull { it.normalized == norm }
            if (byText != null) {
                byText.lastSeenMs = now
                if (cleanId != null) byText.id = cleanId
                return Verdict.DUPLICATE
            }
            if (recent.size >= maxEntries) {
                recent.removeAt(0)
            }
            recent.add(Entry(normalized = norm, id = cleanId, lastSeenMs = now))
            return Verdict.NEW
        }
    }

    fun forgetId(id: String?) {
        val cleanId = id?.takeIf { it.isNotBlank() } ?: return
        synchronized(lock) {
            recent.removeAll { it.id == cleanId }
        }
    }

    fun clear() {
        synchronized(lock) { recent.clear() }
    }

    private fun pruneLocked(now: Long) {
        val cutoff = now - windowMs
        val iter = recent.iterator()
        while (iter.hasNext()) {
            if (iter.next().lastSeenMs < cutoff) iter.remove()
        }
    }

    companion object {
        const val DEFAULT_WINDOW_MS = 3_500L
        private val STRIP_REGEX = Regex("""[\s\p{P}\p{S}]+""")

        fun normalize(raw: String): String =
            STRIP_REGEX.replace(raw, "").lowercase(Locale.ROOT)
    }
}

/**
 * An island's size on its way: out to both sides first and then down, and back the other way round.
 * The second direction sets off once the first has less than [near] left to go.
 */
internal class IslandGrowth(private val near: Float) {
    private val wide = SpringValue(spec = SpringSpec.ISLAND, positionEpsilon = 0.5f, velocityEpsilon = 4f)
    private val tall = SpringValue(spec = SpringSpec.ISLAND, positionEpsilon = 0.5f, velocityEpsilon = 4f)
    private var goalWidth = 0f
    private var goalHeight = 0f

    val width: Float get() = wide.value
    val height: Float get() = tall.value
    val isSettled: Boolean get() = wide.isSettled && tall.isSettled

    fun snapTo(width: Float, height: Float) {
        goalWidth = width
        goalHeight = height
        wide.snapTo(width)
        tall.snapTo(height)
    }

    fun aim(width: Float, height: Float) {
        goalWidth = width
        goalHeight = height
        head()
    }

    /** Back to a dot, both ways at once. */
    fun drawIn(dot: Float) {
        goalWidth = dot
        goalHeight = dot
        wide.setTarget(dot)
        tall.setTarget(dot)
    }

    fun step(dtSec: Float): Boolean {
        head()
        return wide.step(dtSec) or tall.step(dtSec)
    }

    private fun head() {
        val opens = goalHeight > tall.value
        if (!opens || abs(goalWidth - wide.value) <= near) tall.setTarget(goalHeight)
        if (opens || goalWidth > wide.value || tall.value - goalHeight <= near) wide.setTarget(goalWidth)
    }
}
