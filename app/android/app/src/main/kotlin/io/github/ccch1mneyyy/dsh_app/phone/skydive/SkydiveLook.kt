package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import androidx.core.graphics.ColorUtils
import io.github.ccch1mneyyy.dsh_app.phone.a11y.EdgeBeamPalette
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The one material, ink and set of timings behind everything Skydive puts over other apps: the
 * capsule, captions, callouts, marks and cursor read as parts of a single object.
 */
internal object SkydiveLook {
    /** Opaque: large type on the page below would ghost through anything less. A step up from the cards of a dark page. */
    const val SURFACE = 0xFF232529.toInt()
    const val INK = 0xFFF4F5F8.toInt()

    /** Something arriving, something leaving, and a word surfacing. */
    const val ENTER_MS = 240L
    const val LEAVE_MS = 170L
    const val WORD_MS = 260L

    /** The theme's own hue, mid-light: it has to hold on white and on black alike. */
    fun mark(seed: Int): Int {
        val (h, s, _) = EdgeBeamPalette.hsl(seed)
        return EdgeBeamPalette.fromHsl(h, s.coerceIn(0.5f, 0.7f), 0.6f)
    }

    /** What the model asked for, brought to the same calm: "red" stays red without shouting. */
    fun tone(color: Int, theme: Int): Int {
        if (color == SkydiveAnnotationStore.DEFAULT_COLOR_ARGB) return theme
        val (h, s, l) = EdgeBeamPalette.hsl(color)
        // Plain black or white would vanish on a page of the same shade.
        if (s < 0.12f) return if (l in 0.25f..0.75f) color else theme
        val calm = EdgeBeamPalette.fromHsl(h, min(s, 0.64f), l.coerceIn(0.5f, 0.62f))
        return ColorUtils.setAlphaComponent(calm, color ushr 24)
    }

    fun fade(color: Int, alpha: Float): Int =
        ColorUtils.setAlphaComponent(color, ((color ushr 24) * alpha).roundToInt().coerceIn(0, 255))

    /** Quick off the mark, long to settle: everything that arrives. */
    fun out(t: Float): Float {
        val inv = 1f - t.coerceIn(0f, 1f)
        return 1f - inv * inv * inv * inv
    }

    /** Minimum jerk, the profile of a hand moving between two points. */
    fun hand(t: Float): Float {
        val x = t.coerceIn(0f, 1f)
        return x * x * x * (10f + x * (6f * x - 15f))
    }

    fun ramp(now: Long, start: Long, ms: Long): Float = ((now - start).toFloat() / ms).coerceIn(0f, 1f)
}

/** Draws [SkydiveLook.SURFACE] with its shadow: wide and faint, never an edge. */
internal class SkydiveSurface(private val dp: Float) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val rect = RectF()

    fun draw(
        canvas: Canvas,
        l: Float,
        t: Float,
        r: Float,
        b: Float,
        radius: Float,
        alpha: Float,
        color: Int = SkydiveLook.SURFACE,
    ) {
        if (alpha <= 0f) return
        rect.set(l, t, r, b)
        val round = min(radius, max(0f, min(rect.width(), rect.height()) / 2f))
        paint.color = SkydiveLook.fade(color, alpha)
        paint.setShadowLayer(14f * dp, 0f, 5f * dp, SkydiveLook.fade(0x3D000000, alpha))
        canvas.drawRoundRect(rect, round, round, paint)
    }
}
