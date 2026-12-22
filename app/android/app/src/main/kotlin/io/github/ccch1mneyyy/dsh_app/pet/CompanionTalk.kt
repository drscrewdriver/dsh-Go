package io.github.ccch1mneyyy.dsh_app.pet

import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextWatcher
import android.text.style.AbsoluteSizeSpan
import android.text.style.ForegroundColorSpan
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import android.view.animation.LinearInterpolator
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import io.github.ccch1mneyyy.dsh_app.R
import io.github.ccch1mneyyy.dsh_app.i18n.AppStrings
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayMotion
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Where her talk stands: beside her, its lower edge level with her feet, both above the keyboard.
 * [bottom] is that edge on the screen, [room] what is free above it, [lift] how far she comes up.
 */
internal data class TalkPlace(val left: Int, val width: Int, val bottom: Int, val room: Int, val lift: Int) {
    companion object {
        /** [pet] is her picture where she docks; under [least] of room the talk reaches below her feet. */
        fun of(
            pet: ScreenRect, side: Side, area: SafeArea, keyboardTop: Int?,
            gap: Int, margin: Int, min: Int, max: Int, least: Int,
        ): TalkPlace {
            val w = AskPlace.width(pet, side, area, gap, margin, min, max)
            val x = if (side == Side.RIGHT) pet.left - gap - w else pet.right + gap
            val top = EdgeSnap.minY(area, margin)
            val free = area.screenH - area.bottom - margin
            val floor = maxOf(top, if (keyboardTop == null) free else minOf(free, keyboardTop - gap))
            val lift = (pet.bottom - floor).coerceIn(0, maxOf(0, pet.top - top))
            val bottom = maxOf(pet.bottom - lift, top + least).coerceAtMost(floor)
            return TalkPlace(x.coerceIn(EdgeSnap.minX(area, margin), EdgeSnap.maxX(area, w, margin)), w, bottom, bottom - top, lift)
        }
    }
}

/**
 * Talking with her over another app. Her words are bubbles beside her, the person's come up out of
 * the line they write in, newest at the bottom, with nothing behind them but the app. It opens on
 * what she has just said, right where the bubble was; what came before is a scroll away. She stays
 * put while it grows: its lower edge is where it stands ([TalkPlace]).
 */
