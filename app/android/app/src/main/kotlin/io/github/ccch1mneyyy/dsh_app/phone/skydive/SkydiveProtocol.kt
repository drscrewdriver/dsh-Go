package io.github.ccch1mneyyy.dsh_app.phone.skydive

import io.github.ccch1mneyyy.dsh_app.phone.Json
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.math.BigDecimal
import java.net.HttpURLConnection
import java.net.URL
import java.time.Instant
import java.util.Locale
import java.util.UUID

const val DEFAULT_SD_URL = "https://chatgpt.com/realtime/sd"

data class SkydiveCredentials(
    val accessToken: String,
    val accountId: String,
) {
    override fun toString(): String =
        "SkydiveCredentials(accessToken=<redacted>, accountId=${if (accountId.isBlank()) "" else "<set>"})"
}

data class SkydiveSessionConfig(
    val platform: String = "macos",
    val reasoningEffort: String = "low",
    val model: String? = "sd-fast",
    val enableDrawing: Boolean = true,
    val enablePreviews: Boolean = true,
    val enableExtensions: Boolean = true,
)

data class SkydiveHandshakeResponse(
    val sessionId: String,
    val answerSdp: String,
)

sealed class SkydiveHandshakeException(val code: String, message: String) : Exception(message) {
    class Unauthorized(
        message: String = "Skydive authentication expired or invalid (HTTP 401)",
    ) : SkydiveHandshakeException("unauthorized", message)

    class Forbidden(
        val detail: String,
    ) : SkydiveHandshakeException("forbidden", detail.ifBlank { "Skydive access forbidden (HTTP 403)" })

    class HttpError(
        val status: Int,
        val body: String,
    ) : SkydiveHandshakeException("http_error", "Skydive handshake failed (HTTP $status): $body")

    class TransportError(
        cause: Throwable,
    ) : SkydiveHandshakeException("transport_error", cause.message ?: cause.javaClass.simpleName) {
        init {
            initCause(cause)
        }
    }
}

object SkydiveHandshakeClient {
    private const val USER_AGENT = "Skydive/1.0 (macOS) SkydiveEvents/1"
    private const val OAI_CLIENT_VERSION = "26.1212.21740"
    private const val X_SKYDIVE_PREVIEW = "1"
    private const val MODEL_FAST = "sd-fast"
    private const val MODEL_ULTRAFAST = "sd-ultrafast"
    private const val MAX_RESPONSE_BYTES = 1024 * 1024
    private const val FORBIDDEN_BODY_LIMIT = 300
    private const val HTTP_ERROR_BODY_LIMIT = 500
    private val MODEL_SLUG_REGEX = Regex("^[a-z0-9][a-z0-9_-]{0,63}$")

    fun isValidModelSlug(slug: String): Boolean = MODEL_SLUG_REGEX.matches(slug)

    fun resolveModel(speed: String, explicitModel: String? = null): String {
        val explicit = explicitModel?.trim()
        if (!explicit.isNullOrEmpty()) {
            require(isValidModelSlug(explicit)) { "Invalid Skydive model slug: $explicit" }
            return explicit
        }
        return when (speed.trim().lowercase(Locale.ROOT)) {
            "ultrafast", "ultra-fast", "ultra_fast", "sd-ultrafast", "sd_ultrafast" -> MODEL_ULTRAFAST
            else -> MODEL_FAST
        }
    }

    fun buildHandshakeBody(offerSdp: String, config: SkydiveSessionConfig): String {
        val normalizedPlatform = when (config.platform.trim().lowercase(Locale.ROOT)) {
            "windows" -> "windows"
            else -> "macos"
        }
        val normalizedReasoning = when (config.reasoningEffort.trim().lowercase(Locale.ROOT)) {
            "low", "medium", "high", "xhigh" -> config.reasoningEffort.trim().lowercase(Locale.ROOT)
            else -> "low"
        }
        val drawingSupported = if (config.enableDrawing) {
            listOf("ink", "annotations.clear")
        } else {
            emptyList()
        }
        val previews = if (config.enablePreviews) {
            listOf("label_text")
        } else {
            emptyList()
        }
        val computer = linkedMapOf<String, Any?>(
            "platform" to normalizedPlatform,
            "reasoning_effort" to normalizedReasoning,
            "drawing" to linkedMapOf("supported" to drawingSupported),
            "previews" to previews,
            "timing" to linkedMapOf(
                "sleep_mode" to "relative",
                "client_monotonic" to true,
                "client_action_freshness" to true,
            ),
        )
        if (config.enableExtensions) {
            computer["command_extensions"] = listOf("confirm", "hangup")
        }
        val session = linkedMapOf<String, Any?>(
            "type" to "skydive",
        )
        val model = config.model?.trim()
        if (!model.isNullOrEmpty()) {
            require(isValidModelSlug(model)) { "Invalid Skydive model slug: $model" }
            session["model"] = model
        }
        session["computer"] = computer

        val root = linkedMapOf<String, Any?>(
            "session" to session,
            "transport" to linkedMapOf(
                "type" to "webrtc",
                "sdp" to offerSdp,
            ),
        )
        return Json.write(root)
    }

