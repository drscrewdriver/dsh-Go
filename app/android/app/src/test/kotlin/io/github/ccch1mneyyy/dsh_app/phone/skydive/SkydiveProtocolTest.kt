package io.github.ccch1mneyyy.dsh_app.phone.skydive

import io.github.ccch1mneyyy.dsh_app.BuildConfig
import io.github.ccch1mneyyy.dsh_app.phone.Json
import org.junit.Assert.*
import org.junit.Test
import java.io.BufferedInputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketException
import java.util.concurrent.atomic.AtomicReference

class SkydiveProtocolTest {
    private val validAnswerSdp = listOf(
        "v=0",
        "o=- 1 2 IN IP4 127.0.0.1",
        "s=-",
        "t=0 0",
        "m=audio 9 UDP/TLS/RTP/SAVPF 111",
        "a=rtpmap:111 opus/48000/2",
        "m=video 9 UDP/TLS/RTP/SAVPF 102",
        "a=rtpmap:102 H264/90000",
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel",
    ).joinToString("\r\n", postfix = "\r\n")

    @Test fun credentialsToStringRedactsToken() {
        val creds = SkydiveCredentials(accessToken = "eyJhbGciOiJSUzI1NiJ9.secret.sig", accountId = "acct-12345")
        val rendered = creds.toString()
        assertFalse(rendered.contains("eyJhbGciOiJSUzI1NiJ9"))
        assertFalse(rendered.contains("secret"))
        assertTrue(rendered.contains("<redacted>"))
    }

    @Test fun modelSlugValidationAndResolution() {
        assertTrue(SkydiveHandshakeClient.isValidModelSlug("sd-fast"))
        assertTrue(SkydiveHandshakeClient.isValidModelSlug("sd-ultrafast"))
        assertTrue(SkydiveHandshakeClient.isValidModelSlug("a"))
        assertTrue(SkydiveHandshakeClient.isValidModelSlug("m" + "0".repeat(63)))
        assertFalse(SkydiveHandshakeClient.isValidModelSlug(""))
        assertFalse(SkydiveHandshakeClient.isValidModelSlug("-leading"))
        assertFalse(SkydiveHandshakeClient.isValidModelSlug("_leading"))
        assertFalse(SkydiveHandshakeClient.isValidModelSlug("SD-Fast"))
        assertFalse(SkydiveHandshakeClient.isValidModelSlug("bad slug"))
        assertFalse(SkydiveHandshakeClient.isValidModelSlug("m" + "0".repeat(64)))

        assertEquals("sd-fast", SkydiveHandshakeClient.resolveModel("default"))
        assertEquals("sd-fast", SkydiveHandshakeClient.resolveModel("fast"))
        assertEquals("sd-ultrafast", SkydiveHandshakeClient.resolveModel("ultrafast"))
        assertEquals("sd-ultrafast", SkydiveHandshakeClient.resolveModel("sd-ultrafast"))
        assertEquals("sd-custom_1", SkydiveHandshakeClient.resolveModel("default", "sd-custom_1"))
        assertThrows(IllegalArgumentException::class.java) {
            SkydiveHandshakeClient.resolveModel("default", "INVALID MODEL!")
        }
    }

    @Test fun buildHandshakeBodyNormalizesPlatformAndCapabilities() {
        val body = SkydiveHandshakeClient.buildHandshakeBody(
            offerSdp = "v=0\r\n",
            config = SkydiveSessionConfig(platform = "android", reasoningEffort = "high", model = "sd-ultrafast"),
        )
        @Suppress("UNCHECKED_CAST")
        val root = Json.parse(body) as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val session = root["session"] as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val computer = session["computer"] as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val transport = root["transport"] as Map<String, Any?>

        assertEquals("skydive", session["type"])
        assertEquals("sd-ultrafast", session["model"])
        assertEquals("macos", computer["platform"])
        assertEquals("high", computer["reasoning_effort"])
        assertEquals(mapOf("supported" to listOf("ink", "annotations.clear")), computer["drawing"])
        assertEquals(listOf("label_text"), computer["previews"])
        assertEquals(listOf("confirm", "hangup"), computer["command_extensions"])
        assertEquals(
            mapOf(
                "sleep_mode" to "relative",
                "client_monotonic" to true,
                "client_action_freshness" to true,
            ),
            computer["timing"],
        )
        assertEquals("webrtc", transport["type"])
        assertEquals("v=0\r\n", transport["sdp"])

        // Probe/disabled configuration keeps drawing/previews empty and omits command_extensions.
        val probeBody = SkydiveHandshakeClient.buildHandshakeBody(
            offerSdp = "v=0\r\n",
            config = SkydiveSessionConfig(
                platform = "Windows",
                reasoningEffort = "bogus",
                model = "  ",
                enableDrawing = false,
                enablePreviews = false,
                enableExtensions = false,
            ),
        )
        @Suppress("UNCHECKED_CAST")
        val s2 = (Json.parse(probeBody) as Map<String, Any?>)["session"] as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val c2 = s2["computer"] as Map<String, Any?>
        assertFalse(s2.containsKey("model"))
        assertEquals("windows", c2["platform"])
        assertEquals("low", c2["reasoning_effort"])
        assertEquals(mapOf("supported" to emptyList<Any>()), c2["drawing"])
        assertEquals(emptyList<Any>(), c2["previews"])
        assertFalse(c2.containsKey("command_extensions"))
    }

