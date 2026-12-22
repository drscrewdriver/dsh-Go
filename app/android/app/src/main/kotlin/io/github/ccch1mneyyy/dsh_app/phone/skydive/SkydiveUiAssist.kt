package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.graphics.Point
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.SystemClock
import android.view.Display
import android.view.accessibility.AccessibilityWindowInfo
import io.github.ccch1mneyyy.dsh_app.phone.SafetyRules
import io.github.ccch1mneyyy.dsh_app.phone.a11y.Box
import io.github.ccch1mneyyy.dsh_app.phone.a11y.PhoneA11yService
import io.github.ccch1mneyyy.dsh_app.phone.a11y.TreeCapture
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/** Events invalidate a read. They never identify the display or prove an action succeeded. */
internal data class SkydiveUiStamp(
    val revision: Long, val generation: Long, val geometry: GeometrySnapshot, val at: Long,
) {
    fun valid(now: Long, events: Long, actions: Long, size: GeometrySnapshot): Boolean =
        revision == events && generation == actions && geometry == size && now - at <= MAX_AGE_MS

    companion object {
        const val MAX_AGE_MS = 1_500L

        fun sameWindowSource(displayId: Int, actualDisplay: Int, top: String?, pkg: String): Boolean =
            displayId >= 0 && displayId == actualDisplay &&
                (pkg == top || (top == null && displayId == Display.DEFAULT_DISPLAY))
    }
}

/** One session, one display. Normal input and prompt delivery only read immutable, already prepared data. */
internal class SkydiveUiAssist(
    private val displayId: Int,
    private val geometry: GeometryTracker,
    private val active: () -> Boolean,
    private val passThroughWindow: (Int) -> Boolean,
    private val topPackage: () -> String?,
    private val allowed: (String) -> Boolean,
    private val onVisibleChange: (Long) -> Unit,
) {
    private data class Sample(
        val service: PhoneA11yService, val stamp: SkydiveUiStamp, val controls: SkydiveControls,
    )
    private data class Pending(val before: SkydiveControls, val at: Long)

    private val generation = AtomicLong()
    @Volatile private var cache: Sample? = null
    @Volatile private var pending: Pending? = null
    private val worker = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "dsh-skydive-controls").apply { isDaemon = true }
    }

    fun start() {
        worker.scheduleWithFixedDelay({
            // A window may disappear during any Binder read. Optional assistance must not stop video/input.
            runCatching { refresh() }.onFailure { cache = null }
        }, 0, 100, TimeUnit.MILLISECONDS)
    }

    fun close() {
        worker.shutdownNow()
        invalidate()
    }

    fun invalidate() {
        generation.incrementAndGet()
        cache = null
        pending = null
    }

    fun afterAction(before: SkydiveControls?) {
        invalidate()
        if (before != null) pending = Pending(before, SystemClock.uptimeMillis())
    }

    private fun current(): SkydiveControls? {
        val sample = cache ?: return null
        val service = PhoneA11yService.instance ?: return null
        if (service !== sample.service || !active() || !matchesPackage(sample.controls.pkg) ||
            !sample.stamp.valid(SystemClock.uptimeMillis(), service.clock.count, generation.get(), geometry.load())) return null
        return sample.controls
    }

    fun withHint(text: String, instruction: String = text): String {
        val controls = current() ?: return text
        val hint = controls.hint(instruction) ?: return text
        return if (current() === controls) text + "\n\n" + hint else text
    }

    private fun matchesPackage(pkg: String, actualDisplay: Int = displayId): Boolean =
        SkydiveUiStamp.sameWindowSource(displayId, actualDisplay, topPackage(), pkg)

    /** Only an explicit text target without coordinates may require a synchronous lookup. */
    fun beforeAction(action: ResolvedAction): SkydiveControls? {
        current()?.let { return it }
        if (action !is ResolvedAction.TapText) return null
        return runCatching { read() }.getOrNull()?.controls
    }

    private fun refresh() {
        if (!active()) {
            invalidate()
            return
        }
        val service = PhoneA11yService.instance ?: return invalidate()
        val now = SystemClock.uptimeMillis()
        val check = pending
        if (check != null && now - check.at > SkydiveUiStamp.MAX_AGE_MS) pending = null
        if (current() != null) return
        // Coalesce a scroll or transition, and avoid polling an unreadable tree on every tick.
        if (now - service.clock.lastAt < 50L) return
        val revision = service.clock.count
        val gen = generation.get()
        val top = topPackage()
        if (revision == lastRevision && gen == lastGeneration && top == lastPackage &&
            now - lastRead < SkydiveUiStamp.MAX_AGE_MS) return
        lastRevision = revision
        lastGeneration = gen
        lastPackage = top
        lastRead = now
        val fresh = read()
        cache = fresh
        if (fresh != null && check != null && pending === check && current() === fresh.controls &&
            fresh.controls.changedSince(check.before)) {
            pending = null
            onVisibleChange(check.at)
        }
    }

    private var lastRead = 0L
    private var lastPackage: String? = null
    private var lastRevision = -1L
    private var lastGeneration = -1L

    private fun read(): Sample? {
        val service = PhoneA11yService.instance ?: return null
        if (!active()) return null
        val gen = generation.get()
        val revision = service.clock.count
        val started = SystemClock.uptimeMillis()
        val size = geometry.load()
        val stamp = SkydiveUiStamp(revision, gen, size, started)
        if (displayId == Display.DEFAULT_DISPLAY) {
            val physical = Point()
            @Suppress("DEPRECATION")
            service.getSystemService(DisplayManager::class.java).getDisplay(displayId)?.getRealSize(physical)
            if (physical.x != size.videoW || physical.y != size.videoH) return null
        }
        val all = if (displayId != Display.DEFAULT_DISPLAY) {
            if (displayId < 0 || Build.VERSION.SDK_INT < 30) return null
            service.windowsOnAllDisplays
        } else null
        val windows = if (all != null) all.get(displayId).orEmpty() else service.windows
        val controls = try {
            val occlusions = mutableListOf<Box>()
            val screen = Box(0, 0, size.videoW, size.videoH)
            val rect = Rect()
            val front = windows.sortedByDescending { it.layer }.firstOrNull { window ->
                window.getBoundsInScreen(rect)
                val box = Box(rect.left, rect.top, rect.right, rect.bottom).intersect(screen)
                if (box.isEmpty) return@firstOrNull false
                if (window.type == AccessibilityWindowInfo.TYPE_APPLICATION) return@firstOrNull true
                if (displayId != Display.DEFAULT_DISPLAY || !passThroughWindow(window.id)) occlusions += box
                false
            } ?: return null
            val actualDisplay = if (Build.VERSION.SDK_INT >= 30) front.displayId else Display.DEFAULT_DISPLAY
            if (actualDisplay != displayId) return null
            val window = TreeCapture.readWindow(front, started + 100L) { pkg ->
                matchesPackage(pkg, actualDisplay) && !SafetyRules.isOwnCollectPackage(pkg, service.packageName) && allowed(pkg)
            } ?: return null
            SkydiveControls.from(window, size, occlusions) ?: return null
        } finally {
            @Suppress("DEPRECATION")
            if (Build.VERSION.SDK_INT < 33) {
                if (all == null) windows.forEach { it.recycle() }
                else for (i in 0 until all.size()) all.valueAt(i).forEach { it.recycle() }
            }
        }
        if (service !== PhoneA11yService.instance || !active() || !matchesPackage(controls.pkg) ||
            !stamp.valid(SystemClock.uptimeMillis(), service.clock.count, generation.get(), geometry.load())) return null
        return Sample(service, stamp, controls)
    }
}