    fun createSession(
        creds: SkydiveCredentials,
        offerSdp: String,
        config: SkydiveSessionConfig,
        sdUrl: String = DEFAULT_SD_URL,
        timeoutMs: Int = 15_000,
    ): SkydiveHandshakeResponse {
        val bodyBytes = buildHandshakeBody(offerSdp, config).toByteArray(Charsets.UTF_8)
        var conn: HttpURLConnection? = null
        try {
            val url = URL(sdUrl)
            conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = timeoutMs
                readTimeout = timeoutMs
                doOutput = true
                // Never follow redirects automatically so Authorization is never forwarded elsewhere.
                instanceFollowRedirects = false
                setRequestProperty("Authorization", "Bearer ${creds.accessToken}")
                setRequestProperty("ChatGPT-Account-ID", creds.accountId)
                setRequestProperty("User-Agent", USER_AGENT)
                setRequestProperty("OAI-Client-Version", OAI_CLIENT_VERSION)
                setRequestProperty("X-Skydive-Preview", X_SKYDIVE_PREVIEW)
                setRequestProperty("Content-Type", "application/json")
                setFixedLengthStreamingMode(bodyBytes.size)
            }
            conn.outputStream.use { it.write(bodyBytes) }
            val status = conn.responseCode
            val stream = if (status in 200..299) conn.inputStream else conn.errorStream
            val responseText = stream?.use { readBoundedUtf8(it) }.orEmpty()

            return when (status) {
                HttpURLConnection.HTTP_CREATED -> parseHandshakeResponse(responseText)
                HttpURLConnection.HTTP_UNAUTHORIZED -> throw SkydiveHandshakeException.Unauthorized()
                HttpURLConnection.HTTP_FORBIDDEN ->
                    throw SkydiveHandshakeException.Forbidden(responseText.take(FORBIDDEN_BODY_LIMIT))
                else ->
                    throw SkydiveHandshakeException.HttpError(status, responseText.take(HTTP_ERROR_BODY_LIMIT))
            }
        } catch (e: SkydiveHandshakeException) {
            throw e
        } catch (e: IOException) {
            throw SkydiveHandshakeException.TransportError(e)
        } catch (e: SecurityException) {
            throw SkydiveHandshakeException.TransportError(e)
        } finally {
            conn?.disconnect()
        }
    }

    internal fun hasValidH264VideoAnswer(answerSdp: String): Boolean {
        var inActiveVideo = false
        for (rawLine in answerSdp.lineSequence()) {
            val line = rawLine.trim()
            if (line.startsWith("m=", ignoreCase = true)) {
                inActiveVideo = false
                if (line.startsWith("m=video ", ignoreCase = true)) {
                    val parts = line.split(' ').filter { it.isNotEmpty() }
                    val port = parts.getOrNull(1)?.toIntOrNull()
                    if (port != null && port > 0) {
                        inActiveVideo = true
                    }
                }
            } else if (inActiveVideo &&
                line.startsWith("a=rtpmap:", ignoreCase = true) &&
                line.contains("H264/90000", ignoreCase = true)
            ) {
                return true
            }
        }
        return false
    }

    private fun parseHandshakeResponse(body: String): SkydiveHandshakeResponse {
        val parsed = try {
            Json.parse(body) as? Map<*, *>
        } catch (_: Json.JsonException) {
            null
        } ?: throw SkydiveHandshakeException.HttpError(
            HttpURLConnection.HTTP_CREATED,
            "Malformed JSON handshake response: ${body.take(HTTP_ERROR_BODY_LIMIT)}",
        )
        val sessionId = (parsed["session"] as? Map<*, *>)?.get("id") as? String
        val answerSdp = (parsed["transport"] as? Map<*, *>)?.get("sdp") as? String
        if (sessionId.isNullOrBlank() || answerSdp.isNullOrBlank()) {
            throw SkydiveHandshakeException.HttpError(
                HttpURLConnection.HTTP_CREATED,
                "Missing session.id or transport.sdp in handshake response",
            )
        }
        if (!hasValidH264VideoAnswer(answerSdp)) {
            throw SkydiveHandshakeException.HttpError(
                HttpURLConnection.HTTP_CREATED,
                "Answer SDP does not accept active H264/90000 video",
            )
        }
        return SkydiveHandshakeResponse(sessionId = sessionId, answerSdp = answerSdp)
    }

    private fun readBoundedUtf8(input: InputStream): String {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(4096)
        var total = 0
        while (total < MAX_RESPONSE_BYTES) {
            val n = input.read(buf, 0, minOf(buf.size, MAX_RESPONSE_BYTES - total))
            if (n <= 0) break
            out.write(buf, 0, n)
            total += n
        }
        return out.toString(Charsets.UTF_8.name())
    }
}

sealed class SkydiveCoord {
    data class Absolute(val value: Double) : SkydiveCoord()
    data class Relative(val value: Double) : SkydiveCoord()
    data class Scalar(val value: Double) : SkydiveCoord()
}

data class SkydivePoint(
    val x: Double,
    val y: Double,
)

data class SkydiveSize(
    val width: Double,
    val height: Double,
)

data class SkydiveCommandStyle(
    val fill: String? = null,
    val stroke: String? = null,
    val color: String? = null,
    val width: Double? = null,
    val textStyle: String? = null,
)

sealed class SkydiveCommand {
    data class Move(val x: SkydiveCoord, val y: SkydiveCoord) : SkydiveCommand()
    data class Click(val button: String?, val x: SkydiveCoord?, val y: SkydiveCoord?) : SkydiveCommand()
    data class Drag(val x: SkydiveCoord?, val y: SkydiveCoord?) : SkydiveCommand()
    data object Release : SkydiveCommand()
    data class Scroll(
        val dx: SkydiveCoord?,
        val dy: SkydiveCoord?,
        val x: SkydiveCoord?,
        val y: SkydiveCoord?,
    ) : SkydiveCommand()

    data class Sleep(val ms: Double?) : SkydiveCommand()
    data class Press(val key: String?) : SkydiveCommand()
    data class Text(val text: String) : SkydiveCommand()
    data object Stop : SkydiveCommand()
    data object Wait : SkydiveCommand()
    data class Fling(
        val x: SkydiveCoord?,
        val y: SkydiveCoord?,
        val dx: SkydiveCoord?,
        val dy: SkydiveCoord?,
        val durationMs: Long?,
    ) : SkydiveCommand()

    data class Pinch(
        val x: SkydiveCoord?,
        val y: SkydiveCoord?,
        val scale: Double?,
        val span: Double?,
        val durationMs: Long?,
    ) : SkydiveCommand()

    data class LongPress(val x: SkydiveCoord?, val y: SkydiveCoord?, val ms: Long?) : SkydiveCommand()
    data class Gesture(val name: String) : SkydiveCommand()
    data class LaunchApp(val app: String) : SkydiveCommand()
    data class TapText(val text: String) : SkydiveCommand()

    // Drawing & screen annotation commands (opendyv-protocol)
    data class DrawRect(
        val kind: String,
        val id: String?,
        val origin: SkydivePoint,
        val to: SkydivePoint?,
        val size: SkydiveSize?,
        val style: SkydiveCommandStyle = SkydiveCommandStyle(),
    ) : SkydiveCommand()

