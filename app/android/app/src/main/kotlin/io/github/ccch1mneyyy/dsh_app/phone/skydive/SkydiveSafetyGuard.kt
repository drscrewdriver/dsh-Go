package io.github.ccch1mneyyy.dsh_app.phone.skydive

import io.github.ccch1mneyyy.dsh_app.BuildConfig
import io.github.ccch1mneyyy.dsh_app.phone.PhonePolicies
import io.github.ccch1mneyyy.dsh_app.phone.SafetyRules

/**
 * Pure-Kotlin safety guard for the autonomous Skydive vision loop.
 *
 * Reuses [SafetyRules.DEFAULT_DENY], [SafetyRules.SYSTEM_PACKAGES], [SafetyRules.OWN_PACKAGE],
 * [BuildConfig.APPLICATION_ID], and live [PhonePolicies] without modifying [SafetyGate].
 */
class SkydiveSafetyGuard(
    private val policiesProvider: () -> PhonePolicies = { PhonePolicies() },
    private val installedPackage: String = BuildConfig.APPLICATION_ID,
) {
    sealed class Verdict {
        object Allow : Verdict()
        data class Block(
            val rule: String,
            val reason: String,
            val packageName: String? = null,
            val pauseSession: Boolean = true,
        ) : Verdict()
    }

    private var consecutiveSmallIdrs: Int = 0

    @Synchronized
    fun resetFrameMonitor() {
        consecutiveSmallIdrs = 0
    }

    fun checkEnvironment(
        isLocked: Boolean,
        topPackage: String?,
        allowSettings: Boolean = false,
    ): Verdict {
        if (isLocked) {
            return Verdict.Block(
                rule = RULE_LOCKED,
                reason = "设备已锁屏，已拦截操控并等待人工解锁。",
            )
        }
        return checkPackage(topPackage, allowSettings)
    }

    fun checkPackage(pkg: String?, allowSettings: Boolean = false): Verdict {
        if (pkg.isNullOrBlank()) return Verdict.Allow
        val policies = policiesProvider()
        if (isOwnPackage(pkg) && !policies.unlocks.ownApp) {
            return Verdict.Block(
                rule = RULE_OWN_APP,
                reason = "已拦截对 DSH 自身界面的操控。",
                packageName = pkg,
            )
        }
        if (pkg in SafetyRules.DEFAULT_DENY || pkg in policies.denyPackages) {
            return Verdict.Block(
                rule = RULE_DENY_LIST,
                reason = "当前应用位于金融/隐私保护名单，已熔断暂停。",
                packageName = pkg,
            )
        }
        if (pkg in HARD_SECURITY_SYSTEM_PACKAGES) {
            return Verdict.Block(
                rule = RULE_SECURITY_SYSTEM,
                reason = "当前为系统安全/授权界面（$pkg），已硬拦截并暂停等待人工处理。",
                packageName = pkg,
            )
        }
        if (pkg == SETTINGS_PACKAGE) {
            if (allowSettings || policies.unlocks.systemPages) return Verdict.Allow
            return Verdict.Block(
                rule = RULE_SYSTEM_SETTINGS,
                reason = "系统设置默认受保护；如需试验请在实验室显式开启「放行系统设置」。",
                packageName = pkg,
            )
        }
        if (SafetyRules.isSystemPackage(pkg) && !policies.unlocks.systemPages) {
            return Verdict.Block(
                rule = RULE_SYSTEM_PACKAGE,
                reason = "当前为受保护的系统界面（$pkg），已熔断暂停。",
                packageName = pkg,
            )
        }
        return Verdict.Allow
    }

    fun checkKeyCode(keyCode: Int): Verdict {
        if (keyCode == KEYCODE_SLEEP || keyCode == KEYCODE_POWER) {
            return Verdict.Block(
                rule = RULE_FORBIDDEN_KEY,
                reason = "已拦截息屏/电源键（keyCode=$keyCode）。",
                pauseSession = false,
            )
        }
        return Verdict.Allow
    }

    /**
     * Tracks consecutive abnormally small IDR keyframes (< [SMALL_IDR_THRESHOLD_BYTES]) as a
     * black-frame / `FLAG_SECURE` signal. Once [BLACK_FRAME_IDR_THRESHOLD] consecutive small IDRs
     * are observed, trips `black_frame_suspect` and pauses for manual handoff.
     */
    @Synchronized
    fun recordIdrFrame(sizeBytes: Int, topPackage: String? = null): Verdict {
        if (sizeBytes < SMALL_IDR_THRESHOLD_BYTES) {
            consecutiveSmallIdrs++
            if (consecutiveSmallIdrs >= BLACK_FRAME_IDR_THRESHOLD) {
                return Verdict.Block(
                    rule = RULE_BLACK_FRAME,
                    reason = "连续检测到 $consecutiveSmallIdrs 帧极小关键帧（可能受 FLAG_SECURE 保护或黑屏），已暂停等待人工接管。",
                    packageName = topPackage,
                    pauseSession = true,
                )
            }
        } else {
            consecutiveSmallIdrs = 0
        }
        return Verdict.Allow
    }

    /** Exact package set refused for `launch_app` in privileged process pre-checks. */
    fun blockedLaunchPackages(allowSettings: Boolean = false): Set<String> {
        val policies = policiesProvider()
        val blocked = LinkedHashSet<String>()
        blocked += SafetyRules.DEFAULT_DENY
        blocked += policies.denyPackages
        blocked += HARD_SECURITY_SYSTEM_PACKAGES
        if (!policies.unlocks.ownApp) {
            blocked += SafetyRules.OWN_PACKAGE
            blocked += installedPackage
        }
        if (!policies.unlocks.systemPages) {
            blocked += SafetyRules.SYSTEM_PACKAGES
            if (allowSettings) blocked.remove(SETTINGS_PACKAGE)
        }
        return blocked
    }

    private fun isOwnPackage(pkg: String): Boolean =
        pkg == SafetyRules.OWN_PACKAGE || pkg == installedPackage

    companion object {
        const val SETTINGS_PACKAGE = "com.android.settings"

        const val RULE_LOCKED = "screen_locked"
        const val RULE_SCREEN_OFF = "screen_off"
        const val RULE_OWN_APP = "own_app"
        const val RULE_DENY_LIST = "deny_list"
        const val RULE_SECURITY_SYSTEM = "security_system_package"
        const val RULE_SYSTEM_SETTINGS = "system_settings"
        const val RULE_SYSTEM_PACKAGE = "system_package"
        const val RULE_FORBIDDEN_KEY = "forbidden_key"
        const val RULE_BLACK_FRAME = "black_frame_suspect"

        const val KEYCODE_POWER = 26
        const val KEYCODE_SLEEP = 223

        const val SMALL_IDR_THRESHOLD_BYTES = 1_200
        const val BLACK_FRAME_IDR_THRESHOLD = 3

        /**
         * Security-critical system surfaces that remain hard-blocked even when `allowSettings`
         * is enabled for `com.android.settings` experiments.
         */
        val HARD_SECURITY_SYSTEM_PACKAGES = setOf(
            "com.android.systemui",
            "com.android.permissioncontroller",
            "com.google.android.permissioncontroller",
            "com.android.packageinstaller",
            "com.google.android.packageinstaller",
            "com.miui.packageinstaller",
            "com.miui.securitycenter",
            "com.miui.securityadd",
            "com.miui.securitycore",
            "com.coloros.safecenter",
            "com.oplus.safecenter",
            "com.coloros.securitypermission",
            "com.oplus.securitypermission",
            "com.vivo.permissionmanager",
            "com.iqoo.secure",
            "com.huawei.systemmanager",
            "com.hihonor.systemmanager",
            "com.huawei.security",
            "com.hihonor.security",
            "com.samsung.android.lool",
            "com.samsung.android.sm",
            "com.android.keychain",
            "com.android.vpndialogs",
            "com.android.certinstaller",
        )
    }
}
