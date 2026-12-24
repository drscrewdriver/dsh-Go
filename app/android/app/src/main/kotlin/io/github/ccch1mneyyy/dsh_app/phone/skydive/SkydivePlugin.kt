package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import io.github.ccch1mneyyy.dsh_app.phone.SystemActions
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Flutter platform bridge for Skydive real-time phone control:
 * - MethodChannel `dsh/phone/skydive`
 * - EventChannel `dsh/phone/skydive/events`
 *
 * Uses separate executors for long-running sessions (`runOnceTask`/`probe`/`startSession`) and
 * short control calls (`stopSession`/`status`/`sendInstruction`/`handoffToMain`) so cancelling an
 * in-flight single-shot task never blocks behind it. All Flutter callbacks run on the main thread.
 */
class SkydivePlugin :
    FlutterPlugin,
    ActivityAware,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    private lateinit var appContext: Context
    private lateinit var methods: MethodChannel
    private lateinit var events: EventChannel
    private lateinit var controller: SkydiveController

    // Register before dispatch so an immediate operatorCancel can also cancel a queued start.
    private val taskCancellations = ConcurrentHashMap<Long, AtomicBoolean>()
    private val main = Handler(Looper.getMainLooper())
    private val taskIo = Executors.newCachedThreadPool { r ->
        Thread(r, "dsh-skydive-plugin-task").apply { isDaemon = true }
    }
    private val controlIo = Executors.newCachedThreadPool { r ->
        Thread(r, "dsh-skydive-plugin-ctrl").apply { isDaemon = true }
    }

    @Volatile private var attached = false
    @Volatile private var currentActivity: Activity? = null
    @Volatile private var eventSink: EventChannel.EventSink? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        attached = true
        controller = SkydiveController(
            appContext = appContext,
            activityProvider = { currentActivity },
            emitEvent = ::postEvent,
            textures = binding.textureRegistry,
        )
        methods = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        events = EventChannel(binding.binaryMessenger, EVENT_CHANNEL).also {
            it.setStreamHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attached = false
        eventSink = null
        currentActivity = null
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
        controlIo.execute {
            runCatching { controller.shutdown() }
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        currentActivity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        currentActivity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        currentActivity = binding.activity
    }

    override fun onDetachedFromActivity() {
        currentActivity = null
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        eventSink = sink
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun postEvent(event: Map<String, Any?>) {
        main.post {
            if (!attached) return@post
            val sink = eventSink ?: return@post
            runCatching { sink.success(event) }
        }
    }

    private fun reply(result: MethodChannel.Result, value: Result<Any?>) {
        main.post {
            if (!attached) return@post
            value.fold(
                onSuccess = { result.success(it) },
                onFailure = { err ->
                    val safeMsg = (err.message ?: err.javaClass.simpleName)
                        .replace(Regex("Bearer\\s+[A-Za-z0-9._-]+", RegexOption.IGNORE_CASE), "Bearer [REDACTED]")
                    result.error("skydive_error", safeMsg, null)
                },
            )
        }
    }

    private fun runAsync(shortControl: Boolean, result: MethodChannel.Result, block: () -> Any?) {
        val exec = if (shortControl) controlIo else taskIo
        exec.execute {
            val out = try {
                Result.success(block())
            } catch (e: Throwable) {
                Result.failure(e)
            }
            reply(result, out)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "launchableApps" -> runAsync(shortControl = true, result = result) {
                SystemActions(appContext).apps().associate { it.packageName to it.label }
            }
            "status" -> runAsync(shortControl = true, result = result) {
                controller.status()
            }
            "probe" -> {
                val accessToken = call.argument<String>("accessToken").orEmpty()
                val accountId = call.argument<String>("accountId").orEmpty()
                val speed = call.argument<String>("speed") ?: "default"
                val model = call.argument<String>("model")
                val reasoning = call.argument<String>("reasoning") ?: "low"
                runAsync(shortControl = false, result = result) {
                    controller.probe(
                        accessToken = accessToken,
                        accountId = accountId,
                        speed = speed,
                        model = model,
                        reasoning = reasoning,
                    )
                }
            }
            "startSession" -> {
                val params = parseStartParams(call, forceOnce = false)
                runAsync(shortControl = false, result = result) {
                    controller.startSession(params)
                }
            }
            "runOnceTask" -> {
                val id = call.argument<Number>("requestId")?.toLong()
                val cancelled = AtomicBoolean()
                val params = parseStartParams(call, forceOnce = true).copy(taskCancellation = cancelled)
                if (id != null) taskCancellations[id] = cancelled
                runAsync(shortControl = false, result = result) {
                    try {
                        controller.runOnceTask(params)
                    } finally {
                        if (id != null) taskCancellations.remove(id, cancelled)
                    }
                }
            }
            "sendInstruction" -> {
                val text = call.argument<String>("text").orEmpty()
                runAsync(shortControl = true, result = result) {
                    controller.sendInstruction(text)
                }
            }
            "handoffToMain" -> runAsync(shortControl = true, result = result) {
                controller.handoffToMain()
            }
            "setMicMuted" -> {
                val muted = call.argument<Boolean>("muted") == true
                runAsync(shortControl = true, result = result) {
                    controller.setMicMuted(muted)
                }
            }
            "setSpeakerMuted" -> {
                val muted = call.argument<Boolean>("muted") == true
                runAsync(shortControl = true, result = result) {
                    controller.setSpeakerMuted(muted)
                }
            }
            "setPointerEnabled" -> runAsync(shortControl = true, result = result) {
                controller.setPointerEnabled(call.argument<Boolean>("enabled") == true)
            }
            "setPointerGlides" -> runAsync(shortControl = true, result = result) {
                controller.setPointerGlides(call.argument<Boolean>("glides") == true)
            }
            "clearAnnotations" -> runAsync(shortControl = true, result = result) {
                controller.clearAnnotations()
            }
            "resolveConfirm" -> {
                val commandId = call.argument<String>("commandId")
                val approved = call.argument<Boolean>("approved") == true
                runAsync(shortControl = true, result = result) {
                    controller.resolveConfirm(commandId, approved)
                }
            }
            "sendAudioClear" -> runAsync(shortControl = true, result = result) {
                controller.sendAudioClear()
            }
            "openOverlaySettings" -> runAsync(shortControl = true, result = result) {
                controller.openOverlaySettings()
            }
            "stopSession" -> runAsync(shortControl = true, result = result) {
                val id = call.argument<Number>("requestId")?.toLong()
                if (id == null) {
                    controller.stopSession("user_stopped")
                } else {
                    taskCancellations[id]?.let { controller.cancelTask(it) }
                    mapOf("ok" to true)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun parseStartParams(call: MethodCall, forceOnce: Boolean): SkydiveController.StartParams {
        val once = forceOnce || call.argument<Boolean>("once") == true
        val maxDur = when (val raw = call.argument<Any>("maxDurationSec")) {
            is Int -> raw
            is Long -> raw.toInt()
            is Double -> raw.toInt()
            else -> if (once) 180 else 0
        }
        return SkydiveController.StartParams(
            accessToken = call.argument<String>("accessToken").orEmpty(),
            accountId = call.argument<String>("accountId").orEmpty(),
            prompt = call.argument<String>("prompt").orEmpty(),
            captureMode = call.argument<String>("captureMode") ?: SkydiveController.MODE_BACKGROUND_VIRTUAL,
            speed = call.argument<String>("speed") ?: "default",
            model = call.argument<String>("model"),
            reasoning = call.argument<String>("reasoning") ?: "low",
            once = once,
            maxDurationSec = maxDur.coerceIn(0, 3_600),
            initialPackage = call.argument<String>("initialPackage"),
            allowSettings = call.argument<Boolean>("allowSettings") == true,
            liveGrants = call.argument<List<*>>("liveGrants").orEmpty().filterIsInstance<String>().toSet(),
            uiContext = call.argument<Boolean>("uiContext") != false,
            voiceEnabled = call.argument<Boolean>("voiceEnabled") == true,
            voicePlayback = call.argument<Boolean>("voicePlayback") != false,
            pointerEnabled = !once && call.argument<Boolean>("pointerEnabled") != false,
            pointerGlides = call.argument<Boolean>("pointerGlides") != false,
            drawingEnabled = call.argument<Boolean>("drawingEnabled") != false,
            overlayEnabled = call.argument<Boolean>("overlayEnabled") != false,
        )
    }

    companion object {
        const val METHOD_CHANNEL = "dsh/phone/skydive"
        const val EVENT_CHANNEL = "dsh/phone/skydive/events"
    }
}