    data class DrawCircle(
        val id: String?,
        val center: SkydivePoint,
        val radius: Double,
        val style: SkydiveCommandStyle = SkydiveCommandStyle(),
    ) : SkydiveCommand()

    data class DrawArc(
        val id: String?,
        val center: SkydivePoint,
        val radius: Double,
        val startDegrees: Double,
        val endDegrees: Double,
        val style: SkydiveCommandStyle = SkydiveCommandStyle(),
    ) : SkydiveCommand()

    data class DrawAngle(
        val id: String?,
        val vertex: SkydivePoint,
        val from: SkydivePoint?,
        val to: SkydivePoint?,
        val radius: Double?,
        val startDegrees: Double?,
        val endDegrees: Double?,
        val label: String?,
        val style: SkydiveCommandStyle = SkydiveCommandStyle(),
    ) : SkydiveCommand()

    data class DrawLine(
        val id: String?,
        val from: SkydivePoint,
        val to: SkydivePoint,
        val style: SkydiveCommandStyle = SkydiveCommandStyle(),
    ) : SkydiveCommand()

    data class DrawPolyline(
        val id: String?,
        val points: List<SkydivePoint>,
        val style: SkydiveCommandStyle = SkydiveCommandStyle(),
    ) : SkydiveCommand()

    data class DrawPlatter(
        val id: String?,
        val at: SkydivePoint,
        val size: SkydiveSize?,
        val text: String?,
        val style: SkydiveCommandStyle = SkydiveCommandStyle(),
        val positioned: Boolean = true,
    ) : SkydiveCommand()

    data class DrawLabel(
        val id: String?,
        val at: SkydivePoint,
        val text: String,
        val style: SkydiveCommandStyle = SkydiveCommandStyle(),
        val positioned: Boolean = true,
    ) : SkydiveCommand()

    data class DrawInk(
        val id: String?,
        val tool: String,
        val gesture: String,
        val color: String?,
        val size: Double?,
        val points: List<SkydivePoint>,
        val text: String?,
    ) : SkydiveCommand()

    data object ClearAnnotations : SkydiveCommand()

    // Interactive control & task lifecycle commands
    data class Confirm(val text: String?) : SkydiveCommand()
    data object CancelConfirmation : SkydiveCommand()
    data object Hangup : SkydiveCommand()
    data class TaskActivate(val taskId: String?, val title: String?) : SkydiveCommand()
    data class TaskFinish(val taskId: String?, val title: String?) : SkydiveCommand()
    data class TaskDismiss(val taskId: String?, val title: String?) : SkydiveCommand()

    data class Unknown(val rawType: String) : SkydiveCommand()
}

data class SkydiveCommandUpdate(
    val op: String,
    val commandId: String,
    val inputVideoCaptureNtpMs: Long?,
    val command: SkydiveCommand,
)

data class SkydivePreviewUpdate(
    val op: String,
    val commandId: String,
    val commandType: String? = null,
    val preview: String? = null,
    val appendText: String? = null,
    val appendPoints: List<SkydivePoint> = emptyList(),
    val field: String? = null,
    val anchorPoint: SkydivePoint? = null,
    val color: String? = null,
    val textStyle: String? = null,
    val fill: String? = null,
    val size: SkydiveSize? = null,
)

sealed class SkydiveServerEvent {
    data class SessionCreated(val sessionId: String?, val rawJson: String) : SkydiveServerEvent()
    data object InputAccepted : SkydiveServerEvent()
    data class ComputerCommands(
        val batchSeq: Long?,
        val updates: List<SkydiveCommandUpdate>,
        val previewUpdates: List<SkydivePreviewUpdate> = emptyList(),
    ) : SkydiveServerEvent()

    data class ComputerLabelUpdated(val labelId: String?, val title: String?) : SkydiveServerEvent()
    data object AudioClear : SkydiveServerEvent()
    data object SafetyStarted : SkydiveServerEvent()
    data class SafetyFinished(val outcome: String? = null, val explanation: String? = null) : SkydiveServerEvent()
    data object TelemetryReport : SkydiveServerEvent()
    data class Error(val code: String?, val message: String?) : SkydiveServerEvent()
    data class SessionClosed(val reason: String? = null, val message: String? = null) : SkydiveServerEvent()
    data class Other(val eventType: String) : SkydiveServerEvent()
}

data class SkydiveCommandResult(
    val commandId: String,
    val status: String,
    val timestamp: Double,
    val code: String? = null,
) {
    companion object {
        fun succeeded(commandId: String, timestamp: Double): SkydiveCommandResult =
            SkydiveCommandResult(commandId = commandId, status = "succeeded", timestamp = timestamp, code = null)

        fun failed(commandId: String, timestamp: Double, code: String): SkydiveCommandResult =
            SkydiveCommandResult(commandId = commandId, status = "failed", timestamp = timestamp, code = code)
    }
}

object SkydiveEvents {
    const val MAX_TEXT_CHARS = 512
    const val MAX_ERASER_POINTS = 512

    private val PREVIEW_OPS = setOf("begin", "delta", "cancelled", "cancel")

