package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.content.Intent
import android.content.res.Configuration
import android.graphics.SurfaceTexture
import android.os.Build
import android.view.Surface
import android.view.TextureView
import android.view.WindowInsets
import android.view.WindowManager
import androidx.annotation.RequiresApi
import io.github.ccch1mneyyy.dsh_app.R
import io.github.ccch1mneyyy.dsh_app.i18n.AppStrings
import io.github.ccch1mneyyy.dsh_app.pet.SafeArea
import io.github.ccch1mneyyy.dsh_app.phone.a11y.CapsuleState
import io.github.ccch1mneyyy.dsh_app.phone.a11y.MarkLook
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayPalette
import io.github.ccch1mneyyy.dsh_app.phone.a11y.OverlayScreen
import io.github.ccch1mneyyy.dsh_app.theme.ThemeAccent

/** Only the virtual display is streamed. This view-only window stays on the main display. */
@RequiresApi(Build.VERSION_CODES.R)
internal class SkydivePreviewWindow(
    private val target: SkydiveOverlayHost.OverlayTarget,
    private val width: Int,
    private val height: Int,
    private val onStop: () -> Unit,
    private val onSurface: (Surface?) -> Unit,
) : OverlayScreen.Actions, TextureView.SurfaceTextureListener {
    private val ctx = target.windowContext
    private val screen = OverlayScreen(
        ctx, target.windowManager, OverlayPalette.island(ThemeAccent.notificationColor(ctx)), ::safeArea, this,
    )
    private val video = object : TextureView(ctx) {
        override fun onConfigurationChanged(newConfig: Configuration) {
            super.onConfigurationChanged(newConfig)
            screen.relayout()
        }
    }
    private var surface: Surface? = null
    private var waiting = true
    private var closed = false

    private fun safeArea(): SafeArea {
        val metrics = target.windowManager.currentWindowMetrics
        val bars = metrics.windowInsets.getInsetsIgnoringVisibility(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
        return SafeArea(metrics.bounds.width(), metrics.bounds.height(), bars.left, bars.top, bars.right, bars.bottom)
    }

    fun show(): Boolean {
        screen.params.type = target.windowType
        screen.params.flags = screen.params.flags or WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED
        video.surfaceTextureListener = this
        screen.attachVideo(video, width, height)
        update(null, 0)
        return screen.show(AppStrings.get(ctx, R.string.overlay_window_title), hidden = false)
    }

    fun update(app: String?, steps: Int) {
        screen.render(CapsuleState(
            line = app ?: "Skydive", look = MarkLook.RUNNING, paused = false, stopped = false,
            expandable = false, unlocked = false, unlockedLine = null, meta = null, steps = emptyList(),
            sub = AppStrings.get(ctx, R.string.skydive_hud_steps, steps),
        ))
    }

    override fun touched() = Unit
    override fun stop() = onStop()
    override fun back() {
        val launch = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName) ?: return
        runCatching { ctx.startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    override fun minimized(min: Boolean) {
        if (min) unbind() else video.surfaceTexture?.let(::bind)
    }

    private fun bind(texture: SurfaceTexture) {
        if (closed || screen.isMinimized || surface != null) return
        texture.setDefaultBufferSize(width, height)
        surface = Surface(texture)
        onSurface(surface)
    }

    private fun unbind() {
        val old = surface ?: return
        surface = null
        onSurface(null)
        old.release()
        waiting = true
        if (!closed) screen.showFrame(null, AppStrings.get(ctx, R.string.overlay_preview_waiting))
    }

    override fun onSurfaceTextureAvailable(texture: SurfaceTexture, width: Int, height: Int) = bind(texture)

    override fun onSurfaceTextureSizeChanged(texture: SurfaceTexture, width: Int, height: Int) = Unit

    override fun onSurfaceTextureUpdated(texture: SurfaceTexture) {
        if (waiting && surface != null) {
            waiting = false
            screen.videoReady()
        }
    }

    override fun onSurfaceTextureDestroyed(texture: SurfaceTexture): Boolean {
        unbind()
        return true
    }

    fun close() {
        closed = true
        unbind()
        screen.remove(animated = false)
    }
}
