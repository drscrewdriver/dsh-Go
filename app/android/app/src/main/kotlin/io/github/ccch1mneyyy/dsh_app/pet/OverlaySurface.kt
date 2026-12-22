package io.github.ccch1mneyyy.dsh_app.pet

import android.content.Context
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.drawable.Drawable
import android.util.TypedValue

/**
 * The app's 雾蓝 surfaces and ink (app/lib/ui/theme/palette.dart). Cards (the bubble, 问一句's
 * panel) wear phone control's surface (phone/a11y/OverlayLook.kt): a faint fall from [surfaceTop]
 * to [surfaceBottom], a top [rim] of light, a [hairline] and a soft cool-ink [shadow]. On a
 * card, [field] is what sits in it: the input, her lines in the chat, the mic key.
 */
internal class OverlayPalette(
    val fill: Int, val stroke: Int, val ink: Int, val muted: Int, val pressed: Int,
    val accent: Int, val onAccent: Int, val tonal: Int, val onTonal: Int, val danger: Int,
    val surfaceTop: Int, val surfaceBottom: Int, val rim: Int, val hairline: Int, val shadow: Int, val field: Int,
) {
    /** The same, on a card of one plain [color]. */
    fun tinted(color: Int) = OverlayPalette(
        fill, stroke, ink, muted, pressed, accent, onAccent, tonal, onTonal, danger,
        surfaceTop = color, surfaceBottom = color, rim, hairline, shadow, field,
    )

    companion object {
        private val light = OverlayPalette(
            fill = 0xFFFBFCFF.toInt(), stroke = 0xFFDCE0E8.toInt(), ink = 0xFF1E232E.toInt(),
            muted = 0xFF646974.toInt(), pressed = 0xFFE7EBF4.toInt(),
            accent = 0xFF4B67B4.toInt(), onAccent = 0xFFFFFFFF.toInt(), tonal = 0xFFDEE8FF.toInt(), onTonal = 0xFF213262.toInt(),
            danger = 0xFFB3261E.toInt(),
            surfaceTop = 0xFFFDFDFF.toInt(), surfaceBottom = 0xFFF5F7FC.toInt(), rim = 0xE6FFFFFF.toInt(),
            hairline = 0x1F0B152D, shadow = 0x330B152D, field = 0xFFEBEEF5.toInt(),
        )
        private val dark = OverlayPalette(
            fill = 0xFF232730.toInt(), stroke = 0xFF343841.toInt(), ink = 0xFFE6E9F0.toInt(),
            muted = 0xFF9A9EA9.toInt(), pressed = 0xFF2D323C.toInt(),
            accent = 0xFF97B1F0.toInt(), onAccent = 0xFF121C34.toInt(), tonal = 0xFF2E3C5F.toInt(), onTonal = 0xFFD8E1F6.toInt(),
            danger = 0xFFFFB4AB.toInt(),
            surfaceTop = 0xFF2C313C.toInt(), surfaceBottom = 0xFF262A34.toInt(), rim = 0x24FFFFFF,
            hairline = 0x1AFFFFFF, shadow = 0x8C000000.toInt(), field = 0xFF383D49.toInt(),
        )

        fun of(context: Context): OverlayPalette =
            if (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES) dark else light
    }
}

internal fun Context.dp(v: Float): Int =
    TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics).toInt()

/**
 * Rounded card with a small tail pointing at the pet: down when the bubble is above it, up when
 * below, sideways when beside it ([Tail]); [tailAt] is where along that edge, from the card's
 * own corner. Null [tail]: a plain card (问一句's panel). The card is drawn [shade] px inside its
 * bounds on every side, the room its shadow falls into (API 28+ draws it; older ones none).
 */
