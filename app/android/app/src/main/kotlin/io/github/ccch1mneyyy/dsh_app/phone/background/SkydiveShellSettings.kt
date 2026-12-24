package io.github.ccch1mneyyy.dsh_app.phone.background

import android.annotation.SuppressLint
import android.app.ActivityManager
import android.content.Context
import android.content.pm.ProviderInfo
import android.os.Binder
import android.os.IBinder
import android.os.Process
import android.provider.Settings
import android.util.Log

internal fun SecurityException.isSkydiveSettingsFailure(uid: Int): Boolean {
    if (uid != Process.SHELL_UID) return false
    val reason = message ?: return false
    if (!reason.endsWith("does not match caller's uid $uid") &&
        !reason.endsWith("when getting content provider settings")) return false
    return stackTrace.any { it.className.startsWith("android.provider.Settings$") }
}

// The failed attempt has released its encoder and display. Never repeat input or app launches.
internal inline fun <T> withSkydiveSettings(
    uid: Int,
    install: (SecurityException) -> Unit,
    start: () -> T,
): T = try {
    start()
} catch (e: SecurityException) {
    if (!e.isSkydiveSettingsFailure(uid)) throw e
    install(e)
    start()
}

// A shell app_process has no AMS application record. Even a Context with the right
// opPackageName cannot acquire Settings as an app. Use the shell's external provider
// API only on ROMs that read Settings during virtual display or encoder setup.
@SuppressLint("PrivateApi", "BlockedPrivateApi")
internal fun installShellSettings(context: Context, failure: SecurityException) {
    val caller = failure.stackTrace.dropWhile { !it.className.startsWith("android.provider.Settings$") }
        .firstOrNull { !it.className.startsWith("android.provider.Settings$") }
    Log.w("DshSkydive", "Shell Settings lookup from $caller")
    try {
        val am = Class.forName("android.app.IActivityManager")
        val service = ActivityManager::class.java.getMethod("getService").invoke(null)
        val thread = Class.forName("android.app.ActivityThread")
        val holder = Class.forName("android.app.ContentProviderHolder")
        val install = thread.getDeclaredMethod("installProvider", Context::class.java, holder,
            ProviderInfo::class.java, Boolean::class.javaPrimitiveType, Boolean::class.javaPrimitiveType,
            Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        val release = am.getMethod("removeContentProviderExternalAsUser", String::class.java,
            IBinder::class.java, Int::class.javaPrimitiveType)
        val token = Binder()
        // UID 2000 belongs to user 0. Settings is hosted by system_server.
        val handle = am.getMethod("getContentProviderExternal", String::class.java,
            Int::class.javaPrimitiveType, IBinder::class.java, String::class.java)
            .invoke(service, Settings.AUTHORITY, 0, token, "DSH Skydive") ?: throw failure
        try {
            if (holder.getField("provider").get(handle) == null) throw failure
            install.invoke(thread.getMethod("currentActivityThread").invoke(null), context,
                handle, holder.getField("info").get(handle), false, true, true)
        } finally {
            release.invoke(service, Settings.AUTHORITY, token, 0)
        }
    } catch (e: ReflectiveOperationException) {
        Log.w("DshSkydive", "Shell Settings unavailable: ${(e.cause ?: e).javaClass.simpleName}")
        throw failure
    }
}