@SuppressLint("ViewConstructor", "ClickableViewAccessibility")
internal class TalkView(
    context: Context,
    private val listener: AskListener,
    /** The side of the screen she is on: her bubbles are on it, the person's across. */
    private val side: Side,
    private val motion: Boolean,
) : LinearLayout(context), AskSurface {
    private val palette = OverlayPalette.of(context)
    private val shade = context.dp(SHADE_DP)
    private val tail = context.dp(TAIL_DP)
    private val near = if (side == Side.RIGHT) Gravity.RIGHT else Gravity.LEFT
    private val far = if (side == Side.RIGHT) Gravity.LEFT else Gravity.RIGHT

    /** The room round the bubbles for their shadow, on every side: the view is this much larger. */
    val shadePx: Int get() = shade

    /** On its way out: what she says now is a bubble again. */
    var leaving = false
        private set

    private val log = LinearLayout(context).apply {
        orientation = VERTICAL
        clipChildren = false
        clipToPadding = false
    }
    private val scroll = Scroll(context)
    private val live = HashMap<String, TextView>()
    private var typing: View? = null
    private val typingTimeout = Runnable { think(false) }

    /** The talk that is going on starts at this row of [log]; the rows before it are history. */
    private var start = 0

    /** Her line that was in the bubble, until her kept conversation has come. */
    private var anchor: TextView? = null
    private var opening = false

    /** The history has been pulled into view: the talk may take more of the screen. */
    private var pulled = 0f
    private var pull: ValueAnimator? = null
    private var followEnd = true
    private var blocked = true
    private var busy = false
    private var listening = false

    override val input: EditText = object : EditText(context) {
        // Back with the keyboard up closes the talk at once, as phone control's input does.
        override fun onKeyPreIme(keyCode: Int, event: KeyEvent?): Boolean {
            if (keyCode == KeyEvent.KEYCODE_BACK && event?.action == KeyEvent.ACTION_UP) {
                listener.onClose()
                return true
            }
            return super.onKeyPreIme(keyCode, event)
        }
    }.apply {
        textSize = 15f
        setTextColor(palette.ink)
        setHintTextColor(palette.muted)
        background = null
        minHeight = context.dp(44f)
        gravity = Gravity.CENTER_VERTICAL
        setPadding(0, context.dp(10f), 0, context.dp(10f))
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
        imeOptions = EditorInfo.IME_ACTION_SEND or EditorInfo.IME_FLAG_NO_EXTRACT_UI
        maxLines = 4
        filters = arrayOf(InputFilter.LengthFilter(AskBarView.MAX_TEXT))
        setOnEditorActionListener { _, action, _ -> (action == EditorInfo.IME_ACTION_SEND).also { if (it) send() } }
    }
    private val note = TextView(context).apply {
        textSize = 12.5f
        visibility = GONE
        setPadding(context.dp(14f), context.dp(10f), context.dp(14f), 0)
    }
    private val room = ImageView(context).apply {
        setImageResource(R.drawable.ic_pet_room)
        imageTintList = ColorStateList.valueOf(palette.muted)
        scaleType = ImageView.ScaleType.CENTER
        contentDescription = AppStrings.get(context, R.string.pet_companion_room)
        setOnClickListener { listener.onOpenRoom() }
    }

    /** Held to talk while the line is empty; sends once there are words in it. */
    private val key = ImageView(context).apply {
        scaleType = ImageView.ScaleType.CENTER
        setOnClickListener { if (!speaks) send() }
        setOnTouchListener { v, e ->
            if (!speaks && !listening) return@setOnTouchListener false
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> listener.onMic(down = true, cancelled = false)
                MotionEvent.ACTION_UP -> {
                    val slack = context.dp(24f)
                    val inside = e.x > -slack && e.y > -slack && e.x < v.width + slack && e.y < v.height + slack
                    listener.onMic(down = false, cancelled = !inside)
                }
                MotionEvent.ACTION_CANCEL -> listener.onMic(down = false, cancelled = true)
            }
            true
        }
    }
    private var speaks = true
    private val line = LinearLayout(context).apply {
        orientation = VERTICAL
        background = surface(palette, 22f)
        setPadding(shade, shade, shade, shade)
        addView(note, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        val row = LinearLayout(context).apply { gravity = Gravity.BOTTOM }
        row.addView(room, LayoutParams(context.dp(42f), context.dp(44f)))
        row.addView(input, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        row.addView(key, LayoutParams(context.dp(36f), context.dp(36f)).apply { setMargins(context.dp(4f), 0, context.dp(4f), context.dp(4f)) })
        addView(row, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
    }

    init {
        orientation = VERTICAL
        clipChildren = false
        clipToPadding = false
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        // The two shadows share their room, less what stays between the bubbles and the line.
        addView(line, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply { topMargin = context.dp(8f) - 2 * shade })
        input.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(s: Editable?) {
                refreshKey()
                listener.onDraft(s?.toString().orEmpty())
            }
        })
        scroll.visibility = GONE
        hint()
        refreshKey()
        if (Build.VERSION.SDK_INT >= 30) watchKeyboard()
    }

    // ---- what is said ---------------------------------------------------------------------------

    /** Her words for [id] (one reply, as it grows): changed in place when already there, else a new bubble. */
    fun herLine(id: String, text: String) {
        val shown = live[id]
        if (shown != null) {
            if (shown.text.toString() != text) shown.text = text
            return
        }
        think(false)
        live[id] = said(mine = false, text = text, animate = motion && isLaidOut)
        hint()
    }

    fun hasLine(id: String) = id in live

    /** The person's words, up out of the line at once; she is about to answer. Taken back with [unsay]. */
    fun say(text: String): View {
        think(false)
        val bubble = said(mine = true, text = text, animate = motion)
        followEnd = true
        input.setText("")
        setStatus(null)
        think(true)
        return bubble
    }

    /** They didn't get to her: back into the line, unless something else is being written there. */
    fun unsay(bubble: View, text: String) {
        think(false)
        log.removeView(bubble)
        if (log.childCount == 0) scroll.visibility = GONE
        point()
        if (input.text.isNullOrBlank()) {
            input.setText(text)
            input.setSelection(input.length())
        }
    }

    /**
     * Her conversation as it is kept, oldest first, goes in above what is here. The line she was
     * asked about is one of them: it stays the bubble it is, whole now.
     */
    fun setRecent(rows: List<AskTarget.AskLine>) {
        if (rows.isEmpty()) return
        val open = anchor
        anchor = null
        fun plain(s: CharSequence) = s.replace(BLANKS, " ").trim().removeSuffix("…")
        val at = if (open == null) -1 else plain(open.text).let { shown -> rows.indexOfLast { !it.user && plain(it.text).startsWith(shown) } }
        val before = if (at >= 0) rows.subList(0, at) else rows
        if (at >= 0 && open!!.text.toString() != rows[at].text) open.text = rows[at].text
        // Asked nothing in particular: the last exchange, not her last words alone.
        val current = when {
            log.childCount > 0 -> before.size
            else -> before.indexOfLast { it.user }.takeIf { it >= before.size - 3 && it >= 0 } ?: (before.size - 1)
        }
        val here = (0 until log.childCount).map(log::getChildAt)
        log.removeAllViews()
        for ((i, row) in before.withIndex()) {
            val note = row.note.takeIf { i < current }
            said(row.user, row.text, animate = false, note = note)
        }
        for (view in here) put(view, view.tag == MINE)
        start = current
        point()
        if (motion && current > 0) for (i in 0 until current) {
            log.getChildAt(i).apply { alpha = 0f; animate().alpha(1f).setStartDelay(120L).setDuration(200L).start() }
        }
        hint()
    }

    /**
     * Three dots in her place while she thinks. Her first words take their place; a turn that never
     * answers here (it failed, see the notification) takes them away after [THINK_MS].
     */
    private fun think(on: Boolean) {
        removeCallbacks(typingTimeout)
        typing?.let {
            log.removeView(it)
            typing = null
            point()
        }
        if (!on) return
        val dots = FrameLayout(context).apply {
            background = surface(palette, RADIUS_DP)
            setPadding(shade + context.dp(14f), shade + context.dp(14f), shade + context.dp(14f), shade + context.dp(14f))
            contentDescription = AppStrings.get(context, R.string.pet_companion_typing)
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
            addView(TypingDots(context, palette.muted, motion))
        }
        put(dots, mine = false)
        point()
        if (motion) arrive(dots, mine = false, after = 160L)
        typing = dots
        postDelayed(typingTimeout, THINK_MS)
    }

    private fun said(mine: Boolean, text: String, animate: Boolean, note: String? = null): TextView {
        val bubble = TextView(context).apply {
            this.text = if (note == null) text else SpannableStringBuilder(note).append('\n').append(text).apply {
                setSpan(AbsoluteSizeSpan(11, true), 0, note.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                setSpan(ForegroundColorSpan(palette.muted), 0, note.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
            textSize = 15f
            setLineSpacing(0f, 1.2f)
            setTextColor(if (mine) palette.onTonal else palette.ink)
            setPadding(shade + context.dp(14f), shade + context.dp(9f), shade + context.dp(14f), shade + context.dp(9f))
            background = surface(if (mine) palette.tinted(palette.tonal) else palette, RADIUS_DP)
        }
        put(bubble, mine)
        point()
        if (animate) arrive(bubble, mine, after = 0L)
        return bubble
    }

    private fun put(view: View, mine: Boolean) {
        view.tag = if (mine) MINE else HERS
        val last = log.getChildAt(log.childCount - 1)
        log.addView(view, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
            gravity = if (mine) far else near
            // Close within one speaker's run, apart where the other one starts.
            if (last != null) topMargin = context.dp(if (last.tag == view.tag) 4f else 10f) - 2 * shade
            val across = context.dp(36f)
            if (mine == (side == Side.RIGHT)) rightMargin = across else leftMargin = across
        })
        scroll.visibility = VISIBLE
    }

    /** The newest of her bubbles points at her; the others keep in line with it. */
    private fun point() {
        val last = (log.childCount - 1 downTo 0).firstOrNull { log.getChildAt(it).tag == HERS }
        for (i in 0 until log.childCount) {
            val view = log.getChildAt(i)
            if (view.tag == MINE) continue
            val card = view.background as BubbleBackground
            val points = i == last
            val lp = view.layoutParams as LayoutParams
            val room = if (points) 0 else tail
            if ((card.tail != null) == points && (if (side == Side.RIGHT) lp.rightMargin else lp.leftMargin) == room) continue
            val was = if (card.tail != null) tail else 0
            val now = if (points) tail else 0
            card.tail = if (!points) null else if (side == Side.RIGHT) Tail.RIGHT else Tail.LEFT
            if (side == Side.RIGHT) {
                view.setPadding(view.paddingLeft, view.paddingTop, view.paddingRight - was + now, view.paddingBottom)
                lp.rightMargin = room
            } else {
                view.setPadding(view.paddingLeft - was + now, view.paddingTop, view.paddingRight, view.paddingBottom)
                lp.leftMargin = room
            }
            view.layoutParams = lp
            view.invalidate()
        }
    }

    private fun surface(palette: OverlayPalette, radius: Float) = BubbleBackground(
        palette, context.dp(radius).toFloat(), context.dp(13f).toFloat(), tail.toFloat(),
        context.dp(1f).coerceAtLeast(1).toFloat(), shade.toFloat(),
    ).apply {
        tail = null
        tailUp = context.dp(17f).toFloat()
    }

    // ---- how it moves ---------------------------------------------------------------------------

    /** Hers grows out of the corner towards her, the person's comes up out of the line. */
    private fun arrive(view: View, mine: Boolean, after: Long) {
        view.alpha = 0f
        view.addOnLayoutChangeListener(object : OnLayoutChangeListener {
            override fun onLayoutChange(v: View, l: Int, t: Int, r: Int, b: Int, ol: Int, ot: Int, or: Int, ob: Int) {
                v.removeOnLayoutChangeListener(this)
                v.pivotX = if (mine == (side == Side.RIGHT)) 0f else (r - l).toFloat()
                v.pivotY = (b - t).toFloat()
                v.scaleX = if (mine) 0.94f else 0.8f
                v.scaleY = v.scaleX
                if (mine) v.translationY = context.dp(22f).toFloat()
                v.animate().alpha(1f).scaleX(1f).scaleY(1f).translationY(0f).setStartDelay(after)
                    .setDuration(300L).setInterpolator(OverlayMotion.glide).start()
            }
        })
    }

    /**
     * Comes in: her line from the bubble it was in ([from], on the screen, null when there was
     * none) over to where it belongs, the line to write in out from her side.
     */
    fun open(from: ScreenRect?) {
        anchor = live.values.firstOrNull()
        if (!motion) return
        opening = true
        val hers = anchor
        line.alpha = 0f
        hers?.alpha = if (from == null) 0f else 1f
        viewTreeObserver.addOnPreDrawListener(object : android.view.ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                if (width == 0) return true
                viewTreeObserver.removeOnPreDrawListener(this)
                line.pivotX = if (side == Side.RIGHT) line.width.toFloat() else 0f
                line.pivotY = line.height / 2f
                line.scaleX = 0.4f
                line.scaleY = 0.86f
                line.animate().alpha(1f).scaleX(1f).scaleY(1f).setStartDelay(if (from == null) 0L else 70L)
                    .setDuration(320L).setInterpolator(OverlayMotion.glide).withEndAction { opening = false; scroll.invalidate() }.start()
                if (hers == null) return true
                if (from == null) {
                    arrive(hers, mine = false, after = 0L)
                    hers.requestLayout()
                    return true
                }
                val at = IntArray(2).also(hers::getLocationOnScreen)
                // Its near edge stays the near edge: the two may not be the same width.
                hers.translationX = if (side == Side.RIGHT) (from.right - (at[0] + hers.width - shade - tail)).toFloat()
                    else (from.left - (at[0] + shade + tail)).toFloat()
                hers.translationY = (from.top - (at[1] + shade)).toFloat()
                hers.animate().translationX(0f).translationY(0f).setDuration(340L).setInterpolator(OverlayMotion.glide).start()
                return true
            }
        })
    }

    /** Calls [then] once this has been on the screen for a frame: what it takes over from can go. */
    fun onShown(then: () -> Unit) {
        val next = Runnable { postOnAnimation { postOnAnimation(then) } }
        if (Build.VERSION.SDK_INT >= 29) viewTreeObserver.registerFrameCommitCallback(next) else next.run()
    }

    /** Folds away towards her, then [done]. */
    fun leave(done: () -> Unit) {
        if (leaving) return
        leaving = true
        think(false)
        if (!motion || !isShown) return done()
        val away = context.dp(10f) * if (side == Side.RIGHT) 1f else -1f
        scroll.animate().alpha(0f).translationX(away).setDuration(150L).setInterpolator(OverlayMotion.emphasized).start()
        line.animate().alpha(0f).scaleX(0.7f).scaleY(0.9f).setStartDelay(0L).setDuration(170L).setInterpolator(OverlayMotion.emphasized)
            .withEndAction { if (leaving) done() }.start()
    }

    // ---- the log --------------------------------------------------------------------------------

    /** What is free above the lower edge: the talk never needs more. */
    var headroom = Int.MAX_VALUE
        set(value) {
            if (field == value) return
            field = value
            scroll.requestLayout()
        }

    private inner class Scroll(context: Context) : ScrollView(context) {
        private var touching = false
        private var whole = true
        private var downX = 0f
        private var downY = 0f

        init {
            isFocusable = false
            isVerticalScrollBarEnabled = false
            isVerticalFadingEdgeEnabled = true
            setFadingEdgeLength(context.dp(22f))
            clipChildren = false
            overScrollMode = OVER_SCROLL_NEVER
            addView(log, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            log.addOnLayoutChangeListener { _, _, t, _, b, _, ot, _, ob ->
                val grown = (b - t) - (ob - ot)
                if (!followEnd) return@addOnLayoutChangeListener
                toEnd()
                // What was there glides up to make room; the newest comes out from behind the line.
                if (grown > 0 && ob > ot && motion && !opening && isShown) {
                    log.animate().cancel()
                    log.translationY += grown
                    // The clip above is drawn, not laid out: it has to be drawn again on the way.
                    log.animate().translationY(0f).setDuration(280L).setInterpolator(OverlayMotion.glide)
                        .setUpdateListener { invalidate() }.start()
                }
            }
        }

        private fun toEnd() = scrollTo(0, log.height)

        override fun getBottomFadingEdgeStrength() = 0f

        /** Nothing fades while the whole of the talk shows. */
        override fun getTopFadingEdgeStrength() = if (whole && pulled == 0f) 0f else super.getTopFadingEdgeStrength()

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
            var above = 0
            for (i in 0 until minOf(start, log.childCount)) {
                val lp = log.getChildAt(i).layoutParams as LinearLayout.LayoutParams
                above += log.getChildAt(i).measuredHeight + lp.topMargin
            }
            // From its own shadow on; the shadow reaches up over the one before.
            if (start in 1 until log.childCount) {
                above += (log.getChildAt(start).layoutParams as LinearLayout.LayoutParams).topMargin + shade - context.dp(3f)
            }
            val current = log.measuredHeight - above
            whole = current <= context.dp(SHUT_DP)
            line.measure(MeasureSpec.makeMeasureSpec(MeasureSpec.getSize(widthMeasureSpec), MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
            val most = (headroom - line.measuredHeight + 2 * shade).coerceAtLeast(0)
            val shut = minOf(current, context.dp(SHUT_DP))
            val open = minOf(log.measuredHeight, context.dp(OPEN_DP))
            setMeasuredDimension(measuredWidth, minOf(most, (shut + (open - shut) * pulled).roundToInt()))
        }

        override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
            super.onSizeChanged(w, h, oldw, oldh)
            // The lower edge is what stays: a taller view shows more above.
            if (followEnd) toEnd() else if (oldh > 0) scrollBy(0, oldh - h)
        }

        override fun onScrollChanged(l: Int, t: Int, oldl: Int, oldt: Int) {
            super.onScrollChanged(l, t, oldl, oldt)
            if (!touching) return
            followEnd = !canScrollVertically(1)
            if (t < oldt && start > 0) pullDown()
        }

        private fun pullDown() {
            if (pull != null) return
            pull = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = if (motion) 320L else 0L
                interpolator = OverlayMotion.glide
                addUpdateListener { pulled = it.animatedValue as Float; requestLayout() }
                start()
            }
        }

        override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> { touching = true; downX = ev.x; downY = ev.y }
                MotionEvent.ACTION_UP -> {
                    val slop = context.dp(8f)
                    if (abs(ev.x - downX) < slop && abs(ev.y - downY) < slop && !onBubble(ev.x, ev.y)) listener.onClose()
                }
            }
            return super.dispatchTouchEvent(ev).also { if (ev.actionMasked == MotionEvent.ACTION_CANCEL) touching = false }
        }

        private fun onBubble(x: Float, y: Float): Boolean = (0 until log.childCount).any {
            val v = log.getChildAt(it)
            x >= v.left + shade && x < v.right - shade && y + scrollY >= v.top + shade && y + scrollY < v.bottom - shade
        }

        /** Nothing shows above the talk; below, a bubble comes out from behind the line. */
        override fun draw(canvas: Canvas) {
            if (opening) return super.draw(canvas)
            val save = canvas.save()
            // While it glides up to make room, so does the edge: what came before doesn't flash past.
            val slip = if (pulled == 0f) log.translationY.toInt() else 0
            canvas.clipRect(-width, scrollY + slip, 2 * width, scrollY + height + context.dp(64f))
            super.draw(canvas)
            canvas.restoreToCount(save)
        }
    }

    // ---- the line -------------------------------------------------------------------------------

    private fun hint() {
        val hers = (log.getChildAt(log.childCount - 1))?.tag == HERS && typing == null
        input.hint = AppStrings.get(context, if (listening) R.string.pet_ask_listening else if (hers) R.string.pet_companion_answer else R.string.pet_companion_hint)
    }

    /** The talk has one place to go: she is it. */
    override fun setTarget(line: String?, switchShown: Boolean, on: Boolean) = Unit

    override fun setStatus(text: String?, error: Boolean) {
        note.text = text
        note.setTextColor(if (error) palette.danger else palette.muted)
        note.visibility = if (text == null) GONE else VISIBLE
    }

    override fun setState(problem: Boolean?, sending: Boolean?, listening: Boolean?) {
        problem?.let { blocked = it }
        sending?.let { busy = it }
        if (listening != null && listening != this.listening) {
            this.listening = listening
            key.animate().scaleX(1f).scaleY(1f).setDuration(120L).start()
            hint()
        }
        refreshKey()
    }

    override fun level(value: Double) {
        if (!listening || !motion) return
        val s = 1f + 0.22f * value.coerceIn(0.0, 1.0).toFloat()
        key.animate().scaleX(s).scaleY(s).setDuration(90L).start()
    }

    override fun insert(words: String) = insertWords(input, words)

    private fun refreshKey() {
        val empty = input.text.isNullOrBlank()
        val can = AskBarView.canSend(input.text?.toString(), blocked, busy, listening)
        val lit = listening || !empty && can
        key.background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(if (lit) palette.accent else palette.field) }
        key.imageTintList = ColorStateList.valueOf(if (lit) palette.onAccent else if (empty) palette.ink else palette.muted)
        val now = empty || listening
        if (now == speaks && key.drawable != null) return
        speaks = now
        key.setImageResource(if (now) R.drawable.ic_pet_mic else R.drawable.ic_pet_send)
        key.contentDescription = AppStrings.get(context, if (now) R.string.pet_ask_hold_to_talk else R.string.pet_ask_send)
        if (motion && isLaidOut) {
            key.scaleX = 0.8f
            key.scaleY = 0.8f
            key.animate().scaleX(1f).scaleY(1f).setDuration(200L).setInterpolator(OverlayMotion.glide).start()
        }
    }

    private fun send() {
        val text = input.text?.toString() ?: return
        if (AskBarView.canSend(text, blocked, busy, listening)) listener.onSend(text.trim())
    }

    // ---- keyboard, touches ----------------------------------------------------------------------

    private var keyboard = 0f
    private var keyboardMove: ValueAnimator? = null

    /** Moves with the keyboard frame by frame where the system says how; glides to its height where not. */
    @androidx.annotation.RequiresApi(30)
    private fun watchKeyboard() {
        var moving = false
        val ime = WindowInsets.Type.ime()
        setOnApplyWindowInsetsListener { _, insets ->
            if (!moving) keyboardTo(insets.getInsets(ime).bottom.toFloat())
            insets
        }
        setWindowInsetsAnimationCallback(object : WindowInsetsAnimation.Callback(DISPATCH_MODE_STOP) {
            override fun onPrepare(animation: WindowInsetsAnimation) {
                if (animation.typeMask and ime != 0) {
                    moving = true
                    keyboardMove?.cancel()
                }
            }

            override fun onProgress(insets: WindowInsets, running: MutableList<WindowInsetsAnimation>): WindowInsets {
                if (moving) keyboardAt(insets.getInsets(ime).bottom.toFloat())
                return insets
            }

            override fun onEnd(animation: WindowInsetsAnimation) {
                if (animation.typeMask and ime == 0) return
                moving = false
                rootWindowInsets?.let { keyboardTo(it.getInsets(ime).bottom.toFloat()) }
            }
        })
    }

    private fun keyboardTo(height: Float) {
        keyboardMove?.cancel()
        if (height == keyboard) return
        if (!motion || !isLaidOut) return keyboardAt(height)
        keyboardMove = ValueAnimator.ofFloat(keyboard, height).apply {
            duration = 240L
            interpolator = OverlayMotion.glide
            addUpdateListener { keyboardAt(it.animatedValue as Float) }
            start()
        }
    }

    private fun keyboardAt(height: Float) {
        keyboard = height
        val root = rootView
        val at = IntArray(2).also(root::getLocationOnScreen)
        listener.onKeyboard(if (height <= 0f) null else (at[1] + root.height - height).roundToInt())
    }

    /** What takes touches, in this view's own coordinates: the bubbles and the line, not their shadow. */
    fun touchBounds(out: Rect) = out.set(shade, shade, width - shade, height - shade)

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.keyCode == KeyEvent.KEYCODE_BACK) {
            if (event.action == KeyEvent.ACTION_UP) listener.onClose()
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        val off = event.x < shade || event.y < shade || event.x > width - shade || event.y > height - shade
        if (event.actionMasked == MotionEvent.ACTION_OUTSIDE || event.actionMasked == MotionEvent.ACTION_DOWN && off) {
            listener.onClose()
            return true
        }
        return super.dispatchTouchEvent(event)
    }

    override fun onDetachedFromWindow() {
        removeCallbacks(typingTimeout)
        keyboardMove?.cancel()
        pull?.cancel()
        super.onDetachedFromWindow()
    }

    /** The view's height at [width] (the bubbles and their shadow). */
    fun measureFor(width: Int): Int {
        measure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
        return measuredHeight
    }

    companion object {
        const val SHADE_DP = 8f
        private const val RADIUS_DP = 18f
        private const val TAIL_DP = 7f

        /** The talk going on is at most this tall; with the history pulled in, this. */
        private const val SHUT_DP = 248f
        private const val OPEN_DP = 440f

        /** The dots go if no word of hers has come by then. */
        private const val THINK_MS = 90_000L
        private const val MINE = "mine"
        private const val HERS = "hers"
        private val BLANKS = Regex("\\s+")
    }
}