    fun parseServerEvent(rawJson: String): SkydiveServerEvent {
        val root = try {
            Json.parse(rawJson) as? Map<*, *>
        } catch (_: Json.JsonException) {
            null
        } ?: return SkydiveServerEvent.Other("")

        return when (val type = root["type"] as? String ?: "") {
            "session.created" -> {
                val sessionId = (root["session"] as? Map<*, *>)?.get("id") as? String
                SkydiveServerEvent.SessionCreated(sessionId = sessionId, rawJson = rawJson)
            }
            "input.accepted" -> SkydiveServerEvent.InputAccepted
            "computer.commands" -> parseComputerCommands(root)
            "computer.label.updated" -> SkydiveServerEvent.ComputerLabelUpdated(
                labelId = asStringOrNumber(root["label_id"]),
                title = (root["title"] as? String)?.take(MAX_TEXT_CHARS),
            )
            "audio_clear" -> SkydiveServerEvent.AudioClear
            "computer.safety.started" -> SkydiveServerEvent.SafetyStarted
            "computer.safety.finished" -> SkydiveServerEvent.SafetyFinished(
                outcome = root["outcome"] as? String,
                explanation = root["explanation"] as? String,
            )
            "telemetry.report", "telemetry.frame" -> SkydiveServerEvent.TelemetryReport
            "error" -> {
                val nested = root["error"] as? Map<*, *>
                val code = (root["code"] as? String) ?: (nested?.get("code") as? String)
                val baseMsg = (root["message"] as? String) ?: (nested?.get("message") as? String)
                val param = ((root["param"] as? String) ?: (nested?.get("param") as? String))
                    ?.trim()?.takeIf { it.isNotEmpty() }
                val message = if (param != null) {
                    if (!baseMsg.isNullOrEmpty()) "$baseMsg (param: $param)" else "param: $param"
                } else {
                    baseMsg
                }
                SkydiveServerEvent.Error(code = code, message = message)
            }
            "session.closed", "closed" -> SkydiveServerEvent.SessionClosed(
                reason = root["reason"] as? String,
                message = root["message"] as? String,
            )
            else -> SkydiveServerEvent.Other(type)
        }
    }

    fun buildInputTextAppend(text: String): String {
        val payload = linkedMapOf<String, Any?>(
            "type" to "input.text.append",
            "event_id" to "event_${UUID.randomUUID().toString().replace("-", "")}",
            "submission_id" to UUID.randomUUID().toString(),
            "text" to text,
            "source" to "typed",
        )
        return Json.write(payload)
    }

    fun buildAnnotationsClear(): String = Json.write(linkedMapOf<String, Any?>("type" to "annotations.clear"))

    fun buildAudioClear(): String = Json.write(linkedMapOf<String, Any?>("type" to "audio_clear"))

    fun buildCommandResults(results: List<SkydiveCommandResult>): String {
        val items = results.map { r ->
            val obj = linkedMapOf<String, Any?>(
                "command_id" to r.commandId,
                "status" to r.status,
                "timestamp" to PlainJsonFloat(r.timestamp),
            )
            if (r.status != "succeeded" && !r.code.isNullOrEmpty()) {
                obj["code"] = r.code
            }
            obj
        }
        val payload = linkedMapOf<String, Any?>(
            "type" to "computer.command.results",
            "event_id" to UUID.randomUUID().toString(),
            "results" to items,
        )
        return Json.write(payload)
    }

    fun summarizeCommand(cmd: SkydiveCommand): String = when (cmd) {
        is SkydiveCommand.Move -> "move(${formatCoord(cmd.x)}, ${formatCoord(cmd.y)})"
        is SkydiveCommand.Click -> {
            val btn = cmd.button ?: "left"
            val xy = formatOptionalPair(cmd.x, cmd.y)
            if (xy.isEmpty()) "click($btn)" else "click($btn, $xy)"
        }
        is SkydiveCommand.Drag -> {
            val xy = formatOptionalPair(cmd.x, cmd.y)
            if (xy.isEmpty()) "drag" else "drag($xy)"
        }
        SkydiveCommand.Release -> "release"
        is SkydiveCommand.Scroll -> {
            val dx = cmd.dx?.let(::formatCoord) ?: "0"
            val dy = cmd.dy?.let(::formatCoord) ?: "0"
            "scroll(dx=$dx, dy=$dy)"
        }
        is SkydiveCommand.Sleep -> "sleep(${cmd.ms?.toLong() ?: 0}ms)"
        is SkydiveCommand.Press -> "press(${cmd.key.orEmpty()})"
        is SkydiveCommand.Text -> "text(len=${cmd.text.length})"
        SkydiveCommand.Stop -> "stop"
        SkydiveCommand.Wait -> "wait"
        is SkydiveCommand.Fling -> {
            val dx = cmd.dx?.let(::formatCoord) ?: "0"
            val dy = cmd.dy?.let(::formatCoord) ?: "default"
            "fling(dx=$dx, dy=$dy)"
        }
        is SkydiveCommand.Pinch -> "pinch(scale=${cmd.scale ?: 1.6})"
        is SkydiveCommand.LongPress -> "long_press(${cmd.ms ?: 650}ms)"
        is SkydiveCommand.Gesture -> "gesture(${cmd.name})"
        is SkydiveCommand.LaunchApp -> "launch_app(${cmd.app})"
        is SkydiveCommand.TapText -> "tap_text(${cmd.text.take(24)})"
        is SkydiveCommand.DrawRect -> "${cmd.kind}(${formatPoint(cmd.origin)})"
        is SkydiveCommand.DrawCircle -> "circle(${formatPoint(cmd.center)}, r=${formatNum(cmd.radius)})"
        is SkydiveCommand.DrawArc -> "arc(${formatPoint(cmd.center)}, r=${formatNum(cmd.radius)})"
        is SkydiveCommand.DrawAngle -> "angle(${formatPoint(cmd.vertex)})"
        is SkydiveCommand.DrawLine -> "line(${formatPoint(cmd.from)}->${formatPoint(cmd.to)})"
        is SkydiveCommand.DrawPolyline -> "polyline(pts=${cmd.points.size})"
        is SkydiveCommand.DrawPlatter -> "platter(${cmd.text?.take(20) ?: formatPoint(cmd.at)})"
        is SkydiveCommand.DrawLabel -> "label(${cmd.text.take(24)})"
        is SkydiveCommand.DrawInk -> "ink(${cmd.tool}/${cmd.gesture}, pts=${cmd.points.size})"
        SkydiveCommand.ClearAnnotations -> "annotations.clear"
        is SkydiveCommand.Confirm -> "confirm(${cmd.text?.take(24) ?: ""})"
        SkydiveCommand.CancelConfirmation -> "confirm.cancel"
        SkydiveCommand.Hangup -> "hangup"
        is SkydiveCommand.TaskActivate -> "task.activate(${cmd.title?.take(24) ?: cmd.taskId.orEmpty()})"
        is SkydiveCommand.TaskFinish -> "task.finish(${cmd.title?.take(24) ?: cmd.taskId.orEmpty()})"
        is SkydiveCommand.TaskDismiss -> "task.dismiss(${cmd.title?.take(24) ?: cmd.taskId.orEmpty()})"
        is SkydiveCommand.Unknown -> "unknown(${cmd.rawType})"
    }

