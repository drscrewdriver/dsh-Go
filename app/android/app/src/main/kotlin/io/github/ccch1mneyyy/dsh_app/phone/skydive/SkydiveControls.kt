package io.github.ccch1mneyyy.dsh_app.phone.skydive

import io.github.ccch1mneyyy.dsh_app.phone.SafetyRules
import io.github.ccch1mneyyy.dsh_app.phone.a11y.Box
import io.github.ccch1mneyyy.dsh_app.phone.a11y.ElementKind
import io.github.ccch1mneyyy.dsh_app.phone.a11y.ProtectedPages
import io.github.ccch1mneyyy.dsh_app.phone.a11y.ScreenFormat
import io.github.ccch1mneyyy.dsh_app.phone.a11y.UiNode
import io.github.ccch1mneyyy.dsh_app.phone.a11y.UiWindow
import io.github.ccch1mneyyy.dsh_app.phone.a11y.WindowKind
import io.github.ccch1mneyyy.dsh_app.phone.a11y.secretFieldBounds

/** A single display's actionable surface. Never retain the native tree or the contents of editors. */
internal class SkydiveControls private constructor(
    val pkg: String,
    val geometry: GeometrySnapshot,
    private val windowId: Int,
    private val targets: List<Target>,
    private val occlusions: List<Box>,
) {
    private data class Target(
        val label: String, val bounds: Box, val enabled: Boolean, val checked: Boolean?,
        val editable: Boolean, val focused: Boolean, val canInset: Boolean,
    )

    fun changedSince(other: SkydiveControls): Boolean =
        pkg != other.pkg || windowId != other.windowId || targets != other.targets

    private fun available(target: Target): Boolean {
        val box = target.bounds
        return target.enabled && occlusions.none { it.contains(box.centerX, box.centerY) } &&
            targets.none { it !== target && it.bounds.contains(box.centerX, box.centerY) }
    }

    fun findText(query: String): ResolvedAction.Tap? {
        val text = query.trim()
        if (text.isEmpty()) return null
        val exact = targets.filter { it.label.equals(text, ignoreCase = true) }
        val match = if (exact.isNotEmpty()) exact.singleOrNull()
            else targets.singleOrNull { it.label.contains(text, ignoreCase = true) }
        val box = match?.takeIf(::available)?.bounds ?: return null
        return ResolvedAction.Tap(box.centerX, box.centerY)
    }

    /** Compensate only for video-pixel rounding at an unambiguous button edge. Never snap across a gap. */
    fun refine(tap: ResolvedAction.Tap): ResolvedAction.Tap {
        val target = targets.singleOrNull { it.bounds.contains(tap.x, tap.y) } ?: return tap
        if (!target.canInset || !available(target)) return tap
        val b = target.bounds
        val dx = minOf((geometry.videoW + geometry.wireW - 1) / geometry.wireW, (b.width - 1) / 2)
        val dy = minOf((geometry.videoH + geometry.wireH - 1) / geometry.wireH, (b.height - 1) / 2)
        val x = tap.x.coerceIn(b.left + dx, b.right - 1 - dx)
        val y = tap.y.coerceIn(b.top + dy, b.bottom - 1 - dy)
        if (x == tap.x && y == tap.y) return tap
        if (occlusions.any { it.intersectsSegment(tap.x, tap.y, x, y) } ||
            targets.any { it !== target && it.bounds.intersectsSegment(tap.x, tap.y, x, y) }) return tap
        return ResolvedAction.Tap(x, y)
    }

    // Avoid hints like "On" for "Contacts" and "Off" for "Office".
    private fun mentioned(text: String, label: String): Boolean {
        fun word(c: Char?) = c != null && c.code < 128 && c.isLetterOrDigit()
        var start = text.indexOf(label, ignoreCase = true)
        while (start >= 0) {
            if (!(word(label.first()) && word(text.getOrNull(start - 1))) &&
                !(word(label.last()) && word(text.getOrNull(start + label.length)))) return true
            start = text.indexOf(label, start + 1, ignoreCase = true)
        }
        return false
    }

    fun hint(instruction: String): String? {
        val toWire = GeometrySnapshot(geometry.videoW, geometry.videoH, geometry.wireW, geometry.wireH)
        val matches = targets.filter { t ->
            t.label.length in 2..24 && mentioned(instruction, t.label) &&
                t.label.all { it.isLetterOrDigit() || it in " -_." } &&
                targets.count { it.label.equals(t.label, ignoreCase = true) } == 1 && available(t)
        }
        val tips = matches.filterNot { t ->
            matches.any { it.label.length > t.label.length && it.label.contains(t.label, ignoreCase = true) }
        }.take(4).map { t ->
            val (x, y) = toWire.mapPoint(t.bounds.centerX.toDouble(), t.bounds.centerY.toDouble())
            val state = when {
                t.checked != null -> " checked=" + t.checked
                t.editable -> " focused=" + t.focused
                else -> ""
            }
            "\"${t.label}\"@($x,$y)$state"
        }
        if (tips.isEmpty()) return null
        return "[Visible controls, use only if still on screen: " + tips.joinToString(", ") + "]"
    }

    companion object {
        fun from(window: UiWindow, geometry: GeometrySnapshot, occlusions: List<Box> = emptyList()): SkydiveControls? {
            val pkg = window.packageName ?: return null
            val root = window.root ?: return null
            val windows = listOf(window)
            fun foreign(n: UiNode): Boolean =
                (n.packageName != null && n.packageName != pkg) || n.children.any(::foreign)
            if (window.kind != WindowKind.APP || foreign(root) || secretFieldBounds(windows).isNotEmpty()) return null
            val titles = listOfNotNull(window.title) + ProtectedPages.titleTexts(root, geometry.videoH)
            if (ProtectedPages.isProtected(pkg, titles)) return null
            val screen = window.bounds.intersect(Box(0, 0, geometry.videoW, geometry.videoH))
            val targets = ScreenFormat.index(windows).mapNotNull { row ->
                val e = row.element
                if (e.kind == ElementKind.LIST || !(e.clickable || e.editable || e.checkable)) return@mapNotNull null
                val box = e.bounds.intersect(screen)
                if (box.isEmpty) return@mapNotNull null
                val label = e.dispatchIdentity?.label ?: e.label
                val secret = e.secret || e.password || SafetyRules.isSecret(label, e.viewId)
                // l10n:keep ScreenFormat role
                val button = e.role == "按钮" || e.dispatchIdentity?.checked != null
                Target(if (secret) "" else label, box, e.enabled && !secret, e.dispatchIdentity?.checked,
                    e.editable, e.focused, button && !e.editable && !secret && e.sensitiveWord == null && box == e.bounds)
            }
            return SkydiveControls(pkg, geometry, window.id, targets, occlusions)
        }
    }
}