/** Three dots that rise in turn while she is about to answer; held still without motion. */
@SuppressLint("ViewConstructor")
private class TypingDots(context: Context, color: Int, private val motion: Boolean) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = color }
    private val r = context.dp(3f).toFloat()
    private val step = context.dp(9f).toFloat()
    private var phase = 0f
    private var spin: ValueAnimator? = null

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) =
        setMeasuredDimension((2 * step + 2 * r).toInt() + 1, (4 * r).toInt())

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (!motion) return
        spin = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 1_200L
            repeatCount = ValueAnimator.INFINITE
            interpolator = LinearInterpolator()
            addUpdateListener {
                phase = it.animatedValue as Float
                invalidate()
            }
            start()
        }
    }

    override fun onDetachedFromWindow() {
        spin?.cancel()
        spin = null
        super.onDetachedFromWindow()
    }

    override fun onDraw(canvas: Canvas) {
        for (i in 0..2) {
            // Each dot's turn is the first part of its cycle, a beat after the one before it.
            val t = ((phase - i * 0.18f) % 1f + 1f) % 1f
            val up = if (!motion) 0.4f else if (t < 0.6f) sin(PI * t / 0.6f).toFloat() else 0f
            paint.alpha = (255 * (0.35f + 0.65f * up)).toInt()
            canvas.drawCircle(r + i * step, height / 2f - up * r * 0.6f, r, paint)
        }
    }
}