    fun commandTypeName(cmd: SkydiveCommand): String = when (cmd) {
        is SkydiveCommand.Move -> "computer.move"
        is SkydiveCommand.Click -> "computer.click"
        is SkydiveCommand.Drag -> "computer.drag"
        SkydiveCommand.Release -> "computer.release"
        is SkydiveCommand.Scroll -> "computer.scroll"
        is SkydiveCommand.Sleep -> "computer.sleep"
        is SkydiveCommand.Press -> "computer.press"
        is SkydiveCommand.Text -> "computer.text"
        SkydiveCommand.Stop -> "computer.stop"
        SkydiveCommand.Wait -> "computer.wait"
        is SkydiveCommand.Fling -> "computer.fling"
        is SkydiveCommand.Pinch -> "computer.pinch"
        is SkydiveCommand.LongPress -> "computer.long_press"
        is SkydiveCommand.Gesture -> "computer.gesture"
        is SkydiveCommand.LaunchApp -> "computer.launch_app"
        is SkydiveCommand.TapText -> "computer.tap_text"
        is SkydiveCommand.DrawRect -> "computer.${cmd.kind}"
        is SkydiveCommand.DrawCircle -> "computer.circle"
        is SkydiveCommand.DrawArc -> "computer.arc"
        is SkydiveCommand.DrawAngle -> "computer.angle"
        is SkydiveCommand.DrawLine -> "computer.line"
        is SkydiveCommand.DrawPolyline -> "computer.polyline"
        is SkydiveCommand.DrawPlatter -> "computer.platter"
        is SkydiveCommand.DrawLabel -> "computer.label"
        is SkydiveCommand.DrawInk -> "computer.ink"
        SkydiveCommand.ClearAnnotations -> "computer.annotations.clear"
        is SkydiveCommand.Confirm -> "computer.confirm"
        SkydiveCommand.CancelConfirmation -> "computer.confirm.cancel"
        SkydiveCommand.Hangup -> "computer.hangup"
        is SkydiveCommand.TaskActivate -> "computer.task.activate"
        is SkydiveCommand.TaskFinish -> "computer.task.finish"
        is SkydiveCommand.TaskDismiss -> "computer.task.dismiss"
        is SkydiveCommand.Unknown -> cmd.rawType.ifBlank { "computer.unknown" }
    }

    fun unixMillisDouble(): Double {
        val now = Instant.now()
        return now.epochSecond * 1000.0 + now.nano / 1_000_000.0
    }

    private fun parseComputerCommands(root: Map<*, *>): SkydiveServerEvent.ComputerCommands {
        val batchSeq = asLong(root["batch_seq"])
        val rawUpdates = root["updates"] as? List<*> ?: emptyList<Any?>()
        val parsedUpdates = ArrayList<SkydiveCommandUpdate>(rawUpdates.size)
        val previewUpdates = ArrayList<SkydivePreviewUpdate>()
        for (entry in rawUpdates) {
            val item = entry as? Map<*, *> ?: continue
            val op = (item["op"] as? String)?.trim()?.lowercase(Locale.ROOT).orEmpty()
            val commandId = (item["command_id"] as? String)?.takeIf { it.isNotBlank() }
                ?: (item["id"] as? String)?.takeIf { it.isNotBlank() }
                ?: continue

            // Iron rule: preview ops (begin/delta/cancelled/cancel) NEVER enter `updates`,
            // never execute input actions, and never receive a `computer.command.results` ACK.
            if (op in PREVIEW_OPS) {
                val preview = SkydiveDisplayText.decode(item["preview"])
                val payload = preview as? Map<*, *> ?: item["command"] as? Map<*, *>
                val commandType = (payload?.get("type") as? String) ?: (item["command_type"] as? String)
                val field = item["field"] as? String
                val previewText = SkydiveDisplayText.caption(preview, commandType, field)
                val rawAppend = item["append"]
                val appendText = if (rawAppend is String) {
                    SkydiveDisplayText.caption(SkydiveDisplayText.decode(rawAppend), commandType, field)
                } else null
                val ink = (payload?.get("ink") as? Map<*, *>) ?: payload
                val inkTool = (ink?.get("tool") as? String)?.trim()?.lowercase(Locale.ROOT)
                val isTextInk = inkTool == "text1" || inkTool == "text" || inkTool == "label"
                val points = rawAppend as? List<*> ?: if (op == "begin") ink?.get("points") as? List<*> else null
                val appendPoints = if (inkTool == "eraser" || isTextInk) emptyList()
                    else parsePointList(points)
                val styleMap = payload?.get("style") as? Map<*, *>
                val anchorPoint = parsePoint(payload?.get("at"))
                    ?: parsePoint(payload?.get("position"))
                    ?: parsePoint(payload?.get("origin"))
                    ?: pointFromXY(payload?.get("x"), payload?.get("y"))
                    ?: if (isTextInk || commandType?.lowercase(Locale.ROOT)?.let {
                            it.endsWith("label") || it.endsWith("platter") || it.endsWith("text1")
                        } == true) {
                        parsePoint((ink?.get("points") as? List<*>)?.firstOrNull())
                            ?: parsePoint((payload?.get("points") as? List<*>)?.firstOrNull())
                    } else {
                        null
                    }
                val previewColor = (ink?.get("color") as? String)
                    ?: (payload?.get("color") as? String)
                    ?: asStringOrJson(styleMap?.get("color"))
                    ?: asStringOrJson(styleMap?.get("stroke"))
                    ?: asStringOrJson(styleMap?.get("fill"))
                val previewTextStyle = asStringOrJson(styleMap?.get("text_style"))
                previewUpdates += SkydivePreviewUpdate(
                    op = op,
                    commandId = commandId,
                    commandType = commandType,
                    preview = previewText,
                    appendText = appendText,
                    appendPoints = appendPoints,
                    field = field,
                    anchorPoint = anchorPoint,
                    color = previewColor,
                    textStyle = previewTextStyle,
                    fill = asStringOrJson(styleMap?.get("fill")),
                    size = parseSize(payload?.get("size")),
                )
                continue
            }
            if (op.isNotEmpty() && op != "ready") continue

            val cmdMap = item["command"] as? Map<*, *> ?: continue
            val ntpMs = asLong(item["input_video_capture_ntp_ms"])
            parsedUpdates += SkydiveCommandUpdate(
                op = op,
                commandId = commandId,
                inputVideoCaptureNtpMs = ntpMs,
                command = parseCommand(cmdMap),
            )
        }
        return SkydiveServerEvent.ComputerCommands(
            batchSeq = batchSeq,
            updates = parsedUpdates,
            previewUpdates = previewUpdates,
        )
    }

