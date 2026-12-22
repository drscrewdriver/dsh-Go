package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.ColorFilter
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.util.TypedValue
import android.view.Choreographer
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowInsets
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import io.github.ccch1mneyyy.dsh_app.R
import io.github.ccch1mneyyy.dsh_app.i18n.AppStrings
import io.github.ccch1mneyyy.dsh_app.pet.SafeArea
import io.github.ccch1mneyyy.dsh_app.phone.a11y.CapsulePlacement
import io.github.ccch1mneyyy.dsh_app.phone.a11y.IslandStage
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayMotion
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayPalette
import io.github.ccch1mneyyy.dsh_app.phone.a11y.dp
import io.github.ccch1mneyyy.dsh_app.phone.a11y.dpf
import io.github.ccch1mneyyy.dsh_app.theme.ThemeAccent
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * The capsule over the app Skydive is working in: what it is doing, and the way to stop it. Everything
 * else — a reply, clearing the marks, a question to answer — opens out of the same surface.
 */
class SkydiveHudOverlay(
    private val host: SkydiveOverlayHost,
    private val callbacks: Callbacks,
) {
    interface Callbacks {
        fun onToggleMicMute()
        fun onSendText(text: String, onResult: (Boolean) -> Unit)
        fun onClearAnnotations()
        fun onResolveConfirm(commandId: String, approved: Boolean)
        fun onStop()
    }

    private val main = Handler(Looper.getMainLooper())

    private var wm: WindowManager? = null
    private var layoutParams: WindowManager.LayoutParams? = null
    @Volatile private var rootView: HudIsland? = null
    private var stage: IslandStage? = null
    val isShowing: Boolean get() = rootView != null
    private var finishExit: Runnable? = null
    private lateinit var palette: OverlayPalette

    private var sideKey: HudKey? = null
    private var replyPanel: LinearLayout? = null
    private var replyInput: EditText? = null
    private var sendKey: HudKey? = null
    private var detailView: TextView? = null
    private var clearView: TextView? = null
    private var askPanel: LinearLayout? = null
    private var prompt: HudPrompt? = null

    private var phase = SkydiveController.PHASE_STARTING
    private var statusHint: String? = null
    private var voiceEnabled = false
    private var micMuted = false
    private var drawingCount = 0
    private var taskTitle: String? = null
    private var topPackage: String? = null
    private var appLabel: String? = null
    private var actionsExecuted = 0

    private var replyExpanded = false
    private var imeSeenVisibleForReply = false
    private var sendFailed = false
    private var pendingConfirmId: String? = null
    private var pendingConfirmPrompt: String? = null

    /** Where the person left it: a panel that needs the room moves it, closing brings it back. */
    private var homeY = 0
    private var dock = 0.5f

    private val dragSpringX = SpringValue(spec = SpringSpec.SNAPPY, positionEpsilon = 0.75f, velocityEpsilon = 8f)
    private var dragBounds: HudBounds? = null
    private var dragLastNanos = 0L
    private var dragStepping = false
    private val stepDragSpring: Choreographer.FrameCallback = object : Choreographer.FrameCallback {
        override fun doFrame(frameTimeNanos: Long) {
            dragStepping = false
            val view = rootView ?: return
            val params = layoutParams ?: return
            val bounds = dragBounds ?: return
            val dt = if (dragLastNanos > 0L) {
                ((frameTimeNanos - dragLastNanos).coerceIn(1_000_000L, 50_000_000L)) / 1_000_000_000f
            } else {
                0.0083f
            }
            dragLastNanos = frameTimeNanos
            val moving = dragSpringX.step(dt)
            moveOnMain(bounds, params.width, dragSpringX.value.roundToInt(), params.y)
            if (moving && view.isAttachedToWindow) {
                dragStepping = true
                Choreographer.getInstance().postFrameCallback(this)
            } else {
                dragLastNanos = 0L
                dragBounds = null
                view.setHighRefreshHint(false)
            }
        }
    }

    fun show(initialPhase: String, voice: Boolean, initialMicMuted: Boolean) {
        main.post {
            phase = initialPhase
            statusHint = null
            voiceEnabled = voice
            micMuted = initialMicMuted
            drawingCount = 0
            taskTitle = null
            topPackage = null
            appLabel = null
            actionsExecuted = 0
            replyExpanded = false
            pendingConfirmId = null
            pendingConfirmPrompt = null
            attachOnMain()
            renderOnMain()
        }
    }

    fun updatePhase(nextPhase: String, statusHint: String? = null) {
        main.post {
            phase = nextPhase
            this.statusHint = statusHint
            renderOnMain()
        }
    }

    fun updateVoiceState(enabled: Boolean, muted: Boolean) {
        main.post {
            voiceEnabled = enabled
            micMuted = muted
            renderOnMain()
        }
    }

    fun updateFocus(title: String?) {
        val clean = title?.trim()?.takeIf { it.isNotEmpty() }
        main.post {
            if (taskTitle == clean) return@post
            taskTitle = clean
            renderFocusOnly()
        }
    }

    fun updateTelemetry(topPackage: String?, appLabel: String?, actionsExecuted: Int) {
        main.post {
            if (this.topPackage == topPackage && this.appLabel == appLabel && this.actionsExecuted == actionsExecuted) return@post
            this.topPackage = topPackage
            this.appLabel = appLabel
            this.actionsExecuted = actionsExecuted
            renderFocusOnly()
        }
    }

    fun updateDrawingCount(count: Int) {
        main.post {
            if (drawingCount == count) return@post
            drawingCount = count
            renderFocusOnly()
        }
    }

    fun showConfirm(commandId: String, prompt: String) {
        main.post {
            pendingConfirmId = commandId
            pendingConfirmPrompt = prompt
            attachOnMain()
            if (replyExpanded) collapseQuickReplyOnMain() else renderOnMain()
        }
    }

    fun hideConfirm(commandId: String? = null) {
        main.post {
            if (pendingConfirmId != null && (commandId == null || pendingConfirmId == commandId)) {
                pendingConfirmId = null
                pendingConfirmPrompt = null
                renderOnMain()
            }
        }
    }

    fun detach() {
        main.post { detachOnMain() }
    }

    private fun attachOnMain() {
        if (rootView != null) return
        finishExit?.run()
        for (target in host.resolveTargets()) {
            val ctx = target.windowContext
            palette = OverlayPalette.island(ThemeAccent.notificationColor(ctx))
            val root = buildRootView(ctx)
            val bounds = visibleScreenBounds(ctx, target.windowManager)
            root.cap = minOf(bounds.width, ctx.dp(MAX_WIDTH_DP))
            val params = WindowManager.LayoutParams(
                root.frameWidth(),
                WindowManager.LayoutParams.WRAP_CONTENT,
                target.windowType,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                    WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                    WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH,
                PixelFormat.TRANSLUCENT,
            ).apply {
                gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
                x = bounds.centerOffset
                y = bounds.top + ctx.dp(4)
                softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                }
                preferHighestRefreshRate(ctx)
            }

            val window = IslandStage(ctx, root, shadowRoom = ctx.dp(28), touch = root::touchBounds)
            if (runCatching { window.attach(target.windowManager, params) }.isFailure) continue

            wm = target.windowManager
            stage = window
            layoutParams = params
            rootView = root
            homeY = params.y
            dock = 0.5f
            root.onSettled = ::placeOnMain
            installWindowInsetsAndLayoutGuards(root)
            root.enter()
            return
        }
    }

    private fun detachOnMain() {
        hideKeyboardOnMain()
        cancelDragSpring()
        val view = rootView
        replyExpanded = false
        pendingConfirmId = null
        pendingConfirmPrompt = null
        rootView = null
        if (view != null) dismiss(view)
        stage = null
        wm = null
        layoutParams = null
        sideKey = null
        replyPanel = null
        replyInput = null
        sendKey = null
        detailView = null
        clearView = null
        askPanel = null
        prompt = null
    }

    private fun dismiss(view: HudIsland) {
        val manager = wm ?: return
        val window = stage ?: return
        val params = layoutParams ?: return
        view.animate().cancel()
        val remove = Runnable {
            finishExit = null
            view.animate().cancel()
            runCatching { manager.removeViewImmediate(window) }
        }
        if (!view.isShown || !OverlayMotion.on()) return remove.run()
        params.flags = params.flags or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        if (runCatching { window.update(params) }.isFailure) return remove.run()
        finishExit = remove
        view.leave(remove)
    }

    private fun buildRootView(ctx: Context): HudIsland {
        val c = palette
        val island = HudContainerLayout(
            context = ctx,
            palette = c,
            onBackPressed = ::collapseQuickReplyOnMain,
            onOutsideTouch = { collapseQuickReplyOnMain() },
            onConfigChanged = { main.post { placeOnMain() } },
        )
        island.title.setOnClickListener { if (pendingConfirmId == null) setReplyExpandedOnMain(!replyExpanded) }
        installDragGesture(island.title)

        sideKey = HudKey(ctx, HudKey.Kind.REPLY, c) {
            if (voiceEnabled) callbacks.onToggleMicMute() else setReplyExpandedOnMain(!replyExpanded)
        }.also { island.addKey(it, 40) }
        island.addKey(
            HudKey(ctx, HudKey.Kind.STOP, c, callbacks::onStop).apply {
                contentDescription = AppStrings.get(ctx, R.string.overlay_stop)
            },
            44,
        )
        replyPanel = buildReplyPanel(ctx, c).also(island::addPanel)
        askPanel = buildAskPanel(ctx, c).also(island::addPanel)
        return island
    }

    /** Where it is and what it has done, the marks to clear, and a line to write. */
    private fun buildReplyPanel(ctx: Context, c: OverlayPalette): LinearLayout {
        val column = column(ctx).apply { setPadding(ctx.dp(8), 0, ctx.dp(8), ctx.dp(8)) }
        fun caption() = TextView(ctx).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            includeFontPadding = false
            isSingleLine = true
            ellipsize = TextUtils.TruncateAt.END
            gravity = Gravity.CENTER_VERTICAL
        }
        val status = row(ctx).apply { setPadding(ctx.dp(8), 0, 0, 0) }
        detailView = caption().apply {
            setTextColor(c.faint)
            status.addView(this, LinearLayout.LayoutParams(0, ctx.dp(32), 1f))
        }
        clearView = caption().apply {
            text = AppStrings.get(ctx, R.string.skydive_hud_clear)
            setTextColor(c.accent)
            setPadding(ctx.dp(10), 0, ctx.dp(10), 0)
            background = RippleDrawable(ColorStateList.valueOf(c.ripple), null, pill(ctx, c.ink, 16f))
            setOnClickListener { callbacks.onClearAnnotations() }
            status.addView(this, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, ctx.dp(32)))
        }
        column.addView(status)

        val field = row(ctx).apply { background = pill(ctx, c.field, 20f) }
        replyInput = BackInterceptEditText(ctx, ::collapseQuickReplyOnMain).apply {
            hint = AppStrings.get(ctx, R.string.skydive_hud_draft)
            setHintTextColor(c.faint)
            setTextColor(c.ink)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f)
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_SEND or EditorInfo.IME_FLAG_NO_EXTRACT_UI
            background = null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                // Some systems tint the caret black, which is lost on this surface.
                textCursorDrawable = object : GradientDrawable() {
                    override fun setTintList(tint: ColorStateList?) {}
                    override fun setColorFilter(filter: ColorFilter?) {}
                }.apply {
                    setColor(c.accent)
                    setSize(ctx.dp(2), 0)
                }
            }
            setPadding(ctx.dp(16), ctx.dp(9), ctx.dp(4), ctx.dp(9))
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEND || actionId == EditorInfo.IME_ACTION_DONE) {
                    submitReplyOnMain()
                    true
                } else {
                    false
                }
            }
            field.addView(this, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        }
        sendKey = HudKey(ctx, HudKey.Kind.SEND, c, ::submitReplyOnMain).apply {
            contentDescription = AppStrings.get(ctx, R.string.overlay_send)
            field.addView(this, LinearLayout.LayoutParams(ctx.dp(40), ctx.dp(40)))
        }
        column.addView(field)
        return column
    }

    private fun buildAskPanel(ctx: Context, c: OverlayPalette) = column(ctx).apply {
        setPadding(ctx.dp(10), ctx.dp(2), ctx.dp(10), ctx.dp(10))
        prompt = HudPrompt(ctx, c).also {
            addView(it, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                setMargins(ctx.dp(8), 0, ctx.dp(8), ctx.dp(14))
            })
        }
        addView(row(ctx).apply {
            fun answer(label: Int, fill: Int, ink: Int, approved: Boolean, share: Float) {
                val button = HudButton(ctx, AppStrings.get(ctx, label), fill, ink, c.ripple).apply {
                    setOnClickListener { resolveConfirm(approved) }
                }
                addView(button, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, share).apply {
                    if (approved) marginStart = ctx.dp(8)
                })
            }
            answer(R.string.skydive_hud_deny, c.tonal, c.ink, approved = false, share = 1f)
            answer(R.string.skydive_hud_allow, c.accent, c.onAccent, approved = true, share = 1.7f)
        })
    }

    private fun resolveConfirm(approved: Boolean) {
        val id = pendingConfirmId ?: return
        if (Build.VERSION.SDK_INT >= 30) {
            rootView?.performHapticFeedback(if (approved) HapticFeedbackConstants.CONFIRM else HapticFeedbackConstants.REJECT)
        }
        pendingConfirmId = null
        pendingConfirmPrompt = null
        renderOnMain()
        callbacks.onResolveConfirm(id, approved)
    }

    private fun column(ctx: Context) = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }

    private fun row(ctx: Context) = LinearLayout(ctx).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
    }

    private fun pill(ctx: Context, fill: Int, radiusDp: Float) = GradientDrawable().apply {
        cornerRadius = ctx.dpf(radiusDp)
        setColor(fill)
    }

    private fun hudStrings(ctx: Context) = HudFocusFormatter.Strings(
        waitingConfirm = AppStrings.get(ctx, R.string.skydive_hud_waiting),
        safetyPaused = AppStrings.get(ctx, R.string.skydive_hud_paused),
        reconnecting = AppStrings.get(ctx, R.string.skydive_hud_reconnecting),
        connecting = AppStrings.get(ctx, R.string.skydive_hud_connecting),
        steps = { count -> AppStrings.get(ctx, R.string.skydive_hud_steps, count) },
    )

    private fun currentFocusState() = HudFocusFormatter.State(
        phase = phase,
        statusHint = statusHint,
        pendingConfirm = pendingConfirmId != null,
        voiceEnabled = voiceEnabled,
        micMuted = micMuted,
        taskTitle = taskTitle,
        topPackage = topPackage,
        appLabel = appLabel,
        actionsExecuted = actionsExecuted,
    )

    private fun renderOnMain() {
        val island = rootView ?: return
        val ctx = island.context
        val asking = pendingConfirmId != null
        sideKey?.apply {
            // One key beside stop: the microphone while talking, otherwise the way to write.
            kind = if (voiceEnabled) HudKey.Kind.MIC else HudKey.Kind.REPLY
            visibility = if (asking && !voiceEnabled) View.GONE else View.VISIBLE
            isSelected = if (voiceEnabled) micMuted else replyExpanded
            contentDescription = AppStrings.get(ctx, when {
                voiceEnabled -> if (micMuted) R.string.skydive_hud_unmute else R.string.skydive_hud_mute
                replyExpanded -> R.string.overlay_collapse
                else -> R.string.skydive_hud_reply
            })
        }
        if (asking) prompt?.show(pendingConfirmPrompt?.ifBlank { null } ?: AppStrings.get(ctx, R.string.skydive_hud_confirm))
        island.show(if (asking) askPanel else if (replyExpanded) replyPanel else null)
        renderFocusOnly()
    }

    private fun renderFocusOnly() {
        val island = rootView ?: return
        val strings = hudStrings(island.context)
        val state = currentFocusState()
        val focus = HudFocusFormatter.format(state, strings)
        island.indicator.mode = focus.indicator
        if (island.title.show(focus.primary)) {
            island.title.contentDescription = focus.primary
            island.requestLayout()
        }
        val detail = if (sendFailed) AppStrings.get(island.context, R.string.skydive_hud_failed) else HudFocusFormatter.detail(state, strings)
        detailView?.text = detail
        detailView?.setTextColor(if (sendFailed) palette.danger else palette.faint)
        clearView?.visibility = if (drawingCount > 0) View.VISIBLE else View.GONE
        (detailView?.parent as? View)?.visibility = if (detail.isEmpty() && drawingCount == 0) View.GONE else View.VISIBLE
        placeOnMain()
    }

    private fun collapseQuickReplyOnMain(): Boolean {
        if (!replyExpanded) return false
        setReplyExpandedOnMain(false)
        return true
    }

    private fun setReplyExpandedOnMain(expanded: Boolean) {
        if (replyExpanded == expanded) return
        replyExpanded = expanded
        imeSeenVisibleForReply = false
        sendFailed = false
        if (!expanded) hideKeyboardOnMain()
        updateFocusableFlagOnMain(focusable = expanded)
        renderOnMain()
        val edit = replyInput ?: return
        if (expanded) {
            edit.post {
                if (edit !== replyInput || !replyExpanded) return@post
                edit.requestFocus()
                val imm = edit.context.getSystemService(InputMethodManager::class.java)
                imm?.showSoftInput(edit, InputMethodManager.SHOW_IMPLICIT)
            }
        }
    }

    private fun installWindowInsetsAndLayoutGuards(root: View) {
        if (Build.VERSION.SDK_INT >= 30) {
            root.setOnApplyWindowInsetsListener { _, insets ->
                if (replyExpanded) {
                    val imeVisible = insets.isVisible(WindowInsets.Type.ime())
                    if (imeVisible) {
                        imeSeenVisibleForReply = true
                    } else if (imeSeenVisibleForReply) {
                        collapseQuickReplyOnMain()
                    }
                }
                placeOnMain()
                insets
            }
        }
        root.addOnLayoutChangeListener { _, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
            val oldW = oldRight - oldLeft
            val oldH = oldBottom - oldTop
            val newW = right - left
            val newH = bottom - top
            if (newW != oldW || newH != oldH) {
                placeOnMain()
            }
        }
    }

    private fun placeOnMain() {
        val view = rootView ?: return
        val params = layoutParams ?: return
        val manager = wm ?: return
        val ctx = view.context
        val bounds = visibleScreenBounds(ctx, manager)
        view.cap = minOf(bounds.width, ctx.dp(MAX_WIDTH_DP))
        prompt?.availableHeight = (bounds.bottom - bounds.top - ctx.dp(44 + 70)).coerceAtLeast(ctx.dp(40))
        val width = view.frameWidth()
        // A release still springing to its edge keeps its own x.
        moveOnMain(bounds, width, if (dragBounds != null) params.x else bounds.xAt(dock, width), homeY)
        view.dock = dock
        view.fromBottom = homeY + view.height > bounds.bottom
    }

    private fun moveOnMain(bounds: HudBounds, width: Int, x: Int, y: Int) {
        val view = rootView ?: return
        val params = layoutParams ?: return
        val window = stage ?: return
        val safeX = bounds.clampX(x, width)
        val safeY = bounds.clampY(y, view.height)
        if (params.x == safeX && params.y == safeY && params.width == width) return
        params.x = safeX
        params.y = safeY
        params.width = width
        runCatching { window.update(params) }
    }

    private fun visibleScreenBounds(ctx: Context, manager: WindowManager): HudBounds {
        val margin = ctx.dp(8)
        if (Build.VERSION.SDK_INT >= 30) {
            val metrics = runCatching { manager.currentWindowMetrics }.getOrNull()
            if (metrics != null) {
                val rect = metrics.bounds
                val sys = metrics.windowInsets.getInsetsIgnoringVisibility(
                    WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
                )
                val imeBottom = metrics.windowInsets.getInsets(WindowInsets.Type.ime()).bottom
                return HudBounds(
                    width = rect.width() - sys.left - sys.right - 2 * margin,
                    centerOffset = (sys.left - sys.right) / 2,
                    top = sys.top + ctx.dp(4),
                    bottom = rect.height() - maxOf(sys.bottom, imeBottom) - margin,
                )
            }
        }
        val dm = ctx.resources.displayMetrics
        return HudBounds(
            width = dm.widthPixels - 2 * margin,
            centerOffset = 0,
            top = ctx.dp(32),
            bottom = dm.heightPixels - ctx.dp(44),
        )
    }

    private fun submitReplyOnMain() {
        val edit = replyInput ?: return
        val send = sendKey ?: return
        val draft = edit.text.toString()
        val text = draft.trim()
        if (!replyExpanded || text.isEmpty() || !send.isEnabled) return
        sendFailed = false
        send.isEnabled = false
        send.alpha = 0.5f
        callbacks.onSendText(text) { ok ->
            main.post {
                if (replyInput !== edit) return@post
                send.isEnabled = true
                send.alpha = 1f
                if (edit.text.toString() != draft) return@post
                if (ok) {
                    edit.setText("")
                    collapseQuickReplyOnMain()
                } else {
                    sendFailed = true
                    renderFocusOnly()
                }
            }
        }
    }

    private fun updateFocusableFlagOnMain(focusable: Boolean) {
        val window = stage ?: return
        val params = layoutParams ?: return
        params.flags = if (focusable) {
            params.flags and WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE.inv()
        } else {
            params.flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        }
        runCatching { window.update(params) }
    }

    private fun hideKeyboardOnMain() {
        val edit = replyInput ?: return
        edit.clearFocus()
        val imm = edit.context.getSystemService(InputMethodManager::class.java)
        runCatching { imm?.hideSoftInputFromWindow(edit.windowToken, 0) }
    }

    private fun cancelDragSpring() {
        if (dragStepping) {
            Choreographer.getInstance().removeFrameCallback(stepDragSpring)
            dragStepping = false
        }
        dragLastNanos = 0L
        dragBounds = null
        rootView?.setHighRefreshHint(false)
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun installDragGesture(handle: View) {
        val slop = ViewConfiguration.get(handle.context).scaledTouchSlop
        var downRawX = 0f
        var downRawY = 0f
        var startX = 0
        var startY = 0
        var dragging = false
        var bounds: HudBounds? = null
        var tracker: VelocityTracker? = null

        fun recycleTracker() {
            tracker?.recycle()
            tracker = null
        }

        handle.setOnTouchListener { v, ev ->
            val params = layoutParams ?: return@setOnTouchListener false
            val manager = wm ?: return@setOnTouchListener false
            // Track raw screen coordinates so VelocityTracker measures true screen-space speed.
            val rawEvent = MotionEvent.obtain(ev)
            rawEvent.setLocation(ev.rawX, ev.rawY)
            try {
                when (ev.actionMasked) {
                    MotionEvent.ACTION_DOWN -> {
                        cancelDragSpring()
                        recycleTracker()
                        tracker = VelocityTracker.obtain().apply { addMovement(rawEvent) }
                        downRawX = ev.rawX
                        downRawY = ev.rawY
                        startX = params.x
                        startY = params.y
                        dragging = false
                        bounds = visibleScreenBounds(v.context, manager)
                    }
                    MotionEvent.ACTION_MOVE -> {
                        tracker?.addMovement(rawEvent)
                        val dx = ev.rawX - downRawX
                        val dy = ev.rawY - downRawY
                        if (!dragging && (abs(dx) > slop || abs(dy) > slop)) dragging = true
                        if (dragging) {
                            bounds?.let {
                                moveOnMain(it, params.width, startX + dx.roundToInt(), startY + dy.roundToInt())
                                homeY = params.y
                                dock = it.dockOf(params.x, params.width)
                            }
                        }
                    }
                    MotionEvent.ACTION_UP -> {
                        tracker?.addMovement(rawEvent)
                        tracker?.computeCurrentVelocity(1000, 3_500f)
                        val vx = tracker?.xVelocity ?: 0f
                        recycleTracker()
                        bounds?.let { area ->
                            if (dragging) settleDrag(area, params, vx) else v.performClick()
                        }
                        bounds = null
                    }
                    MotionEvent.ACTION_CANCEL, MotionEvent.ACTION_POINTER_DOWN -> {
                        recycleTracker()
                        bounds = null
                    }
                }
            } finally {
                rawEvent.recycle()
            }
            true
        }
    }

    private fun settleDrag(bounds: HudBounds, params: WindowManager.LayoutParams, velocityPxPerSec: Float) {
        val target = bounds.settleX(params.x, params.width, velocityPxPerSec)
        dock = bounds.dockOf(target, params.width)
        if (target == params.x && abs(velocityPxPerSec) < 120f) return
        if (!OverlayMotion.on()) {
            moveOnMain(bounds, params.width, target, params.y)
            return
        }
        val view = rootView ?: return
        cancelDragSpring()
        dragBounds = bounds
        dragSpringX.snapTo(params.x.toFloat())
        dragSpringX.setTarget(target.toFloat(), initialVelocity = velocityPxPerSec.coerceIn(-2_800f, 2_800f))
        dragLastNanos = 0L
        dragStepping = true
        view.setHighRefreshHint(true)
        Choreographer.getInstance().postFrameCallback(stepDragSpring)
    }

    private class HudContainerLayout(
        context: Context,
        palette: OverlayPalette,
        private val onBackPressed: () -> Boolean,
        private val onOutsideTouch: () -> Unit,
        private val onConfigChanged: () -> Unit,
    ) : HudIsland(context, palette) {
        override fun dispatchKeyEvent(event: KeyEvent): Boolean {
            if (event.keyCode == KeyEvent.KEYCODE_BACK && event.action == KeyEvent.ACTION_UP) {
                if (onBackPressed()) return true
            }
            return super.dispatchKeyEvent(event)
        }

        @SuppressLint("ClickableViewAccessibility")
        override fun onTouchEvent(event: MotionEvent): Boolean {
            if (event.actionMasked == MotionEvent.ACTION_OUTSIDE) {
                onOutsideTouch()
                return true
            }
            return super.onTouchEvent(event)
        }

        override fun onConfigurationChanged(newConfig: Configuration) {
            super.onConfigurationChanged(newConfig)
            onConfigChanged()
        }
    }

    private class BackInterceptEditText(
        context: Context,
        private val onBackPressed: () -> Boolean,
    ) : EditText(context) {
        override fun onKeyPreIme(keyCode: Int, event: KeyEvent): Boolean {
            if (keyCode == KeyEvent.KEYCODE_BACK && event.action == KeyEvent.ACTION_UP) {
                if (onBackPressed()) return true
            }
            return super.onKeyPreIme(keyCode, event)
        }
    }

    private companion object {
        const val MAX_WIDTH_DP = 336
    }
}

