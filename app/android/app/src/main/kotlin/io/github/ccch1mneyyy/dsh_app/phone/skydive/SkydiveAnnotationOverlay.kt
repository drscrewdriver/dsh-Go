package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.content.Context
import android.graphics.PixelFormat
import android.hardware.input.InputManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.WindowManager
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.min

/**
 * Pure-Kotlin state and geometry engine for Skydive screen annotations: a page takes as many as
 * are put on it. Kept apart from the views so that color parsing, coordinate mapping, eraser hit-testing, and streaming preview updates can be
 * verified directly in JVM unit tests.
 */
internal class SkydiveAnnotationStore(
    private val clock: () -> Long = { System.nanoTime() / 1_000_000L },
) {
    sealed class DrawableItem {
        abstract val id: String?

        /** What it covers in the stream's pixels (left, top, right, bottom), worked out once. */
        internal var covers: DoubleArray? = null

        data class Rect(
            override val id: String?,
            val origin: SkydivePoint,
            val width: Double,
            val height: Double,
            val normalizedOrigin: Boolean,
            val normalizedSize: Boolean,
            val strokeColor: Int?,
            val fillColor: Int?,
            val strokeWidth: Float,
        ) : DrawableItem()

        data class Circle(
            override val id: String?,
            val center: SkydivePoint,
            val radius: Double,
            val normalizedCenter: Boolean,
            val normalizedRadius: Boolean,
            val strokeColor: Int?,
            val fillColor: Int?,
            val strokeWidth: Float,
        ) : DrawableItem()

        data class Arc(
            override val id: String?,
            val center: SkydivePoint,
            val radius: Double,
            val startDegrees: Float,
            val sweepDegrees: Float,
            val normalizedCenter: Boolean,
            val normalizedRadius: Boolean,
            val strokeColor: Int,
            val strokeWidth: Float,
        ) : DrawableItem()

        data class Angle(
            override val id: String?,
            val vertex: SkydivePoint,
            val from: SkydivePoint?,
            val to: SkydivePoint?,
            val radius: Double?,
            val startDegrees: Float,
            val sweepDegrees: Float,
            val normalizedVertex: Boolean,
            val normalizedRays: Boolean,
            val normalizedRadius: Boolean,
            val label: String?,
            val strokeColor: Int,
            val strokeWidth: Float,
        ) : DrawableItem()

        data class Polyline(
            override val id: String?,
            val points: List<SkydivePoint>,
            val normalized: Boolean,
            val color: Int,
            val strokeWidth: Float,
            val tool: String = "pen",
            val arrowEnd: Boolean = false,
            val expiresAtMs: Long? = null,
        ) : DrawableItem()

        data class Label(
            override val id: String?,
            val at: SkydivePoint,
            val text: String,
            val normalized: Boolean,
            val accentColor: Int,
            val fillColor: Int? = null,
            val textStyle: String? = null,
            val preferredSize: SkydiveSize? = null,
            val normalizedSize: Boolean = false,
            val isPlatter: Boolean = false,
            val streaming: Boolean = false,
            val commandId: String? = null,
            val start: Long,
            val end: Long = start + readingTime(text, isPlatter),
            /** Put down with the pen: it belongs exactly there, on a shape as much as beside one. */
            val written: Boolean = false,
        ) : DrawableItem()
    }

    data class PreviewLabel(
        val commandId: String,
        val text: String,
        val start: Long,
        val end: Long,
        val color: Int? = null,
    )

    sealed class ApplyResult {
        data class Ok(val count: Int, val changed: Boolean) : ApplyResult()
        data class Error(val code: String) : ApplyResult()
    }

    private val lock = Any()
    private val items = ArrayDeque<DrawableItem>()
    private var cached: Pair<List<DrawableItem>, PreviewLabel?>? = null
    private var wireW = 1
    private var wireH = 1
    private var preview: PreviewLabel? = null
        set(value) {
            field = value
            // Keep the exact ink list across deltas so the renderer can skip geometry work.
            cached = cached?.let { it.first to value }
        }

    fun count(): Int = synchronized(lock) { items.size }

    fun snapshot(): Pair<List<DrawableItem>, PreviewLabel?> = synchronized(lock) {
        cached ?: (items.toList() to preview).also { cached = it }
    }

    fun clearAll(): Boolean = synchronized(lock) {
        val changed = items.isNotEmpty() || preview != null
        items.clear()
        cached = null
        preview = null
        changed
    }

    fun now() = clock()

    fun expire(now: Long): Boolean = synchronized(lock) {
        if ((preview?.end ?: Long.MAX_VALUE) <= now) preview = null
        val removed = items.removeAll {
            (it is DrawableItem.Label && it.end <= now) ||
                (it is DrawableItem.Polyline && (it.expiresAtMs ?: Long.MAX_VALUE) <= now)
        }
        if (removed) cached = null
        removed
    }

    /**
     * Creates or incrementally updates an anchored streaming callout in-place so positioned
     * `begin`/`delta` previews grow smoothly beside the target control and finalize without flashing.
     */
    fun upsertStreamingCallout(
        commandId: String,
        at: SkydivePoint,
        text: String,
        accentColor: Int = DEFAULT_COLOR_ARGB,
        textStyle: String? = null,
        isPlatter: Boolean = false,
        fillColor: Int? = null,
        size: SkydiveSize? = null,
    ): Boolean {
        val bounded = text.trim().take(MAX_TEXT_CHARS)
        if (bounded.isEmpty() || !validPoint(at)) return false
        synchronized(lock) {
            val now = clock()
            val existing = items.lastOrNull {
                it is DrawableItem.Label && it.commandId == commandId
            } as? DrawableItem.Label
            val start = existing?.start ?: now
            val updated = DrawableItem.Label(
                id = existing?.id ?: commandId,
                at = at,
                text = bounded,
                normalized = isNormalized(at),
                accentColor = accentColor,
                fillColor = fillColor ?: existing?.fillColor,
                textStyle = textStyle ?: existing?.textStyle,
                preferredSize = size ?: existing?.preferredSize,
                normalizedSize = size?.let { it.width <= 1.0 && it.height <= 1.0 } ?: existing?.normalizedSize ?: false,
                isPlatter = isPlatter || (existing?.isPlatter == true),
                streaming = true,
                commandId = commandId,
                start = start,
                end = now + STREAMING_CALLOUT_TIMEOUT_MS,
            )
            if (existing == updated.copy(end = existing?.end ?: 0L)) return false
            if (existing != null) {
                items.remove(existing)
                cached = null
                items.addLast(updated)
            } else {
                appendItem(updated)
            }
            return true
        }
    }

    fun cancelStreamingCallout(commandId: String): Boolean = synchronized(lock) {
        val removed = items.removeAll { it is DrawableItem.Label && it.commandId == commandId && it.streaming }
        if (removed) cached = null
        removed
    }

    fun setPreviewLabel(commandId: String, text: String): Boolean {
        val bounded = text.trim().take(MAX_TEXT_CHARS)
        if (bounded.isEmpty()) return false
        synchronized(lock) {
            val prev = preview?.takeIf { it.commandId == commandId }
            if (prev?.text == bounded) return false
            val now = clock()
            // A stream interrupted before the final command must also leave the screen.
            preview = PreviewLabel(commandId, bounded, prev?.start ?: now, now + 7_000L)
            return true
        }
    }

    fun removePreviewLabel(commandId: String): Boolean = synchronized(lock) {
        if (preview?.commandId != commandId) return false
        preview = null
        true
    }

    fun applyCommand(
        commandId: String,
        cmd: SkydiveCommand,
        wireW: Int,
        wireH: Int,
    ): ApplyResult {
        // Handle eraser sweep lock-free so main-thread snapshot() never stalls on O(N*M) geometry math.
        if (cmd is SkydiveCommand.DrawInk && cmd.tool == "eraser") {
            return applyEraserLockFree(commandId, cmd, wireW, wireH)
        }
        return synchronized(lock) {
            if (cmd is SkydiveCommand.DrawLabel && !cmd.positioned) {
                return finishCaption(commandId, cmd.text, cmd.style)
            }
            if (cmd is SkydiveCommand.DrawPlatter && !cmd.positioned && !cmd.text.isNullOrBlank()) {
                return finishCaption(commandId, cmd.text, cmd.style)
            }
            if (cmd !is SkydiveCommand.ClearAnnotations) removePreviewLabel(commandId)
            this.wireW = wireW.coerceAtLeast(1)
            this.wireH = wireH.coerceAtLeast(1)
            applyLocked(commandId, cmd)
        }
    }

    private fun finishCaption(commandId: String, text: String, style: SkydiveCommandStyle): ApplyResult {
        val caption = text.trim().take(MAX_TEXT_CHARS)
        if (caption.isEmpty()) return ApplyResult.Error("malformed_drawing")
        val now = clock()
        val start = preview?.takeIf { it.commandId == commandId }?.start ?: now
        val color = (style.color ?: style.stroke ?: style.fill)?.let { parseDrawingColor(it) }
        preview = PreviewLabel(commandId, caption, start, now + readingTime(caption), color)
        return ApplyResult.Ok(items.size, changed = true)
    }

    private fun applyEraserLockFree(
        commandId: String,
        cmd: SkydiveCommand.DrawInk,
        wireW: Int,
        wireH: Int,
    ): ApplyResult {
        when (cmd.gesture) {
            "lift", "move", "hold", "on", "off" -> return ApplyResult.Ok(count(), changed = false)
            "copy", "cut", "paste" -> return ApplyResult.Error("unsupported_drawing")
            "stroke", "down" -> Unit
            else -> return ApplyResult.Error("unsupported_drawing")
        }
        // Every point against every point is a lot of work: a long rub is taken at even steps, to its end.
        val every = (cmd.points.size + MAX_ERASER_POINTS - 1) / MAX_ERASER_POINTS
        val boundedPts = if (every <= 1) cmd.points else cmd.points.filterIndexed { i, _ -> i % every == 0 || i == cmd.points.lastIndex }
        if (boundedPts.isEmpty() || !boundedPts.all(::validPoint)) {
            return ApplyResult.Error("malformed_drawing")
        }
        val safeW = wireW.coerceAtLeast(1)
        val safeH = wireH.coerceAtLeast(1)
        val eraserNorm = boundedPts.all(::isNormalized)
        val ePts = boundedPts.map { toWireSpace(it, eraserNorm, safeW, safeH) }
        val rawRadius = (cmd.size ?: 24.0).coerceIn(0.005, 120.0)
        val rWire = if (rawRadius <= 1.0) rawRadius * min(safeW, safeH) else rawRadius

        val snapshotItems = synchronized(lock) {
            removePreviewLabel(commandId)
            items.toList()
        }
        if (snapshotItems.isEmpty()) {
            return ApplyResult.Ok(count = 0, changed = false)
        }

        // Compute bounding box of eraser stroke once outside lock for O(1) fast rejection.
        val pad = rWire + 18.0
        var eMinX = Double.POSITIVE_INFINITY
        var eMinY = Double.POSITIVE_INFINITY
        var eMaxX = Double.NEGATIVE_INFINITY
        var eMaxY = Double.NEGATIVE_INFINITY
        for ((ex, ey) in ePts) {
            if (ex < eMinX) eMinX = ex
            if (ey < eMinY) eMinY = ey
            if (ex > eMaxX) eMaxX = ex
            if (ey > eMaxY) eMaxY = ey
        }
        eMinX -= pad
        eMinY -= pad
        eMaxX += pad
        eMaxY += pad

        val toRemove = java.util.IdentityHashMap<DrawableItem, Boolean>()
        for (item in snapshotItems) {
            if (itemIntersectsEraserBbox(item, ePts, pad, eMinX, eMinY, eMaxX, eMaxY, safeW, safeH)) {
                toRemove[item] = true
            }
        }
        if (toRemove.isEmpty()) {
            return ApplyResult.Ok(count(), changed = false)
        }
        return synchronized(lock) {
            var removed = 0
            val iter = items.iterator()
            while (iter.hasNext()) {
                if (toRemove.containsKey(iter.next())) {
                    iter.remove()
                    removed += 1
                }
            }
            if (removed > 0) {
                cached = null
                items.indices.forEach { i -> (items[i] as? DrawableItem.Label)?.let { items[i] = hold(it) } }
            }
            ApplyResult.Ok(items.size, changed = removed > 0)
        }
    }

    /**
     * Words written on something drawn are part of the drawing: they stay as long as it does.
     * Words on their own stay for as long as they take to read.
     */
    private fun hold(label: DrawableItem.Label): DrawableItem.Label {
        if (label.streaming) return label
        val (x, y) = toWireSpace(label.at, label.normalized, wireW, wireH)
        val on = items.any { it !is DrawableItem.Label && covers(it, x, y) }
        return when {
            on && label.end != HELD -> label.copy(end = HELD)
            !on && label.end == HELD -> label.copy(end = clock() + LET_GO_MS)
            else -> label
        }
    }

    private fun covers(item: DrawableItem, x: Double, y: Double): Boolean {
        if (item is DrawableItem.Polyline && item.expiresAtMs != null) return false
        val box = item.covers ?: extent(item, wireW, wireH).also { item.covers = it }
        return x >= box[0] - ON_PX && y >= box[1] - ON_PX && x <= box[2] + ON_PX && y <= box[3] + ON_PX
    }

    private fun extent(item: DrawableItem, wireW: Int, wireH: Int): DoubleArray {
        val points = pointsOf(item, wireW, wireH)
        fun radius(r: Double, normalized: Boolean) = if (normalized) r * min(wireW, wireH) else r
        val out = when (item) {
            is DrawableItem.Circle -> radius(item.radius, item.normalizedRadius)
            is DrawableItem.Arc -> radius(item.radius, item.normalizedRadius)
            else -> 0.0
        }
        return doubleArrayOf(points.minOf { it.first } - out, points.minOf { it.second } - out, points.maxOf { it.first } + out, points.maxOf { it.second } + out)
    }

    private fun applyLocked(commandId: String, cmd: SkydiveCommand): ApplyResult {
        return when (cmd) {
            SkydiveCommand.ClearAnnotations -> {
                val had = clearAll()
                ApplyResult.Ok(count = 0, changed = had)
            }
            is SkydiveCommand.DrawRect -> {
                if (!validPoint(cmd.origin) || (cmd.to != null && !validPoint(cmd.to))) {
                    return ApplyResult.Error("malformed_drawing")
                }
                var ox = cmd.origin.x
                var oy = cmd.origin.y
                val normOrigin = isNormalized(cmd.origin) && (cmd.to == null || isNormalized(cmd.to))
                val w: Double
                val h: Double
                val normSize: Boolean
                if (cmd.to != null) {
                    w = abs(cmd.to.x - ox)
                    h = abs(cmd.to.y - oy)
                    ox = min(ox, cmd.to.x)
                    oy = min(oy, cmd.to.y)
                    normSize = normOrigin
                } else if (cmd.size != null) {
                    w = cmd.size.width
                    h = cmd.size.height
                    // Classify size unit independently from origin unit (R10).
                    normSize = w <= 1.0 && h <= 1.0
                } else {
                    w = if (normOrigin) 0.25 else 120.0
                    h = if (normOrigin) 0.08 else 60.0
                    normSize = normOrigin
                }
                if (!validPositive(w) || !validPositive(h)) {
                    return ApplyResult.Error("malformed_drawing")
                }
                val isFill = cmd.kind == "fill"
                val baseColor = parseDrawingColor(cmd.style.color, DEFAULT_COLOR_ARGB)
                val stroke = if (isFill) {
                    cmd.style.stroke?.let { parseDrawingColor(it, baseColor) }
                } else {
                    parseDrawingColor(cmd.style.stroke ?: cmd.style.color, DEFAULT_COLOR_ARGB)
                }
                val fill = cmd.style.fill?.let { parseDrawingColor(it, baseColor) }
                    ?: if (isFill) withAlpha(baseColor, 0x48) else null
                val sw = (cmd.style.width?.toFloat() ?: 3.5f).coerceIn(1f, 24f)
                appendItem(
                    DrawableItem.Rect(
                        id = cmd.id,
                        origin = SkydivePoint(ox, oy),
                        width = w,
                        height = h,
                        normalizedOrigin = normOrigin,
                        normalizedSize = normSize,
                        strokeColor = stroke,
                        fillColor = fill,
                        strokeWidth = sw,
                    ),
                )
                ApplyResult.Ok(items.size, changed = true)
            }
            is SkydiveCommand.DrawCircle -> {
                if (!validPoint(cmd.center) || !validPositive(cmd.radius)) {
                    return ApplyResult.Error("malformed_drawing")
                }
                val normCenter = isNormalized(cmd.center)
                val normRadius = cmd.radius <= 1.0
                val stroke = parseDrawingColor(cmd.style.stroke ?: cmd.style.color, DEFAULT_COLOR_ARGB)
                val fill = cmd.style.fill?.let { parseDrawingColor(it, stroke) }
                val sw = (cmd.style.width?.toFloat() ?: 3.5f).coerceIn(1f, 24f)
                appendItem(
                    DrawableItem.Circle(
                        id = cmd.id,
                        center = cmd.center,
                        radius = cmd.radius,
                        normalizedCenter = normCenter,
                        normalizedRadius = normRadius,
                        strokeColor = stroke,
                        fillColor = fill,
                        strokeWidth = sw,
                    ),
                )
                ApplyResult.Ok(items.size, changed = true)
            }
            is SkydiveCommand.DrawArc -> {
                if (!validPoint(cmd.center) || !validPositive(cmd.radius)) {
                    return ApplyResult.Error("malformed_drawing")
                }
                val normCenter = isNormalized(cmd.center)
                val normRadius = cmd.radius <= 1.0
                val stroke = parseDrawingColor(cmd.style.stroke ?: cmd.style.color, DEFAULT_COLOR_ARGB)
                val sw = (cmd.style.width?.toFloat() ?: 3.5f).coerceIn(1f, 24f)
                val sweep = (cmd.endDegrees - cmd.startDegrees).toFloat().let { if (it == 0f) 180f else it }
                appendItem(
                    DrawableItem.Arc(
                        id = cmd.id,
                        center = cmd.center,
                        radius = cmd.radius,
                        startDegrees = cmd.startDegrees.toFloat(),
                        sweepDegrees = sweep,
                        normalizedCenter = normCenter,
                        normalizedRadius = normRadius,
                        strokeColor = stroke,
                        strokeWidth = sw,
                    ),
                )
                ApplyResult.Ok(items.size, changed = true)
            }
            is SkydiveCommand.DrawAngle -> {
                if (!validPoint(cmd.vertex) ||
                    (cmd.from != null && !validPoint(cmd.from)) ||
                    (cmd.to != null && !validPoint(cmd.to)) ||
                    (cmd.radius != null && !validPositive(cmd.radius))
                ) {
                    return ApplyResult.Error("malformed_drawing")
                }
                val normVertex = isNormalized(cmd.vertex)
                val normRays = (cmd.from == null || isNormalized(cmd.from)) &&
                    (cmd.to == null || isNormalized(cmd.to)) &&
                    normVertex
                val normRadius = cmd.radius?.let { it <= 1.0 } ?: false
                val stroke = parseDrawingColor(cmd.style.stroke ?: cmd.style.color, DEFAULT_COLOR_ARGB)
                val sw = (cmd.style.width?.toFloat() ?: 3.5f).coerceIn(1f, 24f)
                val startDeg = (cmd.startDegrees ?: 0.0).toFloat()
                val rawEnd = cmd.endDegrees ?: (startDeg + 45.0)
                val sweep = (rawEnd - startDeg).toFloat().let { if (it == 0f) 45f else it }
                appendItem(
                    DrawableItem.Angle(
                        id = cmd.id,
                        vertex = cmd.vertex,
                        from = cmd.from,
                        to = cmd.to,
                        radius = cmd.radius,
                        startDegrees = startDeg,
                        sweepDegrees = sweep,
                        normalizedVertex = normVertex,
                        normalizedRays = normRays,
                        normalizedRadius = normRadius,
                        label = cmd.label?.trim()?.take(48)?.takeIf { it.isNotEmpty() },
                        strokeColor = stroke,
                        strokeWidth = sw,
                    ),
                )
                ApplyResult.Ok(items.size, changed = true)
            }
            is SkydiveCommand.DrawLine -> {
                if (!validPoint(cmd.from) || !validPoint(cmd.to)) {
                    return ApplyResult.Error("malformed_drawing")
                }
                val pts = listOf(cmd.from, cmd.to)
                val stroke = parseDrawingColor(cmd.style.stroke ?: cmd.style.color, DEFAULT_COLOR_ARGB)
                val sw = (cmd.style.width?.toFloat() ?: 3.5f).coerceIn(1f, 24f)
                appendItem(
                    DrawableItem.Polyline(
                        id = cmd.id,
                        points = pts,
                        normalized = pts.all(::isNormalized),
                        color = stroke,
                        strokeWidth = sw,
                        tool = "line",
                        arrowEnd = true,
                    ),
                )
                ApplyResult.Ok(items.size, changed = true)
            }
            is SkydiveCommand.DrawPolyline -> {
                val pts = cmd.points
                if (pts.isEmpty() || !pts.all(::validPoint)) {
                    return ApplyResult.Error("malformed_drawing")
                }
                val stroke = parseDrawingColor(cmd.style.stroke ?: cmd.style.color, DEFAULT_COLOR_ARGB)
                val sw = (cmd.style.width?.toFloat() ?: 3.5f).coerceIn(1f, 24f)
                appendItem(
                    DrawableItem.Polyline(
                        id = cmd.id,
                        points = pts,
                        normalized = pts.all(::isNormalized),
                        color = stroke,
                        strokeWidth = sw,
                    ),
                )
                ApplyResult.Ok(items.size, changed = true)
            }
            is SkydiveCommand.DrawPlatter -> {
                if (!validPoint(cmd.at)) return ApplyResult.Error("malformed_drawing")
                val accent = parseDrawingColor(cmd.style.color ?: cmd.style.stroke ?: cmd.style.fill, DEFAULT_COLOR_ARGB)
                val customFill = cmd.style.fill?.let { parseDrawingColor(it, accent) }
                val text = cmd.text?.trim()?.take(MAX_TEXT_CHARS).orEmpty()
                val normOrigin = isNormalized(cmd.at)
                if (text.isNotEmpty()) {
                    val prefSize = cmd.size?.takeIf { validPositive(it.width) && validPositive(it.height) }
                    val normSize = if (prefSize != null) (prefSize.width <= 1.0 && prefSize.height <= 1.0) else normOrigin
                    appendItem(
                        DrawableItem.Label(
                            id = cmd.id,
                            at = cmd.at,
                            text = text,
                            normalized = normOrigin,
                            accentColor = accent,
                            fillColor = customFill,
                            textStyle = cmd.style.textStyle,
                            preferredSize = prefSize,
                            normalizedSize = normSize,
                            isPlatter = true,
                            streaming = false,
                            commandId = commandId,
                            start = clock(),
                        ),
                    )
                } else {
                    val w = cmd.size?.width ?: if (normOrigin) 0.28 else 140.0
                    val h = cmd.size?.height ?: if (normOrigin) 0.06 else 44.0
                    val normSize = if (cmd.size != null) (w <= 1.0 && h <= 1.0) else normOrigin
                    appendItem(
                        DrawableItem.Rect(
                            id = cmd.id,
                            origin = cmd.at,
                            width = w,
                            height = h,
                            normalizedOrigin = normOrigin,
                            normalizedSize = normSize,
                            strokeColor = accent,
                            fillColor = customFill?.let { withAlpha(it, 0xA8) } ?: withAlpha(0xFF17181D.toInt(), 0xD8),
                            strokeWidth = 2.5f,
                        ),
                    )
                }
                ApplyResult.Ok(items.size, changed = true)
            }
            is SkydiveCommand.DrawLabel -> {
                val text = cmd.text.trim().take(MAX_TEXT_CHARS)
                if (!validPoint(cmd.at) || text.isEmpty()) {
                    return ApplyResult.Error("malformed_drawing")
                }
                val accent = parseDrawingColor(cmd.style.color ?: cmd.style.stroke ?: cmd.style.fill, DEFAULT_COLOR_ARGB)
                val customFill = cmd.style.fill?.let { parseDrawingColor(it, accent) }
                appendItem(
                    DrawableItem.Label(
                        id = cmd.id,
                        at = cmd.at,
                        text = text,
                        normalized = isNormalized(cmd.at),
                        accentColor = accent,
                        fillColor = customFill,
                        textStyle = cmd.style.textStyle,
                        streaming = false,
                        commandId = commandId,
                        start = clock(),
                    ),
                )
                ApplyResult.Ok(items.size, changed = true)
            }
            is SkydiveCommand.DrawInk -> applyInkLocked(commandId, cmd)
            else -> ApplyResult.Error("unsupported_drawing")
        }
    }

    private fun applyInkLocked(commandId: String, cmd: SkydiveCommand.DrawInk): ApplyResult {
        when (cmd.gesture) {
            "lift", "move", "hold", "on", "off" -> return ApplyResult.Ok(items.size, changed = false)
            "copy", "cut", "paste" -> return ApplyResult.Error("unsupported_drawing")
            "stroke", "down" -> Unit
            else -> return ApplyResult.Error("unsupported_drawing")
        }
        val tool = cmd.tool.trim().lowercase(Locale.ROOT)
        if (tool == "bg" || tool == "selection") {
            return ApplyResult.Error("unsupported_drawing")
        }
        val color = parseDrawingColor(cmd.color, DEFAULT_COLOR_ARGB)
        if (tool == "text1" || tool == "text" || tool == "label") {
            val text = cmd.text?.trim()?.take(MAX_TEXT_CHARS).orEmpty()
            if (text.isEmpty()) return ApplyResult.Error("malformed_drawing")
            val pts = cmd.points
            if (pts.isEmpty()) {
                // Forgiving fallback: unanchored text ink routes smoothly to caption instead of failing.
                return finishCaption(commandId, text, SkydiveCommandStyle(color = cmd.color))
            }
            if (!pts.all(::validPoint)) return ApplyResult.Error("malformed_drawing")
            val anchor = pts.first()
            appendItem(
                DrawableItem.Label(
                    id = cmd.id,
                    at = anchor,
                    text = text,
                    normalized = isNormalized(anchor),
                    accentColor = color,
                    streaming = false,
                    commandId = commandId,
                    start = clock(),
                    written = true,
                ),
            )
            return ApplyResult.Ok(items.size, changed = true)
        }
        val pts = cmd.points
        if (pts.isEmpty() || !pts.all(::validPoint)) {
            return ApplyResult.Error("malformed_drawing")
        }
        val normalizedTool = when (tool) {
            "highlighter", "marker" -> "pen2"
            "dashed", "dash" -> "pen3"
            "arrow" -> "pen"
            "laser", "pointer" -> "laser"
            else -> tool
        }
        val arrowEnd = tool == "arrow"
        val laserExpiry = if (normalizedTool == "laser") clock() + LASER_TTL_MS else null
        if (normalizedTool == "pen" || normalizedTool == "laser" || normalizedTool in PEN_TOOLS) {
            val sw = (cmd.size?.toFloat() ?: 4.0f).coerceIn(1.5f, 24f)
            appendItem(
                DrawableItem.Polyline(
                    id = cmd.id,
                    points = pts,
                    normalized = pts.all(::isNormalized),
                    color = color,
                    strokeWidth = sw,
                    tool = normalizedTool,
                    arrowEnd = arrowEnd,
                    expiresAtMs = laserExpiry,
                ),
            )
            return ApplyResult.Ok(items.size, changed = true)
        }
        return ApplyResult.Error("unsupported_drawing")
    }

    private fun appendItem(item: DrawableItem) {
        cached = null
        if (item is DrawableItem.Label) {
            val normText = SkydiveCaptionDeduper.normalize(item.text)
            val existingDup = items.lastOrNull {
                it is DrawableItem.Label &&
                    ((!item.commandId.isNullOrEmpty() && it.commandId == item.commandId) ||
                        it.at == item.at ||
                        (!item.id.isNullOrEmpty() && it.id == item.id) ||
                        (normText.isNotEmpty() &&
                            SkydiveCaptionDeduper.normalize(it.text) == normText && near(it.at, item.at) &&
                            item.start - it.start <= SkydiveCaptionDeduper.DEFAULT_WINDOW_MS))
            } as? DrawableItem.Label
            if (existingDup != null) {
                items.remove(existingDup)
                // Keep original start when identical text refreshes or streaming preview finalizes in-place.
                val sameCommand = !item.commandId.isNullOrEmpty() && existingDup.commandId == item.commandId
                val sameText = SkydiveCaptionDeduper.normalize(existingDup.text) == normText && normText.isNotEmpty()
                val refreshed = if (sameCommand || sameText) {
                    item.copy(
                        start = existingDup.start,
                        end = item.start + readingTime(item.text, item.isPlatter),
                    )
                } else {
                    item
                }
                items.addLast(hold(refreshed))
                return
            }
        }
        if (!item.id.isNullOrEmpty()) {
            items.removeAll { it.id == item.id }
        }
        if (item is DrawableItem.Label) {
            items.addLast(hold(item))
            return
        }
        items.addLast(item)
        // What is already written there belongs to it now; what was on the one it replaces may not.
        for (i in items.indices) (items[i] as? DrawableItem.Label)?.let { items[i] = hold(it) }
    }

    private fun pointsOf(item: DrawableItem, wireW: Int, wireH: Int): List<Pair<Double, Double>> = when (item) {
        is DrawableItem.Polyline -> item.points.map { toWireSpace(it, item.normalized, wireW, wireH) }
        is DrawableItem.Label -> listOf(toWireSpace(item.at, item.normalized, wireW, wireH))
        is DrawableItem.Circle -> listOf(toWireSpace(item.center, item.normalizedCenter, wireW, wireH))
        is DrawableItem.Arc -> listOf(toWireSpace(item.center, item.normalizedCenter, wireW, wireH))
        is DrawableItem.Angle -> buildList {
            add(toWireSpace(item.vertex, item.normalizedVertex, wireW, wireH))
            item.from?.let { add(toWireSpace(it, item.normalizedRays, wireW, wireH)) }
            item.to?.let { add(toWireSpace(it, item.normalizedRays, wireW, wireH)) }
        }
        is DrawableItem.Rect -> {
            val (ox, oy) = toWireSpace(item.origin, item.normalizedOrigin, wireW, wireH)
            val rw = if (item.normalizedSize) item.width * wireW else item.width
            val rh = if (item.normalizedSize) item.height * wireH else item.height
            listOf(ox to oy, (ox + rw) to oy, (ox + rw) to (oy + rh), ox to (oy + rh), (ox + rw / 2) to (oy + rh / 2))
        }
    }

    private fun itemIntersectsEraserBbox(
        item: DrawableItem,
        eraserPts: List<Pair<Double, Double>>,
        hitDist: Double,
        eMinX: Double,
        eMinY: Double,
        eMaxX: Double,
        eMaxY: Double,
        wireW: Int,
        wireH: Int,
    ): Boolean {
        val itemPts = pointsOf(item, wireW, wireH)
        // Fast bounding-box reject before quadratic distance scan.
        var iMinX = Double.POSITIVE_INFINITY
        var iMinY = Double.POSITIVE_INFINITY
        var iMaxX = Double.NEGATIVE_INFINITY
        var iMaxY = Double.NEGATIVE_INFINITY
        for ((ix, iy) in itemPts) {
            if (ix < iMinX) iMinX = ix
            if (iy < iMinY) iMinY = iy
            if (ix > iMaxX) iMaxX = ix
            if (iy > iMaxY) iMaxY = iy
        }
        if (iMaxX < eMinX || iMinX > eMaxX || iMaxY < eMinY || iMinY > eMaxY) {
            return false
        }
        for ((ix, iy) in itemPts) {
            for ((ex, ey) in eraserPts) {
                if (hypot(ix - ex, iy - ey) <= hitDist) return true
            }
        }
        return false
    }

    companion object {
        internal fun readingTime(text: String, isPlatter: Boolean = false): Long =
            if (isPlatter || text.length > 100) {
                (3_600L + min(text.length, 200) * 52L).coerceIn(3_600L, 14_000L)
            } else {
                2_800L + min(text.length, 100) * 62L
            }

        /** The same words a little way off are one note being corrected; further off they are two notes. */
        private fun near(a: SkydivePoint, b: SkydivePoint): Boolean {
            val reach = if (isNormalized(a) && isNormalized(b)) 0.08 else 48.0
            return abs(a.x - b.x) <= reach && abs(a.y - b.y) <= reach
        }

        /** [DrawableItem.Label.end] of words that are part of a drawing. */
        const val HELD = Long.MAX_VALUE
        private const val LET_GO_MS = 900L

        /** This near a shape, in the stream's pixels, is on it. */
        private const val ON_PX = 14.0
        const val STREAMING_CALLOUT_TIMEOUT_MS = 10_000L
        const val LASER_TTL_MS = 2_200L
        const val MAX_TEXT_CHARS = SkydiveEvents.MAX_TEXT_CHARS
        const val MAX_ERASER_POINTS = SkydiveEvents.MAX_ERASER_POINTS
        const val DEFAULT_COLOR_ARGB: Int = 0xFF38BDF8.toInt()
        private val PEN_TOOLS = setOf("pen", "pen2", "pen3", "pen4", "pen5", "pen6", "pen7")

        fun isNormalized(pt: SkydivePoint): Boolean =
            pt.x in 0.0..1.0 && pt.y in 0.0..1.0

        fun validPoint(pt: SkydivePoint): Boolean =
            pt.x.isFinite() && pt.y.isFinite() && abs(pt.x) <= 1_000_000.0 && abs(pt.y) <= 1_000_000.0

        fun validPositive(v: Double): Boolean = v.isFinite() && v > 0.0 && v <= 1_000_000.0

        fun toWireSpace(pt: SkydivePoint, normalized: Boolean, wireW: Int, wireH: Int): Pair<Double, Double> =
            if (normalized) (pt.x * wireW) to (pt.y * wireH) else pt.x to pt.y

        fun mapToView(
            pt: SkydivePoint,
            normalized: Boolean,
            wireW: Int,
            wireH: Int,
            viewW: Float,
            viewH: Float,
        ): Pair<Float, Float> {
            if (viewW <= 0f || viewH <= 0f) return 0f to 0f
            return if (normalized) {
                (pt.x.toFloat() * viewW) to (pt.y.toFloat() * viewH)
            } else {
                val sx = if (wireW > 0) viewW / wireW.toFloat() else 1f
                val sy = if (wireH > 0) viewH / wireH.toFloat() else 1f
                (pt.x.toFloat() * sx) to (pt.y.toFloat() * sy)
            }
        }

        fun mapRadiusToView(
            radius: Double,
            normalizedRadius: Boolean,
            wireW: Int,
            wireH: Int,
            viewW: Float,
            viewH: Float,
        ): Float {
            if (viewW <= 0f || viewH <= 0f) return 0f
            return if (normalizedRadius) {
                radius.toFloat() * min(viewW, viewH)
            } else {
                val scale = if (wireW > 0 && wireH > 0) {
                    min(viewW / wireW.toFloat(), viewH / wireH.toFloat())
                } else {
                    1f
                }
                radius.toFloat() * scale
            }
        }

        fun withAlpha(argb: Int, alpha: Int): Int =
            ((alpha.coerceIn(0, 255)) shl 24) or (argb and 0x00FFFFFF)

        fun parseDrawingColor(raw: String?, fallback: Int = DEFAULT_COLOR_ARGB): Int {
            val s = raw?.trim()?.lowercase(Locale.ROOT).orEmpty()
            if (s.isEmpty()) return fallback
            return when (s) {
                "none", "transparent" -> 0x00000000
                "red" -> 0xFFEF4444.toInt()
                "orange" -> 0xFFF97316.toInt()
                "yellow" -> 0xFFEAB308.toInt()
                "green" -> 0xFF22C55E.toInt()
                "cyan" -> 0xFF06B6D4.toInt()
                "blue" -> 0xFF3B82F6.toInt()
                "purple" -> 0xFFA855F7.toInt()
                "pink" -> 0xFFEC4899.toInt()
                "white", "primary" -> 0xFFFFFFFF.toInt()
                "black" -> 0xFF000000.toInt()
                "gray", "grey", "secondary" -> 0xFF9CA3AF.toInt()
                else -> parseHexColor(s) ?: fallback
            }
        }

        private fun parseHexColor(hex: String): Int? {
            if (!hex.startsWith("#")) return null
            val digits = hex.substring(1)
            fun spread(n: Int) = (n shl 4) or n
            return try {
                when (digits.length) {
                    3 -> {
                        val v = digits.toInt(16)
                        val r = spread((v shr 8) and 0xF)
                        val g = spread((v shr 4) and 0xF)
                        val b = spread(v and 0xF)
                        (0xFF shl 24) or (r shl 16) or (g shl 8) or b
                    }
                    4 -> {
                        val v = digits.toInt(16)
                        val r = spread((v shr 12) and 0xF)
                        val g = spread((v shr 8) and 0xF)
                        val b = spread((v shr 4) and 0xF)
                        val a = spread(v and 0xF)
                        (a shl 24) or (r shl 16) or (g shl 8) or b
                    }
                    6 -> (0xFF shl 24) or digits.toInt(16)
                    8 -> {
                        // CSS #RRGGBBAA -> Android ARGB
                        val v = digits.toLong(16)
                        val r = ((v shr 24) and 0xFF).toInt()
                        val g = ((v shr 16) and 0xFF).toInt()
                        val b = ((v shr 8) and 0xFF).toInt()
                        val a = (v and 0xFF).toInt()
                        (a shl 24) or (r shl 16) or (g shl 8) or b
                    }
                    else -> null
                }
            } catch (_: NumberFormatException) {
                null
            }
        }
    }
}