    private fun parseCommand(cmd: Map<*, *>): SkydiveCommand {
        val rawType = (cmd["type"] as? String)?.trim().orEmpty()
        val kind = rawType.removePrefix("computer.").lowercase(Locale.ROOT)
        return when (kind) {
            "move" -> SkydiveCommand.Move(
                x = parseCoord(cmd["x"]) ?: SkydiveCoord.Scalar(0.0),
                y = parseCoord(cmd["y"]) ?: SkydiveCoord.Scalar(0.0),
            )
            "click" -> SkydiveCommand.Click(
                button = cmd["button"] as? String,
                x = parseCoord(cmd["x"]),
                y = parseCoord(cmd["y"]),
            )
            "drag" -> SkydiveCommand.Drag(
                x = parseCoord(cmd["x"]),
                y = parseCoord(cmd["y"]),
            )
            "release" -> SkydiveCommand.Release
            "scroll" -> SkydiveCommand.Scroll(
                dx = parseCoord(cmd["dx"]),
                dy = parseCoord(cmd["dy"]),
                x = parseCoord(cmd["x"]),
                y = parseCoord(cmd["y"]),
            )
            "sleep" -> SkydiveCommand.Sleep(ms = asDouble(cmd["ms"]))
            "press", "key" -> SkydiveCommand.Press(
                key = (cmd["key"] as? String) ?: (cmd["name"] as? String),
            )
            "text", "type" -> SkydiveCommand.Text(
                text = cmd["text"] as? String ?: "",
            )
            "stop" -> SkydiveCommand.Stop
            "wait" -> SkydiveCommand.Wait
            "fling" -> SkydiveCommand.Fling(
                x = parseCoord(cmd["x"]),
                y = parseCoord(cmd["y"]),
                dx = parseCoord(cmd["dx"]),
                dy = parseCoord(cmd["dy"]),
                durationMs = asLong(cmd["duration_ms"]),
            )
            "pinch" -> SkydiveCommand.Pinch(
                x = parseCoord(cmd["x"]),
                y = parseCoord(cmd["y"]),
                scale = asDouble(cmd["scale"]),
                span = asDouble(cmd["span"]),
                durationMs = asLong(cmd["duration_ms"]),
            )
            "long_press" -> SkydiveCommand.LongPress(
                x = parseCoord(cmd["x"]),
                y = parseCoord(cmd["y"]),
                ms = asLong(cmd["ms"]),
            )
            "gesture" -> SkydiveCommand.Gesture(
                name = (cmd["name"] as? String) ?: (cmd["gesture"] as? String) ?: "",
            )
            "back" -> SkydiveCommand.Gesture("back")
            "home" -> SkydiveCommand.Gesture("home")
            "recents" -> SkydiveCommand.Gesture("recents")
            "notifications" -> SkydiveCommand.Gesture("notifications")
            "launch_app", "open_app" -> SkydiveCommand.LaunchApp(
                app = (cmd["app"] as? String)
                    ?: (cmd["package"] as? String)
                    ?: (cmd["name"] as? String)
                    ?: "",
            )
            "tap_text", "click_text" -> SkydiveCommand.TapText(
                text = cmd["text"] as? String ?: "",
            )

            // Drawing & annotation commands
            "box", "rect", "fill" -> {
                val origin = parsePoint(cmd["origin"])
                    ?: parsePoint(cmd["from"])
                    ?: parsePoint(cmd["at"])
                    ?: pointFromXY(cmd["x"], cmd["y"])
                    ?: SkydivePoint(0.0, 0.0)
                SkydiveCommand.DrawRect(
                    kind = kind,
                    id = cmd["drawing_id"] as? String ?: cmd["id"] as? String,
                    origin = origin,
                    to = parsePoint(cmd["to"]),
                    size = parseSize(cmd["size"]),
                    style = parseStyle(cmd["style"]),
                )
            }
            "circle" -> {
                val center = parsePoint(cmd["center"])
                    ?: parsePoint(cmd["at"])
                    ?: pointFromXY(cmd["x"], cmd["y"])
                    ?: SkydivePoint(0.0, 0.0)
                SkydiveCommand.DrawCircle(
                    id = cmd["drawing_id"] as? String ?: cmd["id"] as? String,
                    center = center,
                    radius = asDouble(cmd["radius"]) ?: 32.0,
                    style = parseStyle(cmd["style"]),
                )
            }
            "arc" -> {
                val center = parsePoint(cmd["center"])
                    ?: parsePoint(cmd["at"])
                    ?: pointFromXY(cmd["x"], cmd["y"])
                    ?: SkydivePoint(0.0, 0.0)
                SkydiveCommand.DrawArc(
                    id = cmd["drawing_id"] as? String ?: cmd["id"] as? String,
                    center = center,
                    radius = asDouble(cmd["radius"]) ?: 32.0,
                    startDegrees = asDouble(cmd["start_degrees"]) ?: 0.0,
                    endDegrees = asDouble(cmd["end_degrees"]) ?: (asDouble(cmd["degrees"]) ?: 180.0),
                    style = parseStyle(cmd["style"]),
                )
            }
            "angle" -> {
                val pts = parsePointList(cmd["points"] as? List<*>)
                val explicitVertex = parsePoint(cmd["vertex"])
                    ?: parsePoint(cmd["center"])
                    ?: parsePoint(cmd["at"])
                    ?: parsePoint(cmd["origin"])
                    ?: pointFromXY(cmd["x"], cmd["y"])
                val vertex = explicitVertex
                    ?: pts.getOrNull(1)
                    ?: pts.firstOrNull()
                    ?: SkydivePoint(0.0, 0.0)
                val from = parsePoint(cmd["from"])
                    ?: parsePoint(cmd["ray1"])
                    ?: parsePoint(cmd["start"])
                    ?: parsePoint(cmd["a"])
                    ?: if (explicitVertex == null && pts.size >= 3) pts[0] else pts.getOrNull(0)?.takeIf { explicitVertex != null }
                val to = parsePoint(cmd["to"])
                    ?: parsePoint(cmd["ray2"])
                    ?: parsePoint(cmd["end"])
                    ?: parsePoint(cmd["b"])
                    ?: if (explicitVertex == null && pts.size >= 3) pts[2] else pts.getOrNull(1)?.takeIf { explicitVertex != null }
                val label = ((cmd["label"] as? String) ?: (cmd["text"] as? String))?.take(MAX_TEXT_CHARS)
                SkydiveCommand.DrawAngle(
                    id = cmd["drawing_id"] as? String ?: cmd["id"] as? String,
                    vertex = vertex,
                    from = from,
                    to = to,
                    radius = asDouble(cmd["radius"]),
                    startDegrees = asDouble(cmd["start_degrees"]) ?: asDouble(cmd["start_angle"]),
                    endDegrees = asDouble(cmd["end_degrees"]) ?: asDouble(cmd["end_angle"]) ?: asDouble(cmd["degrees"]),
                    label = label,
                    style = parseStyle(cmd["style"]),
                )
            }
            "line" -> {
                val from = parsePoint(cmd["from"]) ?: parsePoint(cmd["origin"]) ?: SkydivePoint(0.0, 0.0)
                val to = parsePoint(cmd["to"]) ?: parsePoint(cmd["at"]) ?: from
                SkydiveCommand.DrawLine(
                    id = cmd["drawing_id"] as? String ?: cmd["id"] as? String,
                    from = from,
                    to = to,
                    style = parseStyle(cmd["style"]),
                )
            }
            "polyline" -> SkydiveCommand.DrawPolyline(
                id = cmd["drawing_id"] as? String ?: cmd["id"] as? String,
                points = parsePointList(cmd["points"] as? List<*>),
                style = parseStyle(cmd["style"]),
            )
            "platter" -> {
                val at = parsePoint(cmd["at"])
                    ?: parsePoint(cmd["position"])
                    ?: parsePoint(cmd["origin"])
                    ?: pointFromXY(cmd["x"], cmd["y"])
                SkydiveCommand.DrawPlatter(
                    id = cmd["drawing_id"] as? String ?: cmd["id"] as? String,
                    at = at ?: SkydivePoint(0.5, 0.5),
                    positioned = at != null,
                    size = parseSize(cmd["size"]),
                    text = ((cmd["text"] as? String) ?: (cmd["title"] as? String))?.take(MAX_TEXT_CHARS),
                    style = parseStyle(cmd["style"]),
                )
            }
            "label" -> {
                val at = parsePoint(cmd["at"])
                    ?: parsePoint(cmd["position"])
                    ?: parsePoint(cmd["origin"])
                    ?: pointFromXY(cmd["x"], cmd["y"])
                val text = ((cmd["text"] as? String) ?: (cmd["title"] as? String) ?: "").take(MAX_TEXT_CHARS)
                SkydiveCommand.DrawLabel(
                    id = cmd["drawing_id"] as? String ?: cmd["id"] as? String,
                    at = at ?: SkydivePoint(40.0, 40.0),
                    positioned = at != null,
                    text = text,
                    style = parseStyle(cmd["style"]),
                )
            }
            "ink" -> parseInkCommand(cmd)
            "annotations.clear", "clear" -> SkydiveCommand.ClearAnnotations

            // Interactive control & task lifecycle commands
            "confirm" -> SkydiveCommand.Confirm(
                text = ((cmd["text"] as? String)
                    ?: (cmd["title"] as? String)
                    ?: (cmd["prompt"] as? String))?.take(MAX_TEXT_CHARS),
            )
            "confirm.cancel" -> SkydiveCommand.CancelConfirmation
            "hangup" -> SkydiveCommand.Hangup
            "task.activate" -> SkydiveCommand.TaskActivate(
                taskId = asStringOrNumber(cmd["task_id"]),
                title = (cmd["title"] as? String) ?: (cmd["text"] as? String),
            )
            "task.finish" -> SkydiveCommand.TaskFinish(
                taskId = asStringOrNumber(cmd["task_id"]),
                title = (cmd["title"] as? String) ?: (cmd["text"] as? String),
            )
            "task.dismiss" -> SkydiveCommand.TaskDismiss(
                taskId = asStringOrNumber(cmd["task_id"]),
                title = (cmd["title"] as? String) ?: (cmd["text"] as? String),
            )
            else -> SkydiveCommand.Unknown(rawType)
        }
    }

