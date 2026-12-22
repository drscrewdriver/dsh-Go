package io.github.ccch1mneyyy.dsh_app.phone.skydive

import java.util.Locale
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs

data class StreamSize(val width: Int, val height: Int)

private fun align16(v: Int): Int = (v and 15.inv()).coerceAtLeast(16)

fun computeStreamSize(physicalW: Int, physicalH: Int, maxLongEdge: Int = 1056): StreamSize {
    if (physicalW <= 0 || physicalH <= 0) return StreamSize(0, 0)
    val maxEdge = maxLongEdge.coerceAtLeast(16)
    val longEdge = maxOf(physicalW, physicalH)
    var w: Int
    var h: Int
    if (longEdge <= maxEdge) {
        w = physicalW
        h = physicalH
    } else {
        val scale = maxEdge.toDouble() / longEdge.toDouble()
        w = Math.round(physicalW * scale).toInt()
        h = Math.round(physicalH * scale).toInt()
    }
    if (w >= h) {
        h = align16(h)
        w = (w + 8) and 15.inv()
    } else {
        w = align16(w)
        h = (h + 8) and 15.inv()
    }
    return StreamSize(w.coerceAtLeast(16), h.coerceAtLeast(16))
}

data class GeometrySnapshot(
    val wireW: Int,
    val wireH: Int,
    val videoW: Int,
    val videoH: Int,
    val rotationEpoch: Long = 0,
) {
    fun mapPoint(mx: Double, my: Double): Pair<Int, Int> {
        if (wireW <= 0 || wireH <= 0 || videoW <= 0 || videoH <= 0) return 0 to 0
        val vx = if (mx.isFinite()) {
            Math.round((mx * videoW.toDouble() / wireW.toDouble()).coerceIn(0.0, (videoW - 1).toDouble())).toInt()
        } else {
            0
        }
        val vy = if (my.isFinite()) {
            Math.round((my * videoH.toDouble() / wireH.toDouble()).coerceIn(0.0, (videoH - 1).toDouble())).toInt()
        } else {
            0
        }
        return vx to vy
    }

    fun mapDelta(dx: Double, dy: Double): Pair<Double, Double> {
        if (wireW <= 0 || wireH <= 0 || videoW <= 0 || videoH <= 0) return 0.0 to 0.0
        val vx = if (dx.isFinite()) dx * videoW.toDouble() / wireW.toDouble() else 0.0
        val vy = if (dy.isFinite()) dy * videoH.toDouble() / wireH.toDouble() else 0.0
        return vx to vy
    }

    companion object {
        fun passthrough(w: Int, h: Int): GeometrySnapshot =
            GeometrySnapshot(wireW = w, wireH = h, videoW = w, videoH = h, rotationEpoch = 0)
    }
}

class GeometryTracker(initial: GeometrySnapshot) {
    private val ref = AtomicReference(initial)

    fun load(): GeometrySnapshot = ref.get()

    fun updateVideoSize(videoW: Int, videoH: Int) {
        if (videoW <= 0 || videoH <= 0) return
        ref.updateAndGet { cur ->
            if (cur.videoW == videoW && cur.videoH == videoH) {
                cur
            } else {
                val wasPassthrough = cur.wireW <= 0 || cur.wireH <= 0 ||
                    (cur.wireW == cur.videoW && cur.wireH == cur.videoH)
                cur.copy(
                    wireW = if (wasPassthrough) videoW else cur.wireW,
                    wireH = if (wasPassthrough) videoH else cur.wireH,
                    videoW = videoW,
                    videoH = videoH,
                    rotationEpoch = cur.rotationEpoch + 1,
                )
            }
        }
    }

    fun update(next: GeometrySnapshot) {
        ref.set(next)
    }
}

