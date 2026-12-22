package io.github.ccch1mneyyy.dsh_app.phone.a11y

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Rect
import android.graphics.Region
import android.os.Build
import android.os.SystemClock
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.view.WindowManager
import java.lang.reflect.Proxy

/**
 * The window an island lives in: it covers the screen's whole width from the top and never moves,
 * and the island is laid out inside it. A window that moves or widens is placed by the system a
 * frame or two before the app's new picture of it arrives, so an island growing about its middle
 * would jump aside and back; inside one window the place and the picture change together. Only the
 * height follows the content, from the top, which leaves everything already drawn where it is.
 *
 * The owner goes on describing the place it wants with ordinary window params ([attach], [update]);
 * the system only ever gets their flags. Touches outside [touch] go to the app below.
 *
 * Where the system goes by the window's frame whatever it declares touchable, the window hugs the
 * content as an ordinary one would ([Reach.WINDOW]).
 */
internal class IslandStage(
    context: Context,
    private val content: View,
    /** Room under the content for its shadow. */
    private val shadowRoom: Int = 0,
    /** The window is as tall as the screen all along: for content that hangs from the bottom. */
    private val whole: Boolean = false,
    /** What takes touches, in [content]'s coordinates. */
    private val touch: (Rect) -> Unit,
) : ViewGroup(context) {
    /** How touches beside the island are left to the app below. */
    private enum class Reach { SURFACE, INSETS, WINDOW }

    private var reach = Reach.SURFACE
    private lateinit var wm: WindowManager
    private lateinit var wanted: WindowManager.LayoutParams
    private val window = WindowManager.LayoutParams()

    private val screen = Rect()
    private val zone = Rect()
    private val sentZone = Rect()
    private var insetsListener: Any? = null

    /** The whole height while the content travels, so the window isn't resized on the way. */
    private var tall = whole
    private var changedAt = 0L
    private val settle = Runnable {
        tall = false
        requestLayout()
    }

    init {
        clipChildren = false
        clipToPadding = false
        addView(content)
    }

    fun attach(wm: WindowManager, params: WindowManager.LayoutParams) {
        this.wm = wm
        wanted = params
        reach = reachOf(params.type)
        if (reach == Reach.WINDOW) {
            // The window makes room for the shadow of a root that has a height.
            outlineProvider = null
            elevation = content.elevation
        }
        wm.addView(this, windowParams())
    }

    /** The content goes where [params] say, in the same frame as whatever else changed in it. */
    fun update(params: WindowManager.LayoutParams) {
        wanted = params
        if (reach == Reach.WINDOW) {
            wm.updateViewLayout(this, windowParams())
            return
        }
        val flags = window.flags
        if (windowParams().flags != flags) wm.updateViewLayout(this, window)
        val now = SystemClock.uptimeMillis()
        val w = if (params.width >= 0) params.width else content.width
        val h = if (params.height >= 0) params.height else content.height
        val sameSize = w == content.width && h == content.height
        place(w, h)
        if (sameSize && !isLayoutRequested) {
            content.offsetLeftAndRight(spot.left - content.left)
            content.offsetTopAndBottom(spot.top - content.top)
            sendZone()
        } else {
            requestLayout()
        }
        if (whole) return
        if (spot.bottom + shadowRoom > height && (sameSize || now - changedAt < 100)) {
            tall = true
            requestLayout()
        }
        changedAt = now
        if (tall) {
            removeCallbacks(settle)
            postDelayed(settle, 500)
        }
    }

    private fun windowParams(): WindowManager.LayoutParams = window.apply {
        copyFrom(wanted)
        if (reach == Reach.WINDOW) return@apply
        gravity = Gravity.TOP or Gravity.LEFT
        x = 0
        y = 0
        width = WindowManager.LayoutParams.MATCH_PARENT
        height = WindowManager.LayoutParams.WRAP_CONTENT
        flags = flags or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
        if (Build.VERSION.SDK_INT >= 30) {
            setFitInsetsTypes(0)
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        } else if (Build.VERSION.SDK_INT >= 28) {
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
    }

    private val spot = Rect()

    /** [spot]: where [wanted] puts content of this size on the screen. */
    private fun place(w: Int, h: Int) {
        if (reach == Reach.WINDOW) return spot.set(0, 0, w, h)
        val left = leftOf(wanted.gravity, wanted.x, w, screen.width())
        val top = topOf(wanted.gravity, wanted.y, h, screen.height())
        spot.set(left, top, left + w, top + h)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        measureScreen()
        if (reach != Reach.WINDOW) screen.right = MeasureSpec.getSize(widthMeasureSpec)
        val w = if (wanted.width >= 0) MeasureSpec.makeMeasureSpec(wanted.width, MeasureSpec.EXACTLY) else widthMeasureSpec
        val h = MeasureSpec.makeMeasureSpec(maxOf(wanted.height, 0), if (wanted.height >= 0) MeasureSpec.EXACTLY else MeasureSpec.UNSPECIFIED)
        content.measure(w, h)
        place(content.measuredWidth, content.measuredHeight)
        when {
            reach == Reach.WINDOW -> setMeasuredDimension(content.measuredWidth, content.measuredHeight)
            tall -> setMeasuredDimension(screen.width(), screen.height())
            else -> setMeasuredDimension(screen.width(), (spot.bottom + shadowRoom).coerceIn(1, screen.height()))
        }
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        content.layout(spot.left, spot.top, spot.right, spot.bottom)
        // Coming in and going out are scaled about the island, not about the window.
        pivotX = spot.exactCenterX()
        pivotY = spot.exactCenterY()
        sendZone()
    }

    private fun measureScreen() {
        if (Build.VERSION.SDK_INT >= 30) {
            screen.set(wm.currentWindowMetrics.bounds)
        } else {
            val size = android.graphics.Point()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealSize(size)
            screen.set(0, 0, size.x, size.y)
        }
    }

    // ---- touches ------------------------------------------------------------------------------------

    private fun sendZone() {
        if (reach == Reach.WINDOW) return
        touch(zone)
        zone.offset(content.left, content.top)
        if (zone == sentZone) return
        sentZone.set(zone)
        if (reach == Reach.SURFACE && Build.VERSION.SDK_INT >= 33) rootSurfaceControl?.setTouchableRegion(Region(zone))
        else invalidate() // the listener is asked on the next frame
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        sentZone.setEmpty()
        if (reach == Reach.INSETS) insetsListener = TouchInsets.listen(viewTreeObserver, zone)
    }

    override fun onDetachedFromWindow() {
        removeCallbacks(settle)
        tall = whole
        insetsListener?.let { TouchInsets.forget(viewTreeObserver, it) }
        insetsListener = null
        super.onDetachedFromWindow()
    }

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean =
        if (ev.actionMasked == MotionEvent.ACTION_OUTSIDE) content.dispatchTouchEvent(ev) else super.dispatchTouchEvent(ev)

    override fun dispatchKeyEvent(event: KeyEvent): Boolean =
        if (content.hasFocus()) super.dispatchKeyEvent(event) else content.dispatchKeyEvent(event)

    private fun reachOf(type: Int) = when {
        // Android 12 on: a touch that passes under another app's window is dropped by that window's frame.
        Build.VERSION.SDK_INT >= 31 && type == WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY -> Reach.WINDOW
        Build.VERSION.SDK_INT >= 33 -> Reach.SURFACE
        TouchInsets.available -> Reach.INSETS
        else -> Reach.WINDOW
    }

    companion object {
        /** Window params to a place on the screen: from the left or about the middle, from the top or the bottom. */
        fun leftOf(gravity: Int, x: Int, w: Int, screenW: Int): Int =
            if (gravity and Gravity.HORIZONTAL_GRAVITY_MASK == Gravity.CENTER_HORIZONTAL) (screenW - w) / 2 + x else x

        fun topOf(gravity: Int, y: Int, h: Int, screenH: Int): Int =
            if (gravity and Gravity.VERTICAL_GRAVITY_MASK == Gravity.BOTTOM) screenH - y - h else y
    }
}

/**
 * Before Android 13 the touchable part of a window is set the way keyboards and the system's own
 * bars set it: through a view tree listener that isn't public but has been open to apps all along.
 */
@SuppressLint("PrivateApi", "DiscouragedPrivateApi", "SoonBlockedPrivateApi")
private object TouchInsets {
    private const val REGION = 3 // InternalInsetsInfo.TOUCHABLE_INSETS_REGION

    private val api = runCatching {
        val listener = Class.forName("android.view.ViewTreeObserver\$OnComputeInternalInsetsListener")
        val info = Class.forName("android.view.ViewTreeObserver\$InternalInsetsInfo")
        Api(
            listener,
            ViewTreeObserver::class.java.getMethod("addOnComputeInternalInsetsListener", listener),
            ViewTreeObserver::class.java.getMethod("removeOnComputeInternalInsetsListener", listener),
            info.getMethod("setTouchableInsets", Int::class.javaPrimitiveType),
            info.getField("touchableRegion"),
        )
    }.getOrNull()

    private class Api(
        val listener: Class<*>,
        val add: java.lang.reflect.Method,
        val remove: java.lang.reflect.Method,
        val mode: java.lang.reflect.Method,
        val region: java.lang.reflect.Field,
    )

    val available get() = api != null

    /** Keeps the window's touches to [zone], read again on every frame. */
    fun listen(observer: ViewTreeObserver, zone: Rect): Any {
        val api = api!!
        val listener = Proxy.newProxyInstance(api.listener.classLoader, arrayOf(api.listener)) { self, method, args ->
            when (method.name) {
                "onComputeInternalInsets" -> {
                    api.mode.invoke(args[0], REGION)
                    (api.region.get(args[0]) as Region).set(zone)
                }
                "equals" -> return@newProxyInstance self === args[0]
                "hashCode" -> return@newProxyInstance System.identityHashCode(self)
                "toString" -> return@newProxyInstance "TouchInsets"
            }
            null
        }
        api.add.invoke(observer, listener)
        return listener
    }

    fun forget(observer: ViewTreeObserver, listener: Any) {
        if (observer.isAlive) api!!.remove.invoke(observer, listener)
    }
}
