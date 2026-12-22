package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.content.Context
import android.content.SharedPreferences
import android.content.res.Configuration
import android.os.Build
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import io.github.ccch1mneyyy.dsh_app.phone.a11y.EdgeBeam
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayPrefs
import io.github.ccch1mneyyy.dsh_app.theme.ThemeAccent

/**
 * The one pass-through window over other apps: edge glow, drawings, pointer and words, each its own
 * view so that one of them moving never repaints the others.
 */
internal class SkydiveScreenFeedback(
    private val ink: SkydiveAnnotationCanvas,
    val words: SkydiveWords,
    wm: WindowManager,
    private val foreground: Boolean,
) : FrameLayout(ink.context), SharedPreferences.OnSharedPreferenceChangeListener {
    val pointer = SkydivePointerView(context)
    private val prefs = OverlayPrefs.prefs(context)
    private val beam = if (foreground) EdgeBeam(context, wm) else null
    private var streaming = false

    /** A question waits for the person: the edge says so too. */
    var asking = false
        set(value) {
            if (field == value) return
            field = value
            refreshBeam()
        }

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        if (beam != null) {
            val dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
            beam.prepareLayer(dark, ThemeAccent.notificationColor(context))
            addView(beam.root)
        }
        addView(ink)
        if (foreground) addView(pointer)
        addView(words)
        ink.onMarks = words::marked
    }

    /** What is on the page has changed. */
    fun redraw() {
        ink.invalidate()
        words.invalidate()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        prefs.registerOnSharedPreferenceChangeListener(this)
    }

    override fun onDetachedFromWindow() {
        prefs.unregisterOnSharedPreferenceChangeListener(this)
        super.onDetachedFromWindow()
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        super.onLayout(changed, l, t, r, b)
        if (changed) refreshBeam()
    }

    override fun onSharedPreferenceChanged(prefs: SharedPreferences, key: String?) {
        if (key == OverlayPrefs.K_EDGE_GLOW) refreshBeam()
    }

    fun setStreaming(on: Boolean) {
        streaming = on
        if (!on) pointer.clear()
        refreshBeam()
    }

    /**
     * Points at what [action] does on a [w] by [h] screen; the caption makes room for it. A touch that
     * waits for the pointer has [arrived], called when it is there.
     */
    fun show(action: ResolvedAction, w: Int, h: Int, arrived: (() -> Unit)? = null) {
        pointer.show(action, w, h, arrived)
        beam?.stir()
        val sx = width / w.coerceAtLeast(1).toFloat()
        val sy = height / h.coerceAtLeast(1).toFloat()
        val at = when (action) {
            is ResolvedAction.Hover -> listOf(action.x to action.y)
            is ResolvedAction.Tap -> listOf(action.x to action.y)
            is ResolvedAction.LongPress -> listOf(action.x to action.y)
            is ResolvedAction.TouchDown -> listOf(action.x to action.y)
            is ResolvedAction.TouchMove -> listOf(action.x to action.y)
            is ResolvedAction.TouchUp -> listOf(action.x to action.y)
            is ResolvedAction.Swipe -> listOf(action.x0 to action.y0, action.x1 to action.y1)
            is ResolvedAction.Pinch -> listOf(action.cx to action.cy)
            else -> return
        }
        words.touching(at.map { (x, y) -> x * sx to y * sy })
    }

    private fun refreshBeam() {
        beam?.set(on = foreground && streaming && OverlayPrefs.from(prefs).edgeGlow, paused = false, asking = asking)
    }
}

/** Hints Android 15/16 LTPO displays to lock high refresh rate (e.g. 120Hz) while actively animating. */
internal fun View.setHighRefreshHint(active: Boolean) {
    if (Build.VERSION.SDK_INT >= 35) {
        requestedFrameRate = if (active) {
            View.REQUESTED_FRAME_RATE_CATEGORY_HIGH
        } else {
            View.REQUESTED_FRAME_RATE_CATEGORY_DEFAULT
        }
    }
}

/** Requests the display's highest refresh mode on overlay windows so LTPO screens never cap at 60Hz. */
internal fun WindowManager.LayoutParams.preferHighestRefreshRate(ctx: Context) {
    val display = if (Build.VERSION.SDK_INT >= 30) {
        runCatching { ctx.display }.getOrNull()
    } else {
        @Suppress("DEPRECATION")
        (ctx.getSystemService(Context.WINDOW_SERVICE) as? WindowManager)?.defaultDisplay
    } ?: return
    val maxHz = runCatching {
        display.supportedModes.maxOfOrNull { it.refreshRate }
    }.getOrNull() ?: display.refreshRate
    if (maxHz.isFinite() && maxHz > 60f) {
        preferredRefreshRate = maxHz
    }
}