sealed class ResolvedAction {
    // Cursor-only motion never becomes touch input or a completed task step.
    data class Hover(val x: Int, val y: Int) : ResolvedAction()
    data class Tap(val x: Int, val y: Int) : ResolvedAction()
    data class LongPress(val x: Int, val y: Int, val durationMs: Long) : ResolvedAction()
    data class TouchDown(val x: Int, val y: Int) : ResolvedAction()
    data class TouchMove(val x: Int, val y: Int) : ResolvedAction()
    data class TouchUp(val x: Int, val y: Int) : ResolvedAction()
    data class Swipe(
        val x0: Int,
        val y0: Int,
        val x1: Int,
        val y1: Int,
        val durationMs: Long,
        val easeOut: Boolean = false,
        val settleHoldMs: Long = 0L,
    ) : ResolvedAction()

    data class Pinch(
        val cx: Int,
        val cy: Int,
        val startHalfSpan: Float,
        val endHalfSpan: Float,
        val durationMs: Long,
    ) : ResolvedAction()

    data class SystemGesture(val name: String) : ResolvedAction()
    data class Key(val keyCode: Int, val keyName: String) : ResolvedAction()
    data class Text(val text: String) : ResolvedAction()
    data class Sleep(val ms: Long) : ResolvedAction()
    data class LaunchApp(val app: String) : ResolvedAction()
    data class TapText(val text: String) : ResolvedAction()
    data object Stop : ResolvedAction()
    data object NoOp : ResolvedAction()
}

class SkydiveActionPlanner(private val geometry: GeometryTracker) {
    private sealed class EdgeState {
        data object None : EdgeState()
        data class Pending(val startWireX: Double, val startWireY: Double) : EdgeState()
        data object Injected : EdgeState()
    }

    private var cursorInitialized = false
    private var lastRotationEpoch = -1L
    private var wireX = 0.0
    private var wireY = 0.0
    private var dragging = false
    private var edgeState: EdgeState = EdgeState.None

    fun reset() {
        cursorInitialized = false
        lastRotationEpoch = -1L
        wireX = 0.0
        wireY = 0.0
        dragging = false
        edgeState = EdgeState.None
    }

    fun plan(cmd: SkydiveCommand): List<ResolvedAction> {
        val snap = geometry.load()
        return when (cmd) {
            is SkydiveCommand.Move -> planMove(snap, cmd)
            is SkydiveCommand.Click -> {
                val (vx, vy) = updateCursor(snap, cmd.x, cmd.y)
                listOf(ResolvedAction.Tap(vx, vy))
            }
            is SkydiveCommand.Drag -> planDrag(snap, cmd)
            SkydiveCommand.Release -> planRelease(snap)
            is SkydiveCommand.Scroll -> planScroll(snap, cmd)
            is SkydiveCommand.Fling -> planFling(snap, cmd)
            is SkydiveCommand.Pinch -> planPinch(snap, cmd)
            is SkydiveCommand.LongPress -> {
                val (vx, vy) = updateCursor(snap, cmd.x, cmd.y)
                val dur = (cmd.ms ?: DEFAULT_LONG_PRESS_MS).coerceIn(MIN_LONG_PRESS_MS, MAX_LONG_PRESS_MS)
                listOf(ResolvedAction.LongPress(vx, vy, dur))
            }
            is SkydiveCommand.Gesture -> {
                val canonical = normalizeGestureName(cmd.name)
                if (canonical != null) listOf(ResolvedAction.SystemGesture(canonical)) else listOf(ResolvedAction.NoOp)
            }
            is SkydiveCommand.Press -> planPress(cmd.key)
            is SkydiveCommand.Text -> {
                if (cmd.text.isEmpty()) listOf(ResolvedAction.NoOp) else listOf(ResolvedAction.Text(cmd.text))
            }
            is SkydiveCommand.Sleep -> {
                val raw = cmd.ms?.takeIf { it.isFinite() } ?: 0.0
                val clamped = Math.round(raw.coerceIn(0.0, MAX_SLEEP_MS.toDouble()))
                if (clamped <= 0L) listOf(ResolvedAction.NoOp) else listOf(ResolvedAction.Sleep(clamped))
            }
            is SkydiveCommand.LaunchApp -> {
                val app = cmd.app.trim()
                if (app.isEmpty()) listOf(ResolvedAction.NoOp) else listOf(ResolvedAction.LaunchApp(app))
            }
            is SkydiveCommand.TapText -> {
                val text = cmd.text.trim()
                if (text.isEmpty()) listOf(ResolvedAction.NoOp) else listOf(ResolvedAction.TapText(text))
            }
            SkydiveCommand.Stop -> listOf(ResolvedAction.Stop)
            SkydiveCommand.Wait,
            is SkydiveCommand.DrawRect,
            is SkydiveCommand.DrawCircle,
            is SkydiveCommand.DrawArc,
            is SkydiveCommand.DrawAngle,
            is SkydiveCommand.DrawLine,
            is SkydiveCommand.DrawPolyline,
            is SkydiveCommand.DrawPlatter,
            is SkydiveCommand.DrawLabel,
            is SkydiveCommand.DrawInk,
            SkydiveCommand.ClearAnnotations,
            is SkydiveCommand.Confirm,
            SkydiveCommand.CancelConfirmation,
            SkydiveCommand.Hangup,
            is SkydiveCommand.TaskActivate,
            is SkydiveCommand.TaskFinish,
            is SkydiveCommand.TaskDismiss,
            is SkydiveCommand.Unknown,
            -> listOf(ResolvedAction.NoOp)
        }
    }

