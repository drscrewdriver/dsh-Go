package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.view.WindowManager
import io.github.ccch1mneyyy.dsh_app.phone.a11y.PhoneA11yService

/**
 * Resolves the best cross-app overlay window surface for Skydive annotations and HUD:
 * 1. Prefers the connected [PhoneA11yService] (`TYPE_ACCESSIBILITY_OVERLAY`) so OEM devices
 *    like vivo/OriginOS display overlays without requiring `SYSTEM_ALERT_WINDOW`.
 * 2. Falls back to `TYPE_APPLICATION_OVERLAY` when `Settings.canDrawOverlays` is granted.
 * 3. Returns `null` when neither is available so Skydive gracefully falls back to in-app UI.
 */
class SkydiveOverlayHost(private val appContext: Context) {

    data class OverlayTarget(
        val mode: String,
        val windowType: Int,
        val windowContext: Context,
        val windowManager: WindowManager,
    )

    fun resolveTarget(): OverlayTarget? = resolveTargets().firstOrNull()

    /**
     * Returns candidate overlay targets in priority order so callers can seamlessly fall back
     * from `TYPE_ACCESSIBILITY_OVERLAY` to `TYPE_APPLICATION_OVERLAY` if `addView` throws.
     */
    fun resolveTargets(): List<OverlayTarget> {
        val out = ArrayList<OverlayTarget>(2)
        val svc = PhoneA11yService.instance
        if (svc != null) {
            val ctx = runCatching { svc.overlayWindowContext() }.getOrNull() ?: svc
            val wm = ctx.getSystemService(WindowManager::class.java)
            if (wm != null) {
                out += OverlayTarget(
                    mode = MODE_ACCESSIBILITY,
                    windowType = WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                    windowContext = ctx,
                    windowManager = wm,
                )
            }
        }

        if (canDrawOverlays()) {
            val wm = appContext.getSystemService(WindowManager::class.java)
            if (wm != null) {
                @Suppress("DEPRECATION")
                val windowType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                } else {
                    WindowManager.LayoutParams.TYPE_PHONE
                }
                out += OverlayTarget(
                    mode = MODE_APPLICATION,
                    windowType = windowType,
                    windowContext = appContext,
                    windowManager = wm,
                )
            }
        }
        return out
    }

    fun canDrawOverlays(): Boolean =
        runCatching { Settings.canDrawOverlays(appContext) }.getOrDefault(false)

    fun overlayStatus(): Map<String, Any?> {
        val a11y = PhoneA11yService.isConnected()
        val canDraw = canDrawOverlays()
        val mode = when {
            a11y -> MODE_ACCESSIBILITY
            canDraw -> MODE_APPLICATION
            else -> MODE_NONE
        }
        return linkedMapOf(
            "available" to (mode != MODE_NONE),
            "mode" to mode,
            "canDrawOverlays" to canDraw,
        )
    }

    fun openOverlaySettings(): Boolean {
        val pkgUri = Uri.parse("package:${appContext.packageName}")
        val overlayIntent = Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, pkgUri)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (runCatching { appContext.startActivity(overlayIntent) }.isSuccess) {
            return true
        }
        val appDetails = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, pkgUri)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return runCatching { appContext.startActivity(appDetails) }.isSuccess
    }

    companion object {
        const val MODE_ACCESSIBILITY = "accessibility"
        const val MODE_APPLICATION = "application"
        const val MODE_NONE = "none"
    }
}