/**
 * Full-screen transparent, strictly touch-passthrough Canvas overlay for Skydive screen drawings
 * (`Rect`/`Box`/`Fill`, `Circle`, `Arc`, `Line`, `Polyline`, `Ink`, `Platter`, `Label`, and
 * streaming `label_text` previews). Never consumes touch or keyboard focus.
 */
class SkydiveAnnotationOverlay(
    private val host: SkydiveOverlayHost,
    private val onCountChanged: (Int) -> Unit = {},
) {
    private companion object {
        /** A little more than the pointer ever takes; a touch does not hang on a drawing. */
        const val LEAD_MS = 320L
    }

    private val main = Handler(Looper.getMainLooper())
    internal val store = SkydiveAnnotationStore()

    @Volatile private var wireW: Int = 480
    @Volatile private var wireH: Int = 1056
    private var foreground = false
    private var feedback: SkydiveScreenFeedback? = null
    private var attachedWm: WindowManager? = null
    @Volatile private var canvasView: SkydiveAnnotationCanvas? = null
    @Volatile private var passThroughId = -1

    fun isPassThroughWindow(id: Int): Boolean = id >= 0 && id == passThroughId

    fun count(): Int = store.count()

    fun attach(streamWidth: Int, streamHeight: Int, foreground: Boolean) {
        if (streamWidth > 0) wireW = streamWidth
        if (streamHeight > 0) wireH = streamHeight
        main.post {
            this.foreground = foreground
            attachOnMain()
        }
    }

    fun updateStreamSize(streamWidth: Int, streamHeight: Int) {
        if (streamWidth > 0) wireW = streamWidth
        if (streamHeight > 0) wireH = streamHeight
        feedback?.let { it.post(it::redraw) }
    }

    fun previewStroke(update: SkydivePreviewUpdate) {
        main.post { canvasView?.stroke?.append(update, wireW, wireH, store.now()) }
    }

    fun endStroke(id: String?, commit: Boolean = false) {
        main.post {
            val view = canvasView ?: return@post
            if (view.stroke.clear(id) && commit) view.ink.settleNext = true
        }
    }

    fun setStreaming(on: Boolean) {
        main.post {
            if (!on) canvasView?.stroke?.clear()
            feedback?.setStreaming(on)
        }
    }

    fun setAsking(on: Boolean) {
        main.post { feedback?.asking = on }
    }

    fun showPointer(action: ResolvedAction, width: Int, height: Int) {
        main.post { feedback?.show(action, width, height) }
    }

    /** Takes the pointer to where [action] touches and returns once it is there, or about time it was. */
    fun leadPointer(action: ResolvedAction, width: Int, height: Int) {
        val there = CountDownLatch(1)
        main.post { feedback?.show(action, width, height, there::countDown) ?: there.countDown() }
        try {
            there.await(LEAD_MS, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
    }

    fun clearPointer() {
        main.post { feedback?.pointer?.clear() }
    }

    fun upsertStreamingCallout(
        commandId: String,
        at: SkydivePoint,
        text: String,
        accentColor: Int = SkydiveAnnotationStore.DEFAULT_COLOR_ARGB,
        textStyle: String? = null,
        isPlatter: Boolean = false,
        fillColor: Int? = null,
        size: SkydiveSize? = null,
    ) {
        val changed = store.upsertStreamingCallout(commandId, at, text, accentColor, textStyle, isPlatter, fillColor, size)
        if (changed) {
            main.post {
                if (canvasView == null) attachOnMain()
                feedback?.redraw()
            }
        }
    }

    fun cancelStreamingCallout(commandId: String) {
        if (store.cancelStreamingCallout(commandId)) {
            main.post { feedback?.redraw() }
        }
    }

    internal fun applyCommand(commandId: String, cmd: SkydiveCommand): SkydiveAnnotationStore.ApplyResult {
        val result = store.applyCommand(commandId, cmd, wireW, wireH)
        if (result is SkydiveAnnotationStore.ApplyResult.Ok && result.changed) {
            main.post {
                if (canvasView == null && (store.count() > 0 || store.snapshot().second != null)) attachOnMain()
                feedback?.redraw()
            }
        }
        return result
    }

    fun updateSubtitle(
        commandId: String?,
        text: String,
        streaming: Boolean,
        accentColor: Int? = null,
        textStyle: String? = null,
    ) {
        main.post {
            if (feedback == null) attachOnMain()
            feedback?.words?.caption(commandId, text, streaming, accentColor, textStyle)
        }
    }

    fun cancelSubtitle(commandId: String? = null) {
        main.post {
            feedback?.words?.cancelCaption(commandId)
        }
    }

    fun setPreviewLabel(commandId: String, text: String) {
        updateSubtitle(commandId, text, streaming = true)
    }

    fun removePreviewLabel(commandId: String) {
        cancelSubtitle(commandId)
    }

    /** Clears page shapes and anchored callouts without disturbing active bottom subtitles. */
    fun clearDrawingsOnly() {
        endStroke(null)
        if (store.clearAll()) {
            main.post { feedback?.redraw() }
        }
    }

    fun clearAll() {
        endStroke(null)
        main.post { feedback?.words?.cancelCaption() }
        if (store.clearAll()) {
            main.post { feedback?.redraw() }
        }
    }

    fun detach() {
        store.clearAll()
        main.post {
            feedback?.words?.cancelCaption()
            detachOnMain()
        }
    }

    private fun attachOnMain() {
        if (canvasView != null) {
            feedback?.redraw()
            return
        }
        for (target in host.resolveTargets()) {
            val stream = { wireW to wireH }
            val words = SkydiveWords(target.windowContext, store, stream)
            val view = SkydiveAnnotationCanvas(target.windowContext, store, stream) {
                onCountChanged(store.count())
                words.invalidate()
            }
            val params = WindowManager.LayoutParams(
                WindowManager.LayoutParams.MATCH_PARENT,
                WindowManager.LayoutParams.MATCH_PARENT,
                target.windowType,
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                    WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
                PixelFormat.TRANSLUCENT,
            ).apply {
                gravity = Gravity.TOP or Gravity.START
                // Android 12+ checks the opacity of the whole application window for pass-through.
                if (Build.VERSION.SDK_INT >= 31 && type == WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY) {
                    val input = target.windowContext.getSystemService(Context.INPUT_SERVICE) as InputManager
                    alpha = input.maximumObscuringOpacityForTouch
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                }
                preferHighestRefreshRate(target.windowContext)
            }
            val layer = SkydiveScreenFeedback(view, words, target.windowManager, foreground)
            val added = runCatching {
                target.windowManager.addView(layer, params)
                true
            }.getOrDefault(false)
            if (added) {
                feedback = layer
                attachedWm = target.windowManager
                canvasView = view
                view.post {
                    if (canvasView !== view || !view.isAttachedToWindow) return@post
                    val node = view.createAccessibilityNodeInfo() ?: return@post
                    passThroughId = node.windowId
                    @Suppress("DEPRECATION")
                    if (Build.VERSION.SDK_INT < 33) node.recycle()
                }
                return
            }
        }
    }

    private fun detachOnMain() {
        passThroughId = -1
        val view = feedback ?: canvasView
        feedback = null
        val wm = attachedWm
        canvasView = null
        attachedWm = null
        if (view != null && wm != null) {
            runCatching { wm.removeViewImmediate(view) }
        }
    }
}