    fun hoverIfIdle(cmd: SkydiveCommand.Move): ResolvedAction.Hover? {
        if (dragging) return null
        val (vx, vy) = updateCursor(geometry.load(), cmd.x, cmd.y)
        return ResolvedAction.Hover(vx, vy)
    }

    private fun planMove(snap: GeometrySnapshot, cmd: SkydiveCommand.Move): List<ResolvedAction> {
        hoverIfIdle(cmd)?.let { return listOf(it) }
        val (vx, vy) = updateCursor(snap, cmd.x, cmd.y)
        return when (val es = edgeState) {
            EdgeState.Injected -> listOf(ResolvedAction.NoOp)
            EdgeState.None -> listOf(ResolvedAction.TouchMove(vx, vy))
            is EdgeState.Pending -> resolvePendingEdge(snap, es, vx, vy)
        }
    }

    private fun planDrag(snap: GeometrySnapshot, cmd: SkydiveCommand.Drag): List<ResolvedAction> {
        val (vx, vy) = updateCursor(snap, cmd.x, cmd.y)
        dragging = true
        return if (isInEdgeZone(wireX, wireY, snap)) {
            edgeState = EdgeState.Pending(wireX, wireY)
            listOf(ResolvedAction.NoOp)
        } else {
            edgeState = EdgeState.None
            listOf(ResolvedAction.TouchDown(vx, vy))
        }
    }

    private fun planRelease(snap: GeometrySnapshot): List<ResolvedAction> {
        ensureCursor(snap)
        if (!dragging) {
            edgeState = EdgeState.None
            return listOf(ResolvedAction.NoOp)
        }
        dragging = false
        val prevEdge = edgeState
        edgeState = EdgeState.None
        val (vx, vy) = snap.mapPoint(wireX, wireY)
        return when (prevEdge) {
            EdgeState.Injected -> listOf(ResolvedAction.NoOp)
            EdgeState.None -> listOf(ResolvedAction.TouchUp(vx, vy))
            is EdgeState.Pending -> {
                val (sx, sy) = snap.mapPoint(prevEdge.startWireX, prevEdge.startWireY)
                listOf(ResolvedAction.TouchDown(sx, sy), ResolvedAction.TouchUp(vx, vy))
            }
        }
    }

