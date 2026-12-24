package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.view.KeyEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import io.github.ccch1mneyyy.dsh_app.phone.SafetyRules
import io.github.ccch1mneyyy.dsh_app.phone.a11y.PhoneA11yService
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.pow

/** Main-screen injection only. Display-scoped text targets are resolved before dispatch. */
class SkydiveA11yExecutor(private val appContext: Context) {

    data class ExecResult(val ok: Boolean, val errorCode: String? = null, val detail: String? = null)

    private val main = Handler(Looper.getMainLooper())
    private val gestureThread = HandlerThread("dsh-skydive-a11y").apply { start() }
    private val gestureHandler = Handler(gestureThread.looper)
    private val restoreExecutor by lazy {
        Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "dsh-skydive-a11y-clip").apply { isDaemon = true }
        }
    }
    private val pasteGen = AtomicLong(0)
    private val dragLock = Any()
    private val dragPoints = ArrayList<Pair<Int, Int>>()

    fun isConnected(): Boolean = PhoneA11yService.isConnected()

    fun close() {
        synchronized(dragLock) { dragPoints.clear() }
        runCatching { gestureThread.quitSafely() }
    }

    /** Returns the top-most application or full-screen system window package on the main display. */
    fun foregroundPackage(physW: Int, physH: Int): String? {
        val service = PhoneA11yService.instance ?: return null
        val screenArea = (physW.toLong() * physH.toLong()).coerceAtLeast(1L)
        val windows = runCatching { service.windows }.getOrNull()
        if (!windows.isNullOrEmpty()) {
            val rect = Rect()
            try {
                for (w in windows.sortedByDescending { it.layer }) {
                    if (w.type != AccessibilityWindowInfo.TYPE_APPLICATION &&
                        w.type != AccessibilityWindowInfo.TYPE_SYSTEM
                    ) continue
                    w.getBoundsInScreen(rect)
                    val interW = (minOf(rect.right, physW) - maxOf(rect.left, 0)).coerceAtLeast(0)
                    val interH = (minOf(rect.bottom, physH) - maxOf(rect.top, 0)).coerceAtLeast(0)
                    val share = (interW.toLong() * interH.toLong()).toDouble() / screenArea.toDouble()
                    if (share <= 0.0) continue
                    if (w.type == AccessibilityWindowInfo.TYPE_SYSTEM && share < 0.5) continue
                    val root = runCatching { w.root }.getOrNull()
                        ?: (if (w.isActive || w.isFocused) runCatching { service.rootInActiveWindow }.getOrNull() else null)
                        ?: continue
                    try {
                        val pkg = root.packageName?.toString()
                        if (!pkg.isNullOrBlank()) return pkg
                    } finally {
                        releaseNode(root)
                    }
                }
            } finally {
                @Suppress("DEPRECATION")
                if (Build.VERSION.SDK_INT < 33) windows.forEach { runCatching { it.recycle() } }
            }
        }
        val activeRoot = runCatching { service.rootInActiveWindow }.getOrNull() ?: return null
        return try {
            activeRoot.packageName?.toString()
        } finally {
            releaseNode(activeRoot)
        }
    }

    fun execute(
        action: ResolvedAction,
        physW: Int,
        physH: Int,
        safetyGuard: SkydiveSafetyGuard,
        allowSettings: Boolean,
    ): ExecResult {
        val service = PhoneA11yService.instance
            ?: return ExecResult(false, "a11y_disconnected", "accessibility service not connected")
        return when (action) {
            is ResolvedAction.Tap -> {
                val x = action.x.coerceIn(0, (physW - 1).coerceAtLeast(1)).toFloat()
                val y = action.y.coerceIn(0, (physH - 1).coerceAtLeast(1)).toFloat()
                val path = Path().apply { moveTo(x, y) }
                val ok = dispatchStroke(service, GestureDescription.Builder()
                    .addStroke(GestureDescription.StrokeDescription(path, 0L, 55L)).build(), 55L)
                if (ok) ExecResult(true) else ExecResult(false, "gesture_cancelled")
            }
            is ResolvedAction.LongPress -> {
                val x = action.x.coerceIn(0, (physW - 1).coerceAtLeast(1)).toFloat()
                val y = action.y.coerceIn(0, (physH - 1).coerceAtLeast(1)).toFloat()
                val dur = action.durationMs.coerceIn(100L, 10_000L)
                val path = Path().apply { moveTo(x, y) }
                val ok = dispatchStroke(service, GestureDescription.Builder()
                    .addStroke(GestureDescription.StrokeDescription(path, 0L, dur)).build(), dur)
                if (ok) ExecResult(true) else ExecResult(false, "gesture_cancelled")
            }
            is ResolvedAction.TouchDown -> {
                synchronized(dragLock) {
                    dragPoints.clear()
                    dragPoints += action.x to action.y
                }
                ExecResult(true)
            }
            is ResolvedAction.TouchMove -> {
                synchronized(dragLock) {
                    if (dragPoints.size < MAX_DRAG_POINTS) {
                        val pt = action.x to action.y
                        if (dragPoints.lastOrNull() != pt) dragPoints += pt
                    }
                }
                ExecResult(true)
            }
            is ResolvedAction.TouchUp -> {
                val pts = synchronized(dragLock) {
                    val last = action.x to action.y
                    if (dragPoints.isEmpty()) dragPoints += last
                    else if (dragPoints.last() != last) dragPoints += last
                    val copy = ArrayList(dragPoints)
                    dragPoints.clear()
                    copy
                }
                val path = Path().apply {
                    val first = pts.first()
                    moveTo(
                        first.first.coerceIn(0, (physW - 1).coerceAtLeast(1)).toFloat(),
                        first.second.coerceIn(0, (physH - 1).coerceAtLeast(1)).toFloat(),
                    )
                    for (i in 1 until pts.size) {
                        val p = pts[i]
                        lineTo(
                            p.first.coerceIn(0, (physW - 1).coerceAtLeast(1)).toFloat(),
                            p.second.coerceIn(0, (physH - 1).coerceAtLeast(1)).toFloat(),
                        )
                    }
                }
                val dur = (pts.size * 24L).coerceIn(120L, 700L)
                val ok = dispatchStroke(service, GestureDescription.Builder()
                    .addStroke(GestureDescription.StrokeDescription(path, 0L, dur)).build(), dur)
                if (ok) ExecResult(true) else ExecResult(false, "gesture_cancelled")
            }
            is ResolvedAction.Swipe -> {
                val maxX = (physW - 1).coerceAtLeast(1)
                val maxY = (physH - 1).coerceAtLeast(1)
                val x0 = action.x0.coerceIn(0, maxX)
                val y0 = action.y0.coerceIn(0, maxY)
                val x1 = action.x1.coerceIn(0, maxX)
                val y1 = action.y1.coerceIn(0, maxY)
                val dur = action.durationMs.coerceIn(60L, 3_000L)
                val path = Path().apply {
                    moveTo(x0.toFloat(), y0.toFloat())
                    if (action.easeOut && (x0 != x1 || y0 != y1)) {
                        val segs = 12
                        for (i in 1..segs) {
                            val t = i.toDouble() / segs.toDouble()
                            val ease = 1.0 - (1.0 - t).pow(3.0)
                            lineTo((x0 + (x1 - x0) * ease).toFloat(), (y0 + (y1 - y0) * ease).toFloat())
                        }
                    } else if (x0 != x1 || y0 != y1) {
                        lineTo(x1.toFloat(), y1.toFloat())
                    }
                }
                val ok = if (action.settleHoldMs > 0L && Build.VERSION.SDK_INT >= 26) {
                    val holdMs = action.settleHoldMs.coerceIn(20L, 400L)
                    val moveStroke = GestureDescription.StrokeDescription(path, 0L, dur, true)
                    val moved = dispatchStroke(
                        service,
                        GestureDescription.Builder().addStroke(moveStroke).build(),
                        dur,
                    )
                    if (!moved) {
                        false
                    } else {
                        val holdPath = Path().apply { moveTo(x1.toFloat(), y1.toFloat()) }
                        val holdStroke = moveStroke.continueStroke(holdPath, 0L, holdMs, false)
                        dispatchStroke(
                            service,
                            GestureDescription.Builder().addStroke(holdStroke).build(),
                            holdMs,
                        )
                    }
                } else {
                    dispatchStroke(
                        service,
                        GestureDescription.Builder()
                            .addStroke(GestureDescription.StrokeDescription(path, 0L, dur)).build(),
                        dur,
                    )
                }
                if (ok) ExecResult(true) else ExecResult(false, "gesture_cancelled")
            }
            is ResolvedAction.Pinch -> {
                val maxX = (physW - 1).coerceAtLeast(1).toFloat()
                val maxY = (physH - 1).coerceAtLeast(1).toFloat()
                val cy = action.cy.toFloat().coerceIn(0f, maxY)
                val dur = action.durationMs.coerceIn(120L, 600L)
                val startHalf = action.startHalfSpan.coerceAtLeast(4f)
                val endHalf = action.endHalfSpan.coerceAtLeast(4f)
                val f0 = Path().apply {
                    moveTo((action.cx - startHalf).coerceIn(0f, maxX), cy)
                    lineTo((action.cx - endHalf).coerceIn(0f, maxX), cy)
                }
                val f1 = Path().apply {
                    moveTo((action.cx + startHalf).coerceIn(0f, maxX), cy)
                    lineTo((action.cx + endHalf).coerceIn(0f, maxX), cy)
                }
                val desc = GestureDescription.Builder()
                    .addStroke(GestureDescription.StrokeDescription(f0, 0L, dur))
                    .addStroke(GestureDescription.StrokeDescription(f1, 0L, dur))
                    .build()
                val ok = dispatchStroke(service, desc, dur)
                if (ok) ExecResult(true) else ExecResult(false, "gesture_cancelled")
            }
            is ResolvedAction.SystemGesture -> {
                val global = when (action.name.trim().lowercase()) {
                    "back", "back_right", "back_left" -> AccessibilityService.GLOBAL_ACTION_BACK
                    "home" -> AccessibilityService.GLOBAL_ACTION_HOME
                    "recents", "overview", "multitask" -> AccessibilityService.GLOBAL_ACTION_RECENTS
                    "notifications", "notification", "shade" -> AccessibilityService.GLOBAL_ACTION_NOTIFICATIONS
                    else -> return ExecResult(false, "invalid_gesture", action.name)
                }
                if (service.performGlobalAction(global)) ExecResult(true)
                else ExecResult(false, "global_action_failed")
            }
            is ResolvedAction.Key -> executeKey(service, action.keyCode)
            is ResolvedAction.Text -> executeText(service, action.text, safetyGuard.allowSecretFields)
            is ResolvedAction.TapText -> ExecResult(false, "unresolved_target")
            is ResolvedAction.LaunchApp -> launchApp(action.app, safetyGuard, allowSettings)
            is ResolvedAction.Sleep -> {
                val ms = action.ms.coerceIn(0L, 30_000L)
                if (ms > 0L) {
                    try {
                        Thread.sleep(ms)
                    } catch (_: InterruptedException) {
                        Thread.currentThread().interrupt()
                        return ExecResult(false, "cancelled")
                    }
                }
                ExecResult(true)
            }
            is ResolvedAction.Hover, ResolvedAction.Stop, ResolvedAction.NoOp -> ExecResult(true)
        }
    }

    private fun executeKey(service: AccessibilityService, keyCode: Int): ExecResult {
        if (keyCode == SkydiveSafetyGuard.KEYCODE_SLEEP || keyCode == SkydiveSafetyGuard.KEYCODE_POWER) {
            return ExecResult(false, "safety_blocked", "forbidden key")
        }
        return when (keyCode) {
            KeyEvent.KEYCODE_BACK -> if (service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK)) {
                ExecResult(true)
            } else ExecResult(false, "global_action_failed")
            KeyEvent.KEYCODE_HOME -> if (service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)) {
                ExecResult(true)
            } else ExecResult(false, "global_action_failed")
            KeyEvent.KEYCODE_ENTER -> {
                val node = findFocusedInput(service) ?: return ExecResult(false, "no_focused_input")
                try {
                    if (Build.VERSION.SDK_INT >= 30 &&
                        node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
                    ) {
                        ExecResult(true)
                    } else {
                        ExecResult(false, "ime_enter_unsupported")
                    }
                } finally {
                    releaseNode(node)
                }
            }
            KeyEvent.KEYCODE_DEL -> {
                val node = findFocusedInput(service) ?: return ExecResult(false, "no_focused_input")
                try {
                    if (!node.isEditable || node.isPassword) return ExecResult(false, "delete_unsupported")
                    editFocusedText(node, insertion = null)
                } finally {
                    releaseNode(node)
                }
            }
            KeyEvent.KEYCODE_PASTE -> {
                val node = findFocusedInput(service) ?: return ExecResult(false, "no_focused_input")
                try {
                    if (node.performAction(AccessibilityNodeInfo.ACTION_PASTE)) ExecResult(true)
                    else ExecResult(false, "paste_failed")
                } finally {
                    releaseNode(node)
                }
            }
            else -> ExecResult(false, "unsupported_key", "keyCode=$keyCode")
        }
    }

    private fun executeText(service: AccessibilityService, text: String, allowSecretFields: Boolean): ExecResult {
        if (text.isEmpty()) return ExecResult(true)
        val node = findFocusedInput(service) ?: return ExecResult(false, "no_focused_input")
        try {
            if (node.isPassword || SafetyRules.isSecret(bestLabel(node), node.viewIdResourceName)) {
                if (!allowSecretFields) return ExecResult(false, "safety_blocked", "secret_field")
                // Never read a secret back for edit verification or use the shared clipboard.
                val args = Bundle().apply {
                    putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
                }
                return if (node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) ExecResult(true)
                else ExecResult(false, "set_text_failed")
            }
            if (node.isEditable && node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_SET_TEXT }) {
                // A rejected action can still have reached the editor. Never replay it via paste.
                return editFocusedText(node, text)
            }
            if (node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_PASTE }) {
                val myGen = pasteGen.incrementAndGet()
                val previous = runOnMainSync {
                    val cm = appContext.getSystemService(ClipboardManager::class.java)
                    val old = runCatching { cm.primaryClip }.getOrNull()
                    cm.setPrimaryClip(ClipData.newPlainText("dsh_skydive", text))
                    old
                }
                val pasted = node.performAction(AccessibilityNodeInfo.ACTION_PASTE)
                if (previous != null) {
                    restoreExecutor.schedule({
                        if (pasteGen.get() == myGen) {
                            main.post {
                                runCatching {
                                    appContext.getSystemService(ClipboardManager::class.java).setPrimaryClip(previous)
                                }
                            }
                        }
                    }, 250L, TimeUnit.MILLISECONDS)
                }
                return if (pasted) ExecResult(true) else ExecResult(false, "paste_failed")
            }
            return ExecResult(false, "text_unsupported")
        } finally {
            releaseNode(node)
        }
    }

    private fun editFocusedText(node: AccessibilityNodeInfo, insertion: String?): ExecResult {
        fun currentText() = if (Build.VERSION.SDK_INT >= 26 && node.isShowingHintText) ""
            else node.text?.toString().orEmpty()
        val before = currentText()
        val edit = SkydiveTextEdit.plan(before, node.textSelectionStart, node.textSelectionEnd, insertion)
            ?: return ExecResult(false, "invalid_selection")
        if (edit.value != before) {
            val args = Bundle().apply {
                putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, edit.value)
            }
            val accepted = node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
            val failure = if (insertion == null) "delete_failed" else "text_failed"
            // One same-node readback can resolve a false acknowledgement without another write.
            val refreshed = runCatching { node.refresh() }.getOrDefault(false)
            if (!refreshed || node.isPassword || currentText() != edit.value) {
                // A stale or app-formatted value cannot disprove an accepted insertion.
                return if (accepted) ExecResult(true) else ExecResult(false, failure)
            }
        } else if (insertion == null) {
            return ExecResult(true)
        }
        // SET_TEXT normally places the caret at the end, even after editing in the middle.
        if (node.isFocused && (node.textSelectionStart != edit.caret || node.textSelectionEnd != edit.caret) &&
            node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_SET_SELECTION }
        ) {
            val selection = Bundle().apply {
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, edit.caret)
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, edit.caret)
            }
            runCatching { node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, selection) }
        }
        return ExecResult(true)
    }

    private fun launchApp(
        query: String,
        safetyGuard: SkydiveSafetyGuard,
        allowSettings: Boolean,
    ): ExecResult {
        val pm = appContext.packageManager
        val trimmed = query.trim()
        if (trimmed.isEmpty()) return ExecResult(false, "invalid_arguments")

        var resolvedPkg: String? = null
        var launchIntent: Intent? = null

        if (PACKAGE_REGEX.matches(trimmed)) {
            pm.getLaunchIntentForPackage(trimmed)?.let {
                resolvedPkg = trimmed
                launchIntent = it
            }
        }
        if (launchIntent == null) {
            for (pkg in SkydiveAppAliases.resolve(trimmed)) {
                pm.getLaunchIntentForPackage(pkg)?.let {
                    resolvedPkg = pkg
                    launchIntent = it
                    break
                }
            }
        }
        if (launchIntent == null) {
            val mainIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
            val apps = runCatching { pm.queryIntentActivities(mainIntent, 0) }.getOrDefault(emptyList())
            val needle = trimmed.lowercase()
            var containsPkg: String? = null
            for (info in apps) {
                val pkg = info.activityInfo?.packageName ?: continue
                val label = runCatching { info.loadLabel(pm).toString() }.getOrDefault("").trim().lowercase()
                if (label == needle || pkg.lowercase() == needle) {
                    pm.getLaunchIntentForPackage(pkg)?.let {
                        resolvedPkg = pkg
                        launchIntent = it
                    }
                    break
                }
                if (containsPkg == null && (label.contains(needle) || pkg.lowercase().contains(needle))) {
                    containsPkg = pkg
                }
            }
            if (launchIntent == null && containsPkg != null) {
                pm.getLaunchIntentForPackage(containsPkg)?.let {
                    resolvedPkg = containsPkg
                    launchIntent = it
                }
            }
        }

        val pkg = resolvedPkg ?: return ExecResult(false, "app_not_found", trimmed)
        val intent = launchIntent ?: return ExecResult(false, "app_not_found", trimmed)
        val verdict = safetyGuard.checkPackage(pkg, allowSettings)
        if (verdict is SkydiveSafetyGuard.Verdict.Block) {
            return ExecResult(false, "safety_blocked", verdict.rule)
        }
        return try {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            appContext.startActivity(intent)
            ExecResult(true, detail = pkg)
        } catch (e: Exception) {
            ExecResult(false, "launch_failed", e.message)
        }
    }

    private fun dispatchStroke(service: AccessibilityService, desc: GestureDescription, durationMs: Long): Boolean {
        val latch = CountDownLatch(1)
        var completed = false
        val dispatched = service.dispatchGesture(
            desc,
            object : AccessibilityService.GestureResultCallback() {
                override fun onCompleted(gestureDescription: GestureDescription?) {
                    completed = true
                    latch.countDown()
                }
                override fun onCancelled(gestureDescription: GestureDescription?) {
                    latch.countDown()
                }
            },
            gestureHandler,
        )
        if (!dispatched) return false
        return try {
            latch.await(durationMs + 2_000L, TimeUnit.MILLISECONDS) && completed
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
    }

    private fun findFocusedInput(service: AccessibilityService): AccessibilityNodeInfo? {
        runCatching { service.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) }.getOrNull()?.let { return it }
        val root = runCatching { service.rootInActiveWindow }.getOrNull() ?: return null
        return try {
            root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        } finally {
            releaseNode(root)
        }
    }

    private fun <T> runOnMainSync(block: () -> T): T? {
        if (Looper.myLooper() == Looper.getMainLooper()) return runCatching(block).getOrNull()
        val task = FutureTask(block)
        if (!main.post(task)) return null
        return runCatching { task.get(2_000L, TimeUnit.MILLISECONDS) }.getOrNull()
    }

    private fun bestLabel(node: AccessibilityNodeInfo): String {
        val text = if (Build.VERSION.SDK_INT >= 26 && node.isShowingHintText) ""
        else node.text?.toString().orEmpty().trim()
        if (text.isNotEmpty()) return text
        val desc = node.contentDescription?.toString().orEmpty().trim()
        if (desc.isNotEmpty()) return desc
        return if (Build.VERSION.SDK_INT >= 26) node.hintText?.toString().orEmpty().trim() else ""
    }

    @Suppress("DEPRECATION")
    private fun releaseNode(node: AccessibilityNodeInfo) {
        if (Build.VERSION.SDK_INT < 33) runCatching { node.recycle() }
    }

    companion object {
        private const val MAX_DRAG_POINTS = 64
        private val PACKAGE_REGEX = Regex("[a-zA-Z][a-zA-Z0-9_]*(\\.[a-zA-Z0-9_]+)+")
    }
}