/** TOP + CENTER_HORIZONTAL uses a centre-relative x and an absolute y. */
internal data class HudBounds(val width: Int, val centerOffset: Int, val top: Int, val bottom: Int) {
    fun settleX(x: Int, viewWidth: Int, velocityPxPerSec: Float = 0f): Int {
        // CapsulePlacement uses left offsets in the safe area. Our window is centre-relative.
        val area = SafeArea(width, bottom, 0, top, 0, 0)
        val middle = (width - viewWidth) / 2
        val anchor = CapsulePlacement.anchorFor(x - centerOffset + middle, viewWidth, area, 0, velocityPxPerSec)
        return clampX(CapsulePlacement.capsuleLeft(anchor, area, viewWidth, 0) - middle + centerOffset, viewWidth)
    }

    /** 0 at the left edge, 0.5 in the middle, 1 at the right: the same place whatever the width. */
    fun dockOf(x: Int, viewWidth: Int): Float {
        val travel = (width - viewWidth) / 2f
        return if (travel < 1f) 0.5f else ((x - centerOffset) / travel / 2f + 0.5f).coerceIn(0f, 1f)
    }

    fun xAt(dock: Float, viewWidth: Int): Int = centerOffset + ((dock * 2f - 1f) * (width - viewWidth) / 2f).roundToInt()

    fun clampX(x: Int, viewWidth: Int): Int {
        val travel = ((width - viewWidth) / 2).coerceAtLeast(0)
        return x.coerceIn(centerOffset - travel, centerOffset + travel)
    }

    fun clampY(y: Int, height: Int): Int = y.coerceIn(top, (bottom - height).coerceAtLeast(top))
}
