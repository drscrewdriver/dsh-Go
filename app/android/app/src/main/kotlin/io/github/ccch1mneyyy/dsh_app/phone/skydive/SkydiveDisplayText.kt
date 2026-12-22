package io.github.ccch1mneyyy.dsh_app.phone.skydive

import io.github.ccch1mneyyy.dsh_app.phone.Json

/** Preview payloads may be a command, an encoded command, or an actual caption. */
internal object SkydiveDisplayText {
    private val decorations = Regex("""[\x{1F300}-\x{1FAFF}\x{2600}-\x{27BF}\x{FE0F}\x{200D}]""")

    fun decode(raw: Any?): Any? {
        if (raw !is String) return raw
        val text = raw.trimStart()
        if (!text.startsWith("{") && !text.startsWith("[")) return raw
        return try {
            Json.parse(text)
        } catch (_: Json.JsonException) {
            // Never show an incomplete protocol fragment while its fields are streaming.
            null
        }
    }

    fun caption(value: Any?, commandType: String? = null, field: String? = null): String? {
        val obj = value as? Map<*, *>
        val kind = ((obj?.get("type") as? String) ?: commandType)?.removePrefix("computer.")
        if (field != null && field != "text" && field != "title") return null
        val source = (obj?.get("ink") as? Map<*, *>) ?: obj
        when (kind) {
            "ink" -> if (source?.get("tool") != "text1" && field != "text") return null
            "label", "label.updated", "platter", "task.activate", "task.finish", null -> Unit
            else -> return null
        }
        val raw = value as? String ?: source?.get("text") as? String ?: source?.get("title") as? String ?: return null
        return raw.take(SkydiveEvents.MAX_TEXT_CHARS)
    }

    fun visible(raw: String): String? {
        val text = caption(decode(raw)) ?: return null
        return decorations.replace(text, "").trim().ifEmpty { null }
    }
}