internal class BubbleBackground(
    private val palette: OverlayPalette,
    private val radius: Float,
    private val tailW: Float,
    val tailH: Float,
    private val strokeW: Float,
    val shade: Float = 0f,
) : Drawable() {
    var tailAt = 0f
    var tail: Tail? = Tail.DOWN

    /** A tail out of a side: this far up from the card's lower edge instead of at [tailAt]. */
    var tailUp: Float? = null
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
        if (shade > 0f) setShadowLayer(shade * 0.75f, 0f, shade * 0.3f, palette.shadow)
    }
    private val rim = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = strokeW }
    private val hairline = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = palette.hairline; style = Paint.Style.STROKE; strokeWidth = strokeW
    }
    private val path = Path()
    private val tailPath = Path()
    private val box = RectF()
    private var shadedTop = Float.NaN
    private var shadedBottom = Float.NaN

    override fun draw(canvas: Canvas) {
        val b = bounds
        val inset = strokeW / 2 + shade
        val pointing = tail
        val t = if (pointing == null) 0f else tailH
        box.set(
            b.left + inset + (if (pointing == Tail.LEFT) t else 0f),
            b.top + inset + (if (pointing == Tail.UP) t else 0f),
            b.right - inset - (if (pointing == Tail.RIGHT) t else 0f),
            b.bottom - inset - (if (pointing == Tail.DOWN) t else 0f),
        )
        if (box.top != shadedTop || box.bottom != shadedBottom) {
            // The surface falls over the card's height; the rim of light is gone a little way down.
            fill.shader = LinearGradient(0f, box.top, 0f, box.bottom, palette.surfaceTop, palette.surfaceBottom, Shader.TileMode.CLAMP)
            val fade = minOf(box.height() / 3, radius * 1.5f)
            rim.shader = LinearGradient(0f, box.top, 0f, box.top + fade, palette.rim, palette.rim and 0x00FFFFFF, Shader.TileMode.CLAMP)
            shadedTop = box.top
            shadedBottom = box.bottom
        }
        path.reset()
        path.addRoundRect(box, radius, radius, Path.Direction.CW)
        if (pointing != null) {
            tailPath.reset()
            val at = tailAt + shade
            when (pointing) {
                Tail.DOWN, Tail.UP -> {
                    val tx = at.coerceIn(box.left + radius, maxOf(box.left + radius, box.right - radius))
                    val edge = if (pointing == Tail.DOWN) box.bottom - strokeW else box.top + strokeW
                    val tip = if (pointing == Tail.DOWN) box.bottom + tailH else box.top - tailH
                    tailPath.moveTo(tx - tailW / 2, edge)
                    tailPath.lineTo(tx, tip)
                    tailPath.lineTo(tx + tailW / 2, edge)
                }
                Tail.LEFT, Tail.RIGHT -> {
                    // A short card: the tail may start on the corners' curve, the union covers it.
                    val ty = (tailUp?.let { box.bottom - it } ?: at).coerceIn(box.top + tailW / 2, maxOf(box.top + tailW / 2, box.bottom - tailW / 2))
                    val edge = if (pointing == Tail.RIGHT) box.right - strokeW else box.left + strokeW
                    val tip = if (pointing == Tail.RIGHT) box.right + tailH else box.left - tailH
                    tailPath.moveTo(edge, ty - tailW / 2)
                    tailPath.lineTo(tip, ty)
                    tailPath.lineTo(edge, ty + tailW / 2)
                }
            }
            tailPath.close()
            path.op(tailPath, Path.Op.UNION)
        }
        canvas.drawPath(path, fill)
        canvas.drawPath(path, rim)
        canvas.drawPath(path, hairline)
    }

    override fun setAlpha(alpha: Int) {
        fill.alpha = alpha
        rim.alpha = alpha
        hairline.alpha = (palette.hairline ushr 24) * alpha / 255
    }

    override fun setColorFilter(colorFilter: ColorFilter?) {
        fill.colorFilter = colorFilter
        rim.colorFilter = colorFilter
        hairline.colorFilter = colorFilter
    }

    @Deprecated("Deprecated in Java")
    override fun getOpacity(): Int = PixelFormat.TRANSLUCENT
}