    private fun planScroll(snap: GeometrySnapshot, cmd: SkydiveCommand.Scroll): List<ResolvedAction> {
        val (rawX0, rawY0) = updateCursor(snap, cmd.x, cmd.y)
        val rawDx = coordDelta(cmd.dx, 0.0)
        val rawDy = coordDelta(cmd.dy, 0.0)
        val (sdx, sdy) = snap.mapDelta(rawDx, rawDy)
        if (sdx == 0.0 && sdy == 0.0) return listOf(ResolvedAction.NoOp)

        // Zero-fling precision scroll: clamp single-step displacement and shift start point into the
        // safe content band so strokes never clip edges or trigger status-bar/back gestures.
        val maxX = (snap.videoW - 1).coerceAtLeast(0)
        val maxY = (snap.videoH - 1).coerceAtLeast(0)
        val maxScrollDx = snap.videoW * MAX_SCROLL_DX_RATIO
        val maxScrollDy = snap.videoH * MAX_SCROLL_DY_RATIO
        val clampedDx = sdx.coerceIn(-maxScrollDx, maxScrollDx)
        val clampedDy = sdy.coerceIn(-maxScrollDy, maxScrollDy)

        val safeLeft = Math.round(snap.videoW * SCROLL_SAFE_X_MIN).toInt().coerceIn(0, maxX)
        val safeRight = Math.round(snap.videoW * SCROLL_SAFE_X_MAX).toInt().coerceIn(safeLeft, maxX)
        val safeTop = Math.round(snap.videoH * SCROLL_SAFE_Y_MIN).toInt().coerceIn(0, maxY)
        val safeBottom = Math.round(snap.videoH * SCROLL_SAFE_Y_MAX).toInt().coerceIn(safeTop, maxY)

        // Content-scroll semantics: positive dy scrolls content down -> finger swipes up (y decreases).
        val (x0, x1) = placeScrollAxis(rawX0, -clampedDx, safeLeft, safeRight, maxX)
        val (y0, y1) = placeScrollAxis(rawY0, -clampedDy, safeTop, safeBottom, maxY)
        val distPx = kotlin.math.hypot((x1 - x0).toDouble(), (y1 - y0).toDouble())
        if (distPx < 1.0) return listOf(ResolvedAction.NoOp)

        val dur = (MIN_SCROLL_DURATION_MS.toDouble() + distPx / 3.4)
            .toLong()
            .coerceIn(MIN_SCROLL_DURATION_MS, MAX_SCROLL_DURATION_MS)
        return listOf(
            ResolvedAction.Swipe(
                x0 = x0,
                y0 = y0,
                x1 = x1,
                y1 = y1,
                durationMs = dur,
                easeOut = true,
                settleHoldMs = SCROLL_SETTLE_HOLD_MS,
            ),
        )
    }

    private fun placeScrollAxis(rawStart: Int, fingerDelta: Double, safeMin: Int, safeMax: Int, limitMax: Int): Pair<Int, Int> {
        if (abs(fingerDelta) < 0.5) {
            val s = rawStart.coerceIn(0, limitMax)
            return s to s
        }
        var start = rawStart.coerceIn(safeMin, safeMax).toDouble()
        var end = start + fingerDelta
        if (end < safeMin) {
            start = (safeMin - fingerDelta).coerceIn(safeMin.toDouble(), safeMax.toDouble())
            end = (start + fingerDelta).coerceIn(safeMin.toDouble(), safeMax.toDouble())
        } else if (end > safeMax) {
            start = (safeMax - fingerDelta).coerceIn(safeMin.toDouble(), safeMax.toDouble())
            end = (start + fingerDelta).coerceIn(safeMin.toDouble(), safeMax.toDouble())
        }
        return Math.round(start).toInt().coerceIn(0, limitMax) to Math.round(end).toInt().coerceIn(0, limitMax)
    }

    private fun planFling(snap: GeometrySnapshot, cmd: SkydiveCommand.Fling): List<ResolvedAction> {
        val (x0, y0) = updateCursor(snap, cmd.x, cmd.y)
        val rawDx = coordDelta(cmd.dx, 0.0)
        val rawDy = coordDelta(cmd.dy, -(snap.wireH * DEFAULT_FLING_DY_RATIO))
        val (vdx, vdy) = snap.mapDelta(rawDx, rawDy)
        // Direct finger displacement vector (no sign inversion): negative dy moves finger upward.
        val maxX = (snap.videoW - 1).coerceAtLeast(0)
        val maxY = (snap.videoH - 1).coerceAtLeast(0)
        val x1 = Math.round(x0 + vdx).toInt().coerceIn(0, maxX)
        val y1 = Math.round(y0 + vdy).toInt().coerceIn(0, maxY)
        val dur = (cmd.durationMs ?: DEFAULT_FLING_DURATION_MS).coerceIn(MIN_FLING_DURATION_MS, MAX_FLING_DURATION_MS)
        return listOf(
            ResolvedAction.Swipe(
                x0 = x0,
                y0 = y0,
                x1 = x1,
                y1 = y1,
                durationMs = dur,
                easeOut = true,
                settleHoldMs = 0L,
            ),
        )
    }

