package io.github.ccch1mneyyy.dsh_app.phone.skydive

/** Only finalized captions are evidence. A preview can still be edited or cancelled. */
internal class SkydiveTaskReport {
    @Volatile private var caption: String? = null
    @Volatile private var taskTitle: String? = null

    val text: String? get() = caption ?: taskTitle

    fun record(text: String) {
        if (text.isNotBlank()) caption = text.trim()
    }

    fun finish(title: String) {
        if (title.isNotBlank()) taskTitle = title.trim()
    }

    companion object {
        fun prompt(goal: String): String =
            "$goal\n\n当前操作的是 Android 手机。结束前核对最新画面，用文字标签简要回答原任务，" +
                "包含查到的结果或未完成的原因。不要为验证而重复提交，也不要复述密码或验证码。"
    }
}
