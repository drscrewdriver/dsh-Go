package io.github.ccch1mneyyy.dsh_app.phone.skydive

import java.util.Locale

/** What the capsule says: the task while it runs, the exception when there is one. Never telemetry. */
internal object HudFocusFormatter {
    data class Strings(
        val waitingConfirm: String,
        val safetyPaused: String,
        val reconnecting: String,
        val connecting: String,
        val steps: (Int) -> String,
    )

    data class State(
        val phase: String,
        val statusHint: String? = null,
        val pendingConfirm: Boolean = false,
        val voiceEnabled: Boolean = false,
        val micMuted: Boolean = false,
        val taskTitle: String? = null,
        val topPackage: String? = null,
        val appLabel: String? = null,
        val actionsExecuted: Int = 0,
    )

    data class Formatted(val primary: String, val indicator: HudStatusIndicator.Mode)

    private val KNOWN_APPS = mapOf(
        "com.android.settings" to "设置",
        "com.tencent.mm" to "微信",
        "com.eg.android.AlipayGphone" to "支付宝",
        "com.android.chrome" to "Chrome",
        "com.vivo.browser" to "浏览器",
        "com.android.browser" to "浏览器",
        "com.bbk.launcher2" to "桌面",
        "com.android.launcher3" to "桌面",
        "com.ss.android.ugc.aweme" to "抖音",
        "com.taobao.taobao" to "淘宝",
        "com.jingdong.app.mall" to "京东",
        "com.xingin.xhs" to "小红书",
        "tv.danmaku.bili" to "B站",
        "com.autonavi.minimap" to "高德地图",
        "com.sankuai.meituan" to "美团",
        "com.tencent.mobileqq" to "QQ",
        "com.android.contacts" to "联系人",
        "com.android.mms" to "信息",
        "com.android.camera" to "相机",
        "com.android.camera2" to "相机",
        "com.vivo.gallery" to "相册",
        "com.android.gallery3d" to "相册",
        "com.vivo.weather" to "天气",
        "com.android.calendar" to "日历",
        "com.android.deskclock" to "时钟",
        "com.android.calculator2" to "计算器",
    )

    fun friendlyAppName(topPackage: String?, appLabel: String? = null): String? {
        val cleanLabel = appLabel?.trim()?.takeIf { it.isNotEmpty() }
        if (cleanLabel != null) return cleanLabel.take(12)
        val pkg = topPackage?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        KNOWN_APPS[pkg]?.let { return it }
        val tail = pkg.substringAfterLast('.').trim()
        if (tail.isEmpty() || tail.equals("app", ignoreCase = true) || tail.equals("android", ignoreCase = true)) {
            return pkg.substringBeforeLast('.').substringAfterLast('.').takeIf { it.isNotEmpty() }
                ?.replaceFirstChar { it.titlecase(Locale.ROOT) }
        }
        return tail.replaceFirstChar { it.titlecase(Locale.ROOT) }.take(12)
    }

    fun format(state: State, strings: Strings): Formatted = when {
        state.pendingConfirm -> Formatted(strings.waitingConfirm, HudStatusIndicator.Mode.ASK)
        state.phase == SkydiveController.PHASE_PAUSED_SAFETY ->
            Formatted(strings.safetyPaused, HudStatusIndicator.Mode.PAUSED)
        state.phase == SkydiveController.PHASE_RECONNECTING ->
            Formatted(state.statusHint?.takeIf { it.isNotBlank() } ?: strings.reconnecting, HudStatusIndicator.Mode.RETRY)
        state.phase != SkydiveController.PHASE_STREAMING -> Formatted(strings.connecting, HudStatusIndicator.Mode.BUSY)
        else -> Formatted(
            primary = state.taskTitle?.trim()?.takeIf { it.isNotEmpty() }
                ?: friendlyAppName(state.topPackage, state.appLabel)
                ?: "Skydive",
            indicator = when {
                !state.voiceEnabled -> HudStatusIndicator.Mode.LIVE
                state.micMuted -> HudStatusIndicator.Mode.MUTED
                else -> HudStatusIndicator.Mode.VOICE
            },
        )
    }

    /** The opened capsule's line: where it is and how much it has done. */
    fun detail(state: State, strings: Strings): String = listOfNotNull(
        friendlyAppName(state.topPackage, state.appLabel),
        state.actionsExecuted.takeIf { it > 0 }?.let(strings.steps),
    ).joinToString(" · ")
}