    private fun planPinch(snap: GeometrySnapshot, cmd: SkydiveCommand.Pinch): List<ResolvedAction> {
        val (cx, cy) = updateCursor(snap, cmd.x, cmd.y)
        val startSpanWire = maxOf(cmd.span?.takeIf { it.isFinite() } ?: (snap.wireW * DEFAULT_PINCH_SPAN_RATIO), 16.0)
        val scale = (cmd.scale?.takeIf { it.isFinite() } ?: DEFAULT_PINCH_SCALE).coerceIn(MIN_PINCH_SCALE, MAX_PINCH_SCALE)
        val endSpanWire = startSpanWire * scale
        val startHalf = maxOf(abs(snap.mapDelta(startSpanWire, 0.0).first) / 2.0, MIN_PINCH_HALF_SPAN).toFloat()
        val endHalf = maxOf(abs(snap.mapDelta(endSpanWire, 0.0).first) / 2.0, MIN_PINCH_HALF_SPAN).toFloat()
        val dur = (cmd.durationMs ?: DEFAULT_PINCH_DURATION_MS).coerceIn(MIN_PINCH_DURATION_MS, MAX_PINCH_DURATION_MS)
        return listOf(
            ResolvedAction.Pinch(
                cx = cx,
                cy = cy,
                startHalfSpan = startHalf,
                endHalfSpan = endHalf,
                durationMs = dur,
            ),
        )
    }

    private fun planPress(rawKey: String?): List<ResolvedAction> {
        if (rawKey.isNullOrEmpty()) return listOf(ResolvedAction.NoOp)
        val norm = rawKey.trim().lowercase(Locale.ROOT).replace("_", "").replace("-", "")
        val mapped = KEY_MAP[norm]
        if (mapped != null) {
            return listOf(ResolvedAction.Key(mapped.first, mapped.second))
        }
        if (rawKey.codePointCount(0, rawKey.length) == 1) {
            return listOf(ResolvedAction.Text(rawKey))
        }
        return listOf(ResolvedAction.NoOp)
    }

    private fun resolvePendingEdge(
        snap: GeometrySnapshot,
        pending: EdgeState.Pending,
        vx: Int,
        vy: Int,
    ): List<ResolvedAction> {
        val ww = snap.wireW.toDouble()
        val wh = snap.wireH.toDouble()
        val x0 = pending.startWireX
        val y0 = pending.startWireY
        val dx = wireX - x0
        val dy = wireY - y0

        val gesture = when {
            x0 <= 0.04 * ww && dx >= 0.10 * ww && abs(dy) < 0.15 * wh && y0 > 0.12 * wh && y0 < 0.88 * wh ->
                "back_left"
            x0 >= 0.96 * ww && dx <= -0.10 * ww && abs(dy) < 0.15 * wh && y0 > 0.12 * wh && y0 < 0.88 * wh ->
                "back_right"
            y0 >= 0.94 * wh && dy <= -0.10 * wh && abs(dx) < 0.15 * ww ->
                "home"
            y0 <= 0.05 * wh && dy >= 0.10 * wh && abs(dx) < 0.15 * ww ->
                "notifications"
            else -> null
        }
        if (gesture != null) {
            edgeState = EdgeState.Injected
            return listOf(ResolvedAction.SystemGesture(gesture))
        }
        if (abs(dx) > 0.15 * ww || abs(dy) > 0.15 * wh) {
            edgeState = EdgeState.None
            val (sx, sy) = snap.mapPoint(x0, y0)
            return listOf(ResolvedAction.TouchDown(sx, sy), ResolvedAction.TouchMove(vx, vy))
        }
        return listOf(ResolvedAction.NoOp)
    }

    private fun isInEdgeZone(x: Double, y: Double, snap: GeometrySnapshot): Boolean {
        val ww = snap.wireW.toDouble()
        val wh = snap.wireH.toDouble()
        if (ww <= 0.0 || wh <= 0.0) return false
        return x <= 0.04 * ww || x >= 0.96 * ww || y <= 0.05 * wh || y >= 0.94 * wh
    }