    @Test fun createSessionVerifiesExactHeadersAndStatusSemantics() {
        val capturedHeaders = AtomicReference<Map<String, String>>(emptyMap())
        val capturedMethod = AtomicReference<String>("")
        val statusToReturn = AtomicReference(201)
        val bodyToReturn = AtomicReference(
            Json.write(
                mapOf(
                    "session" to mapOf("id" to "sess_abc"),
                    "transport" to mapOf("sdp" to validAnswerSdp),
                ),
            ),
        )

        val server = ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))
        val serverThread = Thread {
            while (!server.isClosed) {
                val sock = try {
                    server.accept()
                } catch (_: SocketException) {
                    break
                }
                sock.use { client ->
                    client.soTimeout = 5_000
                    val input = BufferedInputStream(client.getInputStream())
                    fun readLineCrLf(): String? {
                        val sb = StringBuilder()
                        while (true) {
                            val b = input.read()
                            if (b == -1) return if (sb.isEmpty()) null else sb.toString()
                            if (b == '\n'.code) break
                            if (b != '\r'.code) sb.append(b.toChar())
                        }
                        return sb.toString()
                    }
                    val reqLine = readLineCrLf() ?: return@use
                    capturedMethod.set(reqLine.substringBefore(' '))
                    val headers = linkedMapOf<String, String>()
                    var contentLength = 0
                    while (true) {
                        val line = readLineCrLf()
                        if (line.isNullOrEmpty()) break
                        val idx = line.indexOf(':')
                        if (idx > 0) {
                            val k = line.substring(0, idx).trim().lowercase()
                            val v = line.substring(idx + 1).trim()
                            headers[k] = v
                            if (k == "content-length") contentLength = v.toIntOrNull() ?: 0
                        }
                    }
                    capturedHeaders.set(headers)
                    var remaining = contentLength
                    val sink = ByteArray(1024)
                    while (remaining > 0) {
                        val n = input.read(sink, 0, minOf(sink.size, remaining))
                        if (n <= 0) break
                        remaining -= n
                    }
                    val code = statusToReturn.get()
                    val outBytes = bodyToReturn.get().toByteArray(Charsets.UTF_8)
                    val out = client.getOutputStream()
                    val head = "HTTP/1.1 $code OK\r\nContent-Type: application/json\r\nContent-Length: ${outBytes.size}\r\nConnection: close\r\n\r\n"
                    out.write(head.toByteArray(Charsets.US_ASCII))
                    out.write(outBytes)
                    out.flush()
                }
            }
        }.apply {
            isDaemon = true
            start()
        }
        try {
            val url = "http://127.0.0.1:${server.localPort}/realtime/sd"
            val creds = SkydiveCredentials(accessToken = "tok-xyz", accountId = "acct-999")
            val resp = SkydiveHandshakeClient.createSession(creds, "v=0\r\n", SkydiveSessionConfig(), sdUrl = url)
            assertEquals("sess_abc", resp.sessionId)
            assertEquals(validAnswerSdp, resp.answerSdp)
            assertEquals("POST", capturedMethod.get())
            val h = capturedHeaders.get()
            assertEquals("Bearer tok-xyz", h["authorization"])
            assertEquals("acct-999", h["chatgpt-account-id"])
            assertEquals("DSH-Go/${BuildConfig.VERSION_NAME} (Android) SkydiveEvents/1", h["user-agent"])
            assertFalse(h.containsKey("oai-client-version"))
            assertEquals("1", h["x-skydive-preview"])
            assertEquals("application/json", h["content-type"])

            // HTTP 200 is NOT accepted (only 201 Created).
            statusToReturn.set(200)
            val err200 = assertThrows(SkydiveHandshakeException.HttpError::class.java) {
                SkydiveHandshakeClient.createSession(creds, "v=0\r\n", SkydiveSessionConfig(), sdUrl = url)
            }
            assertEquals(200, err200.status)

            // HTTP 401 -> Unauthorized.
            statusToReturn.set(401)
            bodyToReturn.set("unauthorized")
            assertThrows(SkydiveHandshakeException.Unauthorized::class.java) {
                SkydiveHandshakeClient.createSession(creds, "v=0\r\n", SkydiveSessionConfig(), sdUrl = url)
            }

            // HTTP 403 -> Forbidden truncated to 300 chars.
            statusToReturn.set(403)
            bodyToReturn.set("F".repeat(450))
            val err403 = assertThrows(SkydiveHandshakeException.Forbidden::class.java) {
                SkydiveHandshakeClient.createSession(creds, "v=0\r\n", SkydiveSessionConfig(), sdUrl = url)
            }
            assertEquals("forbidden", err403.code)
            assertEquals(300, err403.detail.length)

            // HTTP 500 -> HttpError truncated to 500 chars.
            statusToReturn.set(500)
            bodyToReturn.set("E".repeat(700))
            val err500 = assertThrows(SkydiveHandshakeException.HttpError::class.java) {
                SkydiveHandshakeClient.createSession(creds, "v=0\r\n", SkydiveSessionConfig(), sdUrl = url)
            }
            assertEquals(500, err500.status)
            assertEquals(500, err500.body.length)

            // HTTP 201 with rejected (port 0) video section -> HttpError.
            statusToReturn.set(201)
            val rejectedVideo = "v=0\r\nm=video 0 UDP/TLS/RTP/SAVPF 102\r\na=rtpmap:102 H264/90000\r\n"
            bodyToReturn.set(
                Json.write(
                    mapOf(
                        "session" to mapOf("id" to "sess_bad"),
                        "transport" to mapOf("sdp" to rejectedVideo),
                    ),
                ),
            )
            assertThrows(SkydiveHandshakeException.HttpError::class.java) {
                SkydiveHandshakeClient.createSession(creds, "v=0\r\n", SkydiveSessionConfig(), sdUrl = url)
            }
        } finally {
            server.close()
            serverThread.join(2_000)
        }
    }

    @Test fun parseServerEventsFiltersPreviewOpsAndParsesAllCommands() {
        val raw = """
            {
              "type": "computer.commands",
              "batch_seq": 42,
              "updates": [
                {"op": "begin", "command_id": "p1", "command": {"type": "computer.click"}},
                {"op": "delta", "command_id": "p2", "command": {"type": "computer.click"}},
                {"op": "cancelled", "command_id": "p3", "command": {"type": "computer.click"}},
                {"op": "cancel", "command_id": "p4", "command": {"type": "computer.click"}},
                {"op": "unknown_op", "command_id": "p5", "command": {"type": "computer.click"}},
                {"op": "ready", "command_id": "c1", "input_video_capture_ntp_ms": 1700000000123,
                  "command": {"type": "computer.move", "x": {"absolute": 100}, "y": {"relative": -20.5}}},
                {"command_id": "c2", "command": {"type": "computer.click", "button": "left"}},
                {"op": "", "command_id": "c3", "command": {"type": "computer.scroll", "dx": 0, "dy": 320}},
                {"op": "ready", "command_id": "c4", "command": {"type": "computer.key", "name": "enter"}},
                {"op": "ready", "command_id": "c5", "command": {"type": "computer.type", "text": "你好"}},
                {"op": "ready", "command_id": "c6", "command": {"type": "computer.back"}},
                {"op": "ready", "command_id": "c7", "command": {"type": "computer.open_app", "package": "com.android.settings"}},
                {"op": "ready", "command_id": "c8", "command": {"type": "computer.click_text", "text": "电池"}},
                {"op": "ready", "command_id": "c9", "command": {"type": "computer.drawing.stroke"}},
                {"op": "ready", "command_id": "c10", "command": {"type": "computer.stop"}}
              ]
            }
        """.trimIndent()

        val event = SkydiveEvents.parseServerEvent(raw) as SkydiveServerEvent.ComputerCommands
        assertEquals(42L, event.batchSeq)
        assertEquals(10, event.updates.size)
        assertEquals(listOf("c1", "c2", "c3", "c4", "c5", "c6", "c7", "c8", "c9", "c10"), event.updates.map { it.commandId })

        assertEquals(1700000000123L, event.updates[0].inputVideoCaptureNtpMs)
        assertEquals(
            SkydiveCommand.Move(SkydiveCoord.Absolute(100.0), SkydiveCoord.Relative(-20.5)),
            event.updates[0].command,
        )
        assertEquals(SkydiveCommand.Click("left", null, null), event.updates[1].command)
        assertEquals(
            SkydiveCommand.Scroll(SkydiveCoord.Scalar(0.0), SkydiveCoord.Scalar(320.0), null, null),
            event.updates[2].command,
        )
        assertEquals(SkydiveCommand.Press("enter"), event.updates[3].command)
        assertEquals(SkydiveCommand.Text("你好"), event.updates[4].command)
        assertEquals(SkydiveCommand.Gesture("back"), event.updates[5].command)
        assertEquals(SkydiveCommand.LaunchApp("com.android.settings"), event.updates[6].command)
        assertEquals(SkydiveCommand.TapText("电池"), event.updates[7].command)
        assertEquals(SkydiveCommand.Unknown("computer.drawing.stroke"), event.updates[8].command)
        assertEquals(SkydiveCommand.Stop, event.updates[9].command)

        val created = SkydiveEvents.parseServerEvent("""{"type":"session.created","session":{"id":"s_1"}}""")
        assertEquals("s_1", (created as SkydiveServerEvent.SessionCreated).sessionId)

        val errNested = SkydiveEvents.parseServerEvent(
            """{"type":"error","error":{"code":"rate_limit_exceeded","message":"slow down"}}""",
        ) as SkydiveServerEvent.Error
        assertEquals("rate_limit_exceeded", errNested.code)
        assertEquals("slow down", errNested.message)

        val errFlat = SkydiveEvents.parseServerEvent("""{"type":"error","code":"bad","message":"oops"}""")
        assertEquals(SkydiveServerEvent.Error("bad", "oops"), errFlat)
        assertEquals(
            SkydiveServerEvent.SessionClosed(reason = null, message = null),
            SkydiveEvents.parseServerEvent("""{"type":"closed"}"""),
        )
        assertEquals(
            SkydiveServerEvent.SessionClosed(reason = "expired", message = "session ended"),
            SkydiveEvents.parseServerEvent("""{"type":"session.closed","reason":"expired","message":"session ended"}"""),
        )
        assertEquals(
            SkydiveServerEvent.ComputerLabelUpdated(labelId = "lbl_1", title = "正在打开设置"),
            SkydiveEvents.parseServerEvent("""{"type":"computer.label.updated","label_id":"lbl_1","title":"正在打开设置"}"""),
        )
        assertEquals(
            SkydiveServerEvent.AudioClear,
            SkydiveEvents.parseServerEvent("""{"type":"audio_clear"}"""),
        )
        assertEquals(
            SkydiveServerEvent.SafetyFinished(outcome = "blocked", explanation = "支付页已拦截"),
            SkydiveEvents.parseServerEvent("""{"type":"computer.safety.finished","outcome":"blocked","explanation":"支付页已拦截"}"""),
        )
    }

    @Test fun structuredPreviewsNeverBecomeRawSubtitlesOrEchoTypedInput() {
        val ink = mapOf("type" to "computer.ink", "tool" to "pen", "points" to listOf(listOf(5, 6)))
        val label = mapOf("type" to "computer.label", "text" to "正在查看电量")
        val previews = listOf(
            ink, Json.write(ink), label, Json.write(label),
            mapOf("type" to "computer.text", "text" to "private input"),
            mapOf("type" to "computer.ink", "ink" to mapOf("tool" to "text1", "text" to "点这里")),
            """{"type":"computer.ink","tool":""", listOf(1, 2),
        )
        val raw = Json.write(mapOf(
            "type" to "computer.commands",
            "updates" to previews.mapIndexed { i, payload ->
                mapOf("op" to "begin", "id" to i.toString(), "preview" to payload)
            },
        ))
        val event = SkydiveEvents.parseServerEvent(raw) as SkydiveServerEvent.ComputerCommands
        assertTrue(event.updates.isEmpty())
        val updates = event.previewUpdates
        assertEquals(listOf("正在查看电量", "正在查看电量", "点这里"), updates.mapNotNull { it.preview })
        for (update in updates.take(2)) {
            assertEquals("computer.ink", update.commandType)
            assertEquals(listOf(SkydivePoint(5.0, 6.0)), update.appendPoints)
        }
        assertNull(SkydiveDisplayText.visible(Json.write(ink)))
        assertEquals("已找到", SkydiveDisplayText.visible("已找到 \u2764\uFE0F"))
        assertEquals("18%", SkydiveDisplayText.visible("18%"))
    }

    @Test fun parseDrawingAndInteractiveCommandsWithAllPointFormatsAndPreviewSeparation() {
        val raw = """
            {
              "type": "computer.commands",
              "batch_seq": 7,
              "updates": [
                {"op": "begin", "id": "pv_lbl", "command_type": "computer.label", "preview": "你好"},
                {"op": "delta", "command_id": "pv_lbl", "field": "text", "append": "，世界"},
                {"op": "delta", "id": "pv_ink", "field": "points", "append": ["10,20", [30, 40], {"x": 50, "y": 60}]},
                {"op": "cancelled", "id": "pv_confirm"},
                {"op": "ready", "id": "d_rect", "command": {"type": "box", "origin": [0.1, 0.2], "to": {"x": 0.5, "y": 0.6}, "style": {"stroke": "#38BDF8", "width": 4}}},
                {"op": "ready", "command_id": "d_fill", "command": {"type": "computer.fill", "at": "100,200", "size": [80, 40], "style": {"fill": "red"}}},
                {"op": "ready", "id": "d_circle", "command": {"type": "circle", "center": [0.5, 0.5], "radius": 0.1}},
                {"op": "ready", "id": "d_arc", "command": {"type": "computer.arc", "center": {"x": 200, "y": 300}, "radius": 40, "start_degrees": 15, "end_degrees": 210}},
                {"op": "ready", "id": "d_line", "command": {"type": "line", "from": "10,20", "to": "90,120"}},
                {"op": "ready", "id": "d_poly", "command": {"type": "polyline", "points": [[1, 2], {"x": 3, "y": 4}, "5,6"]}},
                {"op": "ready", "id": "d_platter", "command": {"type": "platter", "at": [0.3, 0.4], "size": {"w": 120, "h": 44}, "text": "点这里"}},
                {"op": "ready", "id": "caption", "command": {"type":"computer.label", "text":"已打开设置"}},
                {"op": "ready", "id": "subtitle", "command": {"type":"computer.platter", "text":"打开中"}},
                {"op": "ready", "id": "d_label", "command": {"type": "computer.label", "at": "240,500", "text": "开关在这里"}},
                {"op": "ready", "id": "d_ink", "command": {"type": "computer.ink", "tool": "pen2", "gesture": "stroke", "color": "orange", "size": 6, "points": ["10,20", "30,40"]}},
                {"op": "ready", "id": "d_ink_text", "command": {"type": "ink", "tool": "text1", "points": ["0.5,0.25"], "text": "高亮备注"}},
                {"op": "ready", "id": "d_clear", "command": {"type": "annotations.clear"}},
                {"op": "ready", "id": "i_confirm", "command": {"type": "confirm", "text": "确认发送消息吗？"}},
                {"op": "ready", "id": "i_cancel", "command": {"type": "confirm.cancel"}},
                {"op": "ready", "id": "i_hangup", "command": {"type": "hangup"}},
                {"op": "ready", "id": "t_act", "command": {"type": "task.activate", "task_id": 12, "title": "查天气"}},
                {"op": "ready", "id": "t_fin", "command": {"type": "task.finish", "task_id": "12", "title": "已查完"}},
                {"op": "ready", "id": "t_dis", "command": {"type": "task.dismiss", "task_id": "12"}}
              ]
            }
        """.trimIndent()

        val ev = SkydiveEvents.parseServerEvent(raw) as SkydiveServerEvent.ComputerCommands
        // Preview ops are parsed into previewUpdates and NEVER enter executable updates.
        assertEquals(4, ev.previewUpdates.size)
        assertEquals("begin", ev.previewUpdates[0].op)
        assertEquals("pv_lbl", ev.previewUpdates[0].commandId)
        assertEquals("你好", ev.previewUpdates[0].preview)
        assertEquals("delta", ev.previewUpdates[1].op)
        assertEquals("，世界", ev.previewUpdates[1].appendText)
        assertEquals("text", ev.previewUpdates[1].field)
        assertEquals(
            listOf(SkydivePoint(10.0, 20.0), SkydivePoint(30.0, 40.0), SkydivePoint(50.0, 60.0)),
            ev.previewUpdates[2].appendPoints,
        )
        assertEquals("cancelled", ev.previewUpdates[3].op)
        assertEquals("pv_confirm", ev.previewUpdates[3].commandId)

        assertEquals(19, ev.updates.size)
        assertFalse(ev.updates.any { it.commandId.startsWith("pv_") })

        val byId = ev.updates.associateBy({ it.commandId }, { it.command })
        val rect = byId["d_rect"] as SkydiveCommand.DrawRect
        assertEquals("box", rect.kind)
        assertEquals(SkydivePoint(0.1, 0.2), rect.origin)
        assertEquals(SkydivePoint(0.5, 0.6), rect.to)
        assertEquals("#38BDF8", rect.style.stroke)
        assertEquals(4.0, rect.style.width!!, 0.001)

        val fill = byId["d_fill"] as SkydiveCommand.DrawRect
        assertEquals("fill", fill.kind)
        assertEquals(SkydivePoint(100.0, 200.0), fill.origin)
        assertEquals(SkydiveSize(80.0, 40.0), fill.size)

        val circle = byId["d_circle"] as SkydiveCommand.DrawCircle
        assertEquals(SkydivePoint(0.5, 0.5), circle.center)
        assertEquals(0.1, circle.radius, 0.001)

        val arc = byId["d_arc"] as SkydiveCommand.DrawArc
        assertEquals(15.0, arc.startDegrees, 0.001)
        assertEquals(210.0, arc.endDegrees, 0.001)

        val line = byId["d_line"] as SkydiveCommand.DrawLine
        assertEquals(SkydivePoint(10.0, 20.0), line.from)
        assertEquals(SkydivePoint(90.0, 120.0), line.to)

        val poly = byId["d_poly"] as SkydiveCommand.DrawPolyline
        assertEquals(3, poly.points.size)
        assertEquals(SkydivePoint(5.0, 6.0), poly.points[2])

        val platter = byId["d_platter"] as SkydiveCommand.DrawPlatter
        assertEquals("点这里", platter.text)
        assertEquals(SkydiveSize(120.0, 44.0), platter.size)

        val label = byId["d_label"] as SkydiveCommand.DrawLabel
        assertEquals(SkydivePoint(240.0, 500.0), label.at)
        assertEquals("开关在这里", label.text)
        assertTrue(label.positioned)
        assertFalse((byId["caption"] as SkydiveCommand.DrawLabel).positioned)
        assertFalse((byId["subtitle"] as SkydiveCommand.DrawPlatter).positioned)

        val ink = byId["d_ink"] as SkydiveCommand.DrawInk
        assertEquals("pen2", ink.tool)
        assertEquals("stroke", ink.gesture)
        assertEquals("orange", ink.color)
        assertEquals(listOf(SkydivePoint(10.0, 20.0), SkydivePoint(30.0, 40.0)), ink.points)

        val inkText = byId["d_ink_text"] as SkydiveCommand.DrawInk
        assertEquals("text1", inkText.tool)
        assertEquals("stroke", inkText.gesture)
        assertEquals("高亮备注", inkText.text)

        assertEquals(SkydiveCommand.ClearAnnotations, byId["d_clear"])
        assertEquals(SkydiveCommand.Confirm("确认发送消息吗？"), byId["i_confirm"])
        assertEquals(SkydiveCommand.CancelConfirmation, byId["i_cancel"])
        assertEquals(SkydiveCommand.Hangup, byId["i_hangup"])
        assertEquals(SkydiveCommand.TaskActivate("12", "查天气"), byId["t_act"])
        assertEquals(SkydiveCommand.TaskFinish("12", "已查完"), byId["t_fin"])
        assertEquals(SkydiveCommand.TaskDismiss("12", null), byId["t_dis"])

        assertEquals("""{"type":"annotations.clear"}""", SkydiveEvents.buildAnnotationsClear())
        assertEquals("""{"type":"audio_clear"}""", SkydiveEvents.buildAudioClear())
    }

    @Test fun buildInputTextAppendAndCommandResultsMatchWireSchema() {
        val appendJson = SkydiveEvents.buildInputTextAppend("打开设置查看电池")
        @Suppress("UNCHECKED_CAST")
        val append = Json.parse(appendJson) as Map<String, Any?>
        assertEquals("input.text.append", append["type"])
        assertTrue(Regex("^event_[0-9a-f]{32}$").matches(append["event_id"] as String))
        assertTrue(Regex("^[0-9a-f-]{36}$").matches(append["submission_id"] as String))
        assertEquals("打开设置查看电池", append["text"])
        assertEquals("typed", append["source"])

        val resJson = SkydiveEvents.buildCommandResults(
            listOf(
                SkydiveCommandResult.succeeded("cmd_ok", 1797753409734.4),
                SkydiveCommandResult.failed("cmd_bad", 1797753409800.0, "io_error"),
            ),
        )
        assertFalse(resJson.contains("batch_seq"))
        assertFalse(resJson.contains("timestamp_ms"))
        assertFalse(resJson.contains("E12"))
        assertTrue(resJson.contains("1797753409734.4"))
        assertTrue(resJson.contains("1797753409800.0"))

        @Suppress("UNCHECKED_CAST")
        val resObj = Json.parse(resJson) as Map<String, Any?>
        assertEquals("computer.command.results", resObj["type"])
        @Suppress("UNCHECKED_CAST")
        val items = resObj["results"] as List<Map<String, Any?>>
        assertEquals(2, items.size)
        assertEquals("cmd_ok", items[0]["command_id"])
        assertEquals("succeeded", items[0]["status"])
        assertFalse(items[0].containsKey("code"))
        assertEquals(1797753409734.4, (items[0]["timestamp"] as Number).toDouble(), 0.01)

        assertEquals("cmd_bad", items[1]["command_id"])
        assertEquals("failed", items[1]["status"])
        assertEquals("io_error", items[1]["code"])
        assertEquals(1797753409800.0, (items[1]["timestamp"] as Number).toDouble(), 0.01)

        assertTrue(SkydiveEvents.unixMillisDouble() > 1_700_000_000_000.0)
        assertEquals("computer.click", SkydiveEvents.commandTypeName(SkydiveCommand.Click("left", null, null)))
        assertTrue(SkydiveEvents.summarizeCommand(SkydiveCommand.Text("secret-text")).contains("len=11"))
    }

    @Test fun filterLinkLocalCandidatesDropsFe80Only() {
        val offer = listOf(
            "v=0",
            "a=candidate:1 1 udp 2122260223 192.168.1.5 50000 typ host",
            "a=candidate:2 1 udp 2122262783 fe80::1234:5678:9abc:def0 50001 typ host",
            "a=candidate:3 1 udp 2122262783 FE9F:1::2 50002 typ host",
            "a=candidate:4 1 udp 2122262783 2408:8207::1 50003 typ host",
        ).joinToString("\r\n", postfix = "\r\n")

        val filtered = SkydiveWebRtcSession.filterLinkLocalCandidates(offer)
        assertTrue(filtered.contains("192.168.1.5"))
        assertTrue(filtered.contains("2408:8207::1"))
        assertFalse(filtered.contains("fe80::"))
        assertFalse(filtered.contains("FE9F:1::2"))
    }

    @Test fun webRtcSessionListenerAndFrameStatsAliasesMatchNestedTypes() {
        val nested: SkydiveWebRtcSession.Listener = object : SkydiveWebRtcSession.Listener {
            override fun onConnectionState(state: String) = Unit
            override fun onDataChannelOpen() = Unit
            override fun onDataChannelMessage(text: String) = Unit
            override fun onDataChannelClosed() = Unit
            override fun onKeyFrameRequested() = Unit
            override fun onError(code: String, message: String) = Unit
        }
        val topLevel: Listener = object : Listener {
            override fun onConnectionState(state: String) = Unit
            override fun onDataChannelOpen() = Unit
            override fun onDataChannelMessage(text: String) = Unit
            override fun onDataChannelClosed() = Unit
            override fun onKeyFrameRequested() = Unit
            override fun onError(code: String, message: String) = Unit
        }
        val stats: FrameStats = SkydiveWebRtcSession.FrameStats(10L, 2L, 480, 1056, 15.0)
        assertNotNull(nested)
        assertNotNull(topLevel)
        assertEquals(10L, stats.framesSubmitted)
        assertEquals(2L, stats.keyFramesSubmitted)
        assertEquals(480, stats.width)
        assertEquals(1056, stats.height)
        assertEquals(15.0, stats.recentFps, 0.0)
    }

    @Test fun parseServerEventKeepsEveryPointAndCapsTextLengths() {
        val manyPts = (0 until 700).joinToString(",") { i -> """{"x":$i,"y":10}""" }
        val eraserPts = (0 until 260).joinToString(",") { i -> """{"x":$i,"y":20}""" }
        val longText = "X".repeat(800)
        val raw = """
            {
              "type": "computer.commands",
              "updates": [
                {"op": "ready", "command_id": "d_poly", "command": {"type": "computer.polyline", "points": [$manyPts]}},
                {"op": "ready", "command_id": "d_erase", "command": {"type": "computer.ink", "tool": "eraser", "gesture": "stroke", "points": [$eraserPts]}},
                {"op": "ready", "command_id": "d_lbl", "command": {"type": "computer.label", "at": {"x": 10, "y": 20}, "text": "$longText"}},
                {"op": "ready", "command_id": "c_cfm", "command": {"type": "computer.confirm", "text": "$longText"}}
              ]
            }
        """.trimIndent()
        val ev = SkydiveEvents.parseServerEvent(raw) as SkydiveServerEvent.ComputerCommands
        val byId = ev.updates.associate { it.commandId to it.command }
        assertEquals(700, (byId["d_poly"] as SkydiveCommand.DrawPolyline).points.size)
        assertEquals(260, (byId["d_erase"] as SkydiveCommand.DrawInk).points.size)
        assertEquals(SkydiveEvents.MAX_TEXT_CHARS, (byId["d_lbl"] as SkydiveCommand.DrawLabel).text.length)
        assertEquals(SkydiveEvents.MAX_TEXT_CHARS, (byId["c_cfm"] as SkydiveCommand.Confirm).text!!.length)
    }

    @Test fun parseAnchoredPreviewsPositionAliasAndAngleWhilePreservingHandshakeContract() {
        // Handshake drawing.supported MUST stay strictly ["ink", "annotations.clear"].
        val handshake = SkydiveHandshakeClient.buildHandshakeBody("v=0\r\n", SkydiveSessionConfig(enableDrawing = true))
        @Suppress("UNCHECKED_CAST")
        val hsRoot = Json.parse(handshake) as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val hsComputer = (hsRoot["session"] as Map<String, Any?>)["computer"] as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val hsDrawing = hsComputer["drawing"] as Map<String, Any?>
        assertEquals(listOf("ink", "annotations.clear"), hsDrawing["supported"])

        val raw = """
            {
              "type": "computer.commands",
              "updates": [
                {"op": "begin", "id": "pv_txt_ink", "preview": {"type": "computer.ink", "ink": {"tool": "text1", "points": [[0.42, 0.58]], "color": "cyan", "text": "点击"}}},
                {"op": "begin", "id": "pv_lbl_pos", "preview": {"type": "computer.label", "position": [0.2, 0.3], "text": "选项 A", "style": {"text_style": "title"}}},
                {"op": "ready", "id": "r_pos_lbl", "command": {"type": "computer.label", "position": {"x": 0.7, "y": 0.8}, "text": "底部按钮"}},
                {"op": "ready", "id": "r_angle_pts", "command": {"type": "computer.angle", "points": [[0.2, 0.5], [0.5, 0.5], [0.5, 0.2]], "label": "90°"}},
                {"op": "ready", "id": "r_angle_deg", "command": {"type": "angle", "vertex": [240, 500], "radius": 48, "start_degrees": 0, "end_degrees": 60, "text": "60°"}}
              ]
            }
        """.trimIndent()
        val ev = SkydiveEvents.parseServerEvent(raw) as SkydiveServerEvent.ComputerCommands
        assertEquals(2, ev.previewUpdates.size)
        val pvInk = ev.previewUpdates[0]
        assertEquals(SkydivePoint(0.42, 0.58), pvInk.anchorPoint)
        assertTrue("text1 ink preview must not leak anchor point into stroke points", pvInk.appendPoints.isEmpty())
        assertEquals("cyan", pvInk.color)
        assertEquals("点击", pvInk.preview)

        val pvLbl = ev.previewUpdates[1]
        assertEquals(SkydivePoint(0.2, 0.3), pvLbl.anchorPoint)
        assertEquals("title", pvLbl.textStyle)

        val byId = ev.updates.associateBy({ it.commandId }, { it.command })
        val posLbl = byId["r_pos_lbl"] as SkydiveCommand.DrawLabel
        assertTrue(posLbl.positioned)
        assertEquals(SkydivePoint(0.7, 0.8), posLbl.at)

        val angPts = byId["r_angle_pts"] as SkydiveCommand.DrawAngle
        assertEquals(SkydivePoint(0.5, 0.5), angPts.vertex)
        assertEquals(SkydivePoint(0.2, 0.5), angPts.from)
        assertEquals(SkydivePoint(0.5, 0.2), angPts.to)
        assertEquals("90°", angPts.label)

        val angDeg = byId["r_angle_deg"] as SkydiveCommand.DrawAngle
        assertEquals(SkydivePoint(240.0, 500.0), angDeg.vertex)
        assertEquals(48.0, angDeg.radius!!, 0.01)
        assertEquals(0.0, angDeg.startDegrees!!, 0.01)
        assertEquals(60.0, angDeg.endDegrees!!, 0.01)
        assertEquals("60°", angDeg.label)
        assertEquals("computer.angle", SkydiveEvents.commandTypeName(angDeg))
    }

    /** Text is laid out the way it will end up from its first piece on, so the preview carries its look. */
    @Test fun previewsCarryTheirFillAndSize() {
        val event = SkydiveEvents.parseServerEvent(
            """
            {"type": "computer.commands", "updates": [
              {"op": "begin", "id": "p", "command_type": "computer.platter", "preview": {
                "text": "耗电排行", "at": [0.5, 0.4], "size": [0.6, 0.2],
                "style": {"color": "white", "fill": "blue", "text_style": "title"}}}
            ]}
            """.trimIndent(),
        ) as SkydiveServerEvent.ComputerCommands
        val preview = event.previewUpdates.single()
        assertEquals("blue", preview.fill)
        assertEquals("title", preview.textStyle)
        assertEquals(SkydiveSize(0.6, 0.2), preview.size)
        assertEquals(SkydivePoint(0.5, 0.4), preview.anchorPoint)
    }
}