    private fun parseInkCommand(cmd: Map<*, *>): SkydiveCommand.DrawInk {
        val nested = cmd["ink"] as? Map<*, *>
        val src = nested ?: cmd
        val tool = ((src["tool"] as? String) ?: (cmd["tool"] as? String) ?: "pen")
            .trim().lowercase(Locale.ROOT)
        val gesture = ((src["gesture"] as? String) ?: (cmd["gesture"] as? String) ?: "stroke")
            .trim().lowercase(Locale.ROOT)
        val color = (src["color"] as? String) ?: (cmd["color"] as? String)
        val size = asDouble(src["size"]) ?: asDouble(cmd["size"])
        val points = parsePointList((src["points"] as? List<*>) ?: (cmd["points"] as? List<*>))
        val text = ((src["text"] as? String) ?: (cmd["text"] as? String))?.take(MAX_TEXT_CHARS)
        return SkydiveCommand.DrawInk(
            id = cmd["drawing_id"] as? String ?: cmd["id"] as? String,
            tool = tool,
            gesture = gesture,
            color = color,
            size = size,
            points = points,
            text = text,
        )
    }

    internal fun parsePoint(raw: Any?): SkydivePoint? = when (raw) {
        null -> null
        is List<*> -> {
            if (raw.size >= 2) {
                val x = asDouble(raw[0])
                val y = asDouble(raw[1])
                if (x != null && y != null) SkydivePoint(x, y) else null
            } else null
        }
        is Map<*, *> -> {
            val direct = pointFromXY(raw["x"], raw["y"])
            if (direct != null) {
                direct
            } else {
                parsePoint(raw["at"])
                    ?: parsePoint(raw["position"])
                    ?: parsePoint(raw["point"])
                    ?: parsePoint(raw["origin"])
                    ?: parsePoint(raw["center"])
            }
        }
        is String -> {
            val idx = raw.indexOf(',')
            if (idx <= 0 || idx >= raw.lastIndex) {
                null
            } else {
                val x = raw.substring(0, idx).trim().toDoubleOrNull()?.takeIf { it.isFinite() }
                val y = raw.substring(idx + 1).trim().toDoubleOrNull()?.takeIf { it.isFinite() }
                if (x != null && y != null) SkydivePoint(x, y) else null
            }
        }
        else -> null
    }