    private fun ensureCursor(snap: GeometrySnapshot) {
        if (!cursorInitialized || lastRotationEpoch != snap.rotationEpoch) {
            wireX = snap.wireW / 2.0
            wireY = snap.wireH / 2.0
            cursorInitialized = true
            lastRotationEpoch = snap.rotationEpoch
            edgeState = EdgeState.None
        }
    }

    private fun updateCursor(snap: GeometrySnapshot, x: SkydiveCoord?, y: SkydiveCoord?): Pair<Int, Int> {
        ensureCursor(snap)
        if (x != null) wireX = applyCoord(wireX, x, snap.wireW)
        if (y != null) wireY = applyCoord(wireY, y, snap.wireH)
        return snap.mapPoint(wireX, wireY)
    }

    private fun applyCoord(current: Double, coord: SkydiveCoord, limit: Int): Double {
        val raw = when (coord) {
            is SkydiveCoord.Relative -> current + coord.value
            is SkydiveCoord.Absolute -> coord.value
            is SkydiveCoord.Scalar -> coord.value
        }
        if (!raw.isFinite()) return 0.0
        val maxVal = (limit - 1).coerceAtLeast(0).toDouble()
        return raw.coerceIn(0.0, maxVal)
    }

    private fun coordDelta(coord: SkydiveCoord?, defaultValue: Double): Double {
        val raw = when (coord) {
            null -> defaultValue
            is SkydiveCoord.Absolute -> coord.value
            is SkydiveCoord.Relative -> coord.value
            is SkydiveCoord.Scalar -> coord.value
        }
        return if (raw.isFinite()) raw else defaultValue
    }

    private fun normalizeGestureName(raw: String): String? = when (raw.trim().lowercase(Locale.ROOT)) {
        "back", "back_right" -> "back_right"
        "back_left" -> "back_left"
        "home" -> "home"
        "recents", "overview", "multitask" -> "recents"
        "notifications", "notification", "shade" -> "notifications"
        else -> null
    }

    private companion object {
        private const val MIN_SCROLL_DURATION_MS = 240L
        private const val MAX_SCROLL_DURATION_MS = 480L
        private const val SCROLL_SETTLE_HOLD_MS = 75L
        private const val MAX_SCROLL_DX_RATIO = 0.70
        private const val MAX_SCROLL_DY_RATIO = 0.62
        private const val SCROLL_SAFE_X_MIN = 0.12
        private const val SCROLL_SAFE_X_MAX = 0.88
        private const val SCROLL_SAFE_Y_MIN = 0.18
        private const val SCROLL_SAFE_Y_MAX = 0.82
        private const val DEFAULT_FLING_DY_RATIO = 0.30
        private const val DEFAULT_FLING_DURATION_MS = 260L
        private const val MIN_FLING_DURATION_MS = 180L
        private const val MAX_FLING_DURATION_MS = 360L
        private const val DEFAULT_PINCH_SPAN_RATIO = 0.25
        private const val DEFAULT_PINCH_SCALE = 1.6
        private const val MIN_PINCH_SCALE = 0.2
        private const val MAX_PINCH_SCALE = 4.0
        private const val MIN_PINCH_HALF_SPAN = 4.0
        private const val DEFAULT_PINCH_DURATION_MS = 240L
        private const val MIN_PINCH_DURATION_MS = 120L
        private const val MAX_PINCH_DURATION_MS = 600L
        private const val DEFAULT_LONG_PRESS_MS = 650L
        private const val MIN_LONG_PRESS_MS = 100L
        private const val MAX_LONG_PRESS_MS = 10_000L
        private const val MAX_SLEEP_MS = 30_000L

        private val KEY_MAP: Map<String, Pair<Int, String>> = mapOf(
            "enter" to (66 to "KEYCODE_ENTER"),
            "return" to (66 to "KEYCODE_ENTER"),
            "backspace" to (67 to "KEYCODE_DEL"),
            "delete" to (67 to "KEYCODE_DEL"),
            "del" to (67 to "KEYCODE_DEL"),
            "escape" to (4 to "KEYCODE_BACK"),
            "esc" to (4 to "KEYCODE_BACK"),
            "back" to (4 to "KEYCODE_BACK"),
            "home" to (3 to "KEYCODE_HOME"),
            "tab" to (61 to "KEYCODE_TAB"),
            "space" to (62 to "KEYCODE_SPACE"),
            "spacebar" to (62 to "KEYCODE_SPACE"),
            "up" to (19 to "KEYCODE_DPAD_UP"),
            "arrowup" to (19 to "KEYCODE_DPAD_UP"),
            "down" to (20 to "KEYCODE_DPAD_DOWN"),
            "arrowdown" to (20 to "KEYCODE_DPAD_DOWN"),
            "left" to (21 to "KEYCODE_DPAD_LEFT"),
            "arrowleft" to (21 to "KEYCODE_DPAD_LEFT"),
            "right" to (22 to "KEYCODE_DPAD_RIGHT"),
            "arrowright" to (22 to "KEYCODE_DPAD_RIGHT"),
            "paste" to (279 to "KEYCODE_PASTE"),
            "wakeup" to (224 to "KEYCODE_WAKEUP"),
            "wake" to (224 to "KEYCODE_WAKEUP"),
            "sleep" to (223 to "KEYCODE_SLEEP"),
            "poweroff" to (223 to "KEYCODE_SLEEP"),
        )
    }
}