    private fun parsePointList(raw: List<*>?): List<SkydivePoint> = raw.orEmpty().mapNotNull(::parsePoint)

    private fun pointFromXY(rawX: Any?, rawY: Any?): SkydivePoint? {
        val x = extractScalarDouble(rawX) ?: return null
        val y = extractScalarDouble(rawY) ?: return null
        return SkydivePoint(x, y)
    }

    private fun extractScalarDouble(raw: Any?): Double? = when (raw) {
        is Number -> raw.toDouble().takeIf { it.isFinite() }
        is Map<*, *> -> asDouble(raw["absolute"]) ?: asDouble(raw["relative"])
        else -> null
    }

    private fun parseSize(raw: Any?): SkydiveSize? = when (raw) {
        null -> null
        is Number -> raw.toDouble().takeIf { it.isFinite() && it > 0.0 }?.let { SkydiveSize(it, it) }
        is List<*> -> {
            if (raw.size >= 2) {
                val w = asDouble(raw[0])
                val h = asDouble(raw[1])
                if (w != null && h != null) SkydiveSize(w, h) else null
            } else null
        }
        is Map<*, *> -> {
            val w = asDouble(raw["width"]) ?: asDouble(raw["w"]) ?: asDouble(raw["x"])
            val h = asDouble(raw["height"]) ?: asDouble(raw["h"]) ?: asDouble(raw["y"])
            if (w != null && h != null) SkydiveSize(w, h) else null
        }
        else -> null
    }

    private fun parseStyle(raw: Any?): SkydiveCommandStyle {
        val map = raw as? Map<*, *> ?: return SkydiveCommandStyle()
        return SkydiveCommandStyle(
            fill = asStringOrJson(map["fill"]),
            stroke = asStringOrJson(map["stroke"]),
            color = asStringOrJson(map["color"]),
            width = asDouble(map["width"]),
            textStyle = asStringOrJson(map["text_style"]),
        )
    }

    private fun parseCoord(raw: Any?): SkydiveCoord? = when (raw) {
        null -> null
        is Number -> raw.toDouble().takeIf { it.isFinite() }?.let { SkydiveCoord.Scalar(it) }
        is Map<*, *> -> {
            asDouble(raw["absolute"])?.let { SkydiveCoord.Absolute(it) }
                ?: asDouble(raw["relative"])?.let { SkydiveCoord.Relative(it) }
        }
        else -> null
    }

    private fun asDouble(raw: Any?): Double? = when (raw) {
        is Number -> raw.toDouble().takeIf { it.isFinite() }
        else -> null
    }

    private fun asLong(raw: Any?): Long? = when (raw) {
        is Long -> raw
        is Int -> raw.toLong()
        is Short -> raw.toLong()
        is Byte -> raw.toLong()
        is Number -> raw.toDouble().takeIf { it.isFinite() }?.let { Math.round(it) }
        else -> null
    }

    private fun asStringOrNumber(raw: Any?): String? = when (raw) {
        null -> null
        is String -> raw
        is Number -> raw.toString()
        else -> null
    }

    private fun asStringOrJson(raw: Any?): String? = when (raw) {
        null -> null
        is String -> raw
        else -> runCatching { Json.write(raw) }.getOrNull() ?: raw.toString()
    }

    private fun formatCoord(coord: SkydiveCoord): String = when (coord) {
        is SkydiveCoord.Absolute -> formatNum(coord.value)
        is SkydiveCoord.Relative -> if (coord.value >= 0) "+${formatNum(coord.value)}" else formatNum(coord.value)
        is SkydiveCoord.Scalar -> formatNum(coord.value)
    }

    private fun formatPoint(pt: SkydivePoint): String = "${formatNum(pt.x)},${formatNum(pt.y)}"

    private fun formatOptionalPair(x: SkydiveCoord?, y: SkydiveCoord?): String = when {
        x != null && y != null -> "${formatCoord(x)}, ${formatCoord(y)}"
        x != null -> "x=${formatCoord(x)}"
        y != null -> "y=${formatCoord(y)}"
        else -> ""
    }

    private fun formatNum(v: Double): String =
        if (v.isFinite() && v == Math.rint(v) && Math.abs(v) < 1e15) v.toLong().toString() else v.toString()

    // Emits a plain decimal JSON floating-point number (never scientific notation, always with '.').
    private class PlainJsonFloat(raw: Double) : Number() {
        private val safe: Double = if (raw.isFinite()) raw else 0.0
        override fun toByte(): Byte = safe.toInt().toByte()
        override fun toDouble(): Double = safe
        override fun toFloat(): Float = safe.toFloat()
        override fun toInt(): Int = safe.toInt()
        override fun toLong(): Long = safe.toLong()
        override fun toShort(): Short = safe.toInt().toShort()
        override fun toString(): String {
            val plain = BigDecimal.valueOf(safe).toPlainString()
            return if ('.' in plain) plain else "$plain.0"
        }
    }
}