object SkydiveAppAliases {
    private val PACKAGE_NAME_REGEX = Regex("^[a-zA-Z][a-zA-Z0-9_]*(\\.[a-zA-Z][a-zA-Z0-9_]*)+$")

    private val ALIASES: Map<String, List<String>> = buildMap {
        fun bind(packages: List<String>, vararg names: String) {
            for (name in names) {
                put(normalize(name), packages)
            }
        }
        bind(listOf("com.android.settings"), "settings", "setting", "system settings", "设置", "系统设置")
        bind(listOf("com.tencent.mm"), "wechat", "weixin", "wx", "微信")
        bind(listOf("com.eg.android.AlipayGphone"), "alipay", "zhifubao", "支付宝")
        bind(listOf("com.tencent.mobileqq"), "qq", "手机qq")
        bind(listOf("com.taobao.taobao"), "taobao", "淘宝")
        bind(listOf("com.jingdong.app.mall"), "jd", "jingdong", "京东")
        bind(listOf("com.xunmeng.pinduoduo"), "pinduoduo", "pdd", "拼多多")
        bind(listOf("com.sankuai.meituan"), "meituan", "美团")
        bind(listOf("me.ele"), "eleme", "ele", "饿了么")
        bind(listOf("com.ss.android.ugc.aweme"), "douyin", "抖音")
        bind(listOf("com.zhiliaoapp.musically", "com.ss.android.ugc.trill"), "tiktok")
        bind(listOf("com.xingin.xhs"), "xiaohongshu", "xhs", "rednote", "小红书")
        bind(listOf("tv.danmaku.bili"), "bilibili", "bili", "b站", "哔哩哔哩")
        bind(listOf("com.sina.weibo"), "weibo", "微博")
        bind(listOf("com.zhihu.android"), "zhihu", "知乎")
        bind(listOf("com.autonavi.minimap"), "amap", "gaode", "高德", "高德地图")
        bind(listOf("com.baidu.BaiduMap"), "baidumap", "baidu maps", "百度地图")
        bind(listOf("com.google.android.apps.maps"), "google maps", "maps", "谷歌地图")
        bind(listOf("com.sdu.didi.psnger"), "didi", "滴滴", "滴滴出行")
        bind(listOf("com.MobileTicket"), "12306", "铁路12306")
        bind(listOf("ctrip.android.view"), "ctrip", "trip", "携程", "携程旅行")
        bind(listOf("com.netease.cloudmusic"), "netease music", "cloudmusic", "网易云", "网易云音乐")
        bind(listOf("com.tencent.qqmusic"), "qq music", "qq音乐")
        bind(listOf("com.spotify.music"), "spotify")
        bind(listOf("com.android.chrome"), "chrome", "google chrome", "谷歌浏览器")
        bind(listOf("org.mozilla.firefox"), "firefox", "火狐", "火狐浏览器")
        bind(listOf("com.microsoft.emmx"), "edge", "microsoft edge")
        bind(
            listOf(
                "com.android.chrome",
                "com.android.browser",
                "com.vivo.browser",
                "com.heytap.browser",
                "com.mi.globalbrowser",
                "com.huawei.browser",
            ),
            "browser", "浏览器",
        )
        bind(listOf("com.google.android.youtube"), "youtube", "yt", "油管")
        bind(listOf("com.google.android.gm"), "gmail")
        bind(listOf("org.telegram.messenger"), "telegram", "tg")
        bind(listOf("com.whatsapp"), "whatsapp")
        bind(listOf("com.twitter.android"), "x", "twitter", "推特")
        bind(listOf("com.instagram.android"), "instagram", "ins")
        bind(listOf("com.ss.android.lark"), "feishu", "lark", "飞书")
        bind(listOf("com.alibaba.android.rimet"), "dingtalk", "dingding", "钉钉")
        bind(listOf("com.tencent.wework"), "wecom", "wxwork", "企业微信")
        bind(listOf("com.openai.chatgpt"), "chatgpt")
        bind(
            listOf(
                "com.google.android.calculator",
                "com.android.calculator2",
                "com.vivo.calculator",
                "com.coloros.calculator",
                "com.miui.calculator",
                "com.huawei.calculator",
            ),
            "calculator", "calc", "计算器",
        )
        bind(
            listOf(
                "com.google.android.deskclock",
                "com.android.deskclock",
                "com.vivo.alarmclock",
                "com.coloros.alarmclock",
                "com.huawei.deskclock",
            ),
            "clock", "alarm", "时钟", "闹钟",
        )
        bind(
            listOf(
                "com.google.android.calendar",
                "com.android.calendar",
                "com.bbk.calendar",
                "com.coloros.calendar",
                "com.xiaomi.calendar",
                "com.huawei.calendar",
            ),
            "calendar", "日历",
        )
        bind(
            listOf(
                "com.android.camera",
                "com.android.camera2",
                "com.google.android.GoogleCamera",
                "com.oplus.camera",
                "com.oneplus.camera",
                "com.sec.android.app.camera",
                "com.huawei.camera",
            ),
            "camera", "相机",
        )
        bind(
            listOf(
                "com.google.android.apps.photos",
                "com.vivo.gallery",
                "com.coloros.gallery3d",
                "com.miui.gallery",
                "com.huawei.photos",
                "com.sec.android.gallery3d",
                "com.android.gallery3d",
            ),
            "gallery", "photos", "photo", "相册", "照片",
        )
        bind(listOf("com.google.android.contacts", "com.android.contacts"), "contacts", "联系人", "通讯录")
        bind(listOf("com.google.android.dialer", "com.android.dialer", "com.android.contacts"), "phone", "dialer", "电话", "拨号")
        bind(listOf("com.google.android.apps.messaging", "com.android.mms"), "messages", "message", "sms", "短信", "信息")
        bind(
            listOf(
                "com.google.android.documentsui",
                "com.android.documentsui",
                "com.android.filemanager",
                "com.coloros.filemanager",
                "com.android.fileexplorer",
                "com.huawei.hidisk",
            ),
            "files", "file manager", "文件", "文件管理",
        )
        bind(
            listOf(
                "com.google.android.keep",
                "com.vivo.notes",
                "com.coloros.note",
                "com.miui.notes",
                "com.huawei.notepad",
            ),
            "notes", "note", "keep", "备忘录", "便签", "笔记",
        )
        bind(listOf("com.android.vending"), "play store", "google play", "应用商店")
    }

    fun resolve(query: String): List<String> {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) return emptyList()
        if (PACKAGE_NAME_REGEX.matches(trimmed)) return listOf(trimmed)
        return ALIASES[normalize(trimmed)].orEmpty()
    }

    private fun normalize(raw: String): String =
        raw.trim().lowercase(Locale.ROOT).replace(" ", "").replace("_", "").replace("-", "")
}
