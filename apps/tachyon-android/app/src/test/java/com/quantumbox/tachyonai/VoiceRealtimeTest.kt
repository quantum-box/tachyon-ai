package com.quantumbox.tachyonai

import java.util.Base64
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import okhttp3.*
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okio.ByteString
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class VoiceRealtimeTest {
    private val server = MockWebServer().apply { start() }
    private var bearer = "test-token"
    private val api = TenantApi("tenant-a", { bearer }, server.url("/"))
    private val issued = """{"client_secret":"temporary","session_id":"turn1","model":"gpt-live-transcribe"}"""
    private val sent = mutableListOf<JSONObject>()
    private var closed = false

    @After fun shutdown() = server.shutdown()

    private fun responder(
        model: String = "gpt-live-transcribe",
        beforeCreated: String? = null,
        response: (String) -> String?,
    ) = object : WebSocket.Factory {
        override fun newWebSocket(request: Request, listener: WebSocketListener): WebSocket {
            assertEquals("api.openai.com", request.url.host)
            assertEquals("Bearer temporary", request.header("Authorization"))
            val socket = object : WebSocket {
                override fun request() = request
                override fun queueSize() = 0L
                override fun cancel() { closed = true }
                override fun close(code: Int, reason: String?) = true
                override fun send(bytes: ByteString): Boolean = error("Unexpected binary message")
                override fun send(text: String): Boolean {
                    val event = JSONObject(text)
                    sent.add(event)
                    response(event.getString("type"))?.let { listener.onMessage(this, it) }
                    return true
                }
            }
            beforeCreated?.let { listener.onMessage(socket, it) }
            listener.onMessage(socket,
                """{"type":"session.created","session":{"audio":{"input":{"transcription":{"model":"$model"}}}}}""")
            return socket
        }
    }

    @Test fun noticesBeforeSessionCreationDoNotPreventDictation() = runBlocking {
        server.enqueue(MockResponse().setBody(issued))
        server.enqueue(MockResponse().setBody("{}"))
        val socket = responder(beforeCreated = """{"type":"rate_limits.updated"}""") {
            if (it == "input_audio_buffer.commit")
                """{"type":"conversation.item.input_audio_transcription.completed","transcript":"テスト"}"""
            else null
        }
        assertEquals("テスト", transcribeVoice(api, flowOf(ByteArray(4_800)), socket) {})
        assertTrue(closed)
    }

    @Test fun initialRejectionNeverSendsAudioOrExposesTheServerMessage() = runBlocking {
        server.enqueue(MockResponse().setBody(issued))
        val socket = responder(beforeCreated =
            """{"type":"error","error":{"code":"credit_balance_exhausted","message":"sensitive"}}""") { null }
        val error = runCatching { transcribeVoice(api, flowOf(ByteArray(4_800)), socket) {} }.exceptionOrNull()
        assertTrue(error is ApiError)
        assertTrue(error?.message.orEmpty().contains("クレジット"))
        assertFalse(error?.message.orEmpty().contains("sensitive"))
        assertTrue(sent.isEmpty())
        assertTrue(closed)
        assertEquals(1, server.requestCount)
    }

    @Test fun deliveredTextCanDifferFromPartialsAndUsageRoundsUpOnce() = runBlocking {
        server.enqueue(MockResponse().setBody(issued))
        server.enqueue(MockResponse().setBody("{}"))
        val partials = mutableListOf<String>()
        val socket = responder {
            when (it) {
                "input_audio_buffer.append" -> """{"type":"conversation.item.input_audio_transcription.delta","delta":"あ"}"""
                "input_audio_buffer.commit" -> """{"type":"conversation.item.input_audio_transcription.completed","transcript":"えーと、明日。"}"""
                else -> error("Unexpected message")
            }
        }
        val audio = flowOf(ByteArray(48_000), byteArrayOf(5, 1))
        val text = transcribeVoice(api, audio, socket) { partials.add(it) }
        assertEquals("明日。", text)
        assertEquals(listOf("あ", "ああ"), partials)
        assertEquals(listOf("input_audio_buffer.append", "input_audio_buffer.append", "input_audio_buffer.commit"),
            sent.map { it.getString("type") })
        assertArrayEquals(byteArrayOf(5, 1), Base64.getDecoder().decode(sent[1].getString("audio")))
        val issue = server.takeRequest()
        assertEquals("/v1/ai/realtime/client-secret", issue.path)
        assertEquals("off", JSONObject(issue.body.readUtf8()).getString("vad"))
        val report = server.takeRequest()
        assertEquals("/v1/ai/realtime/transcription-usage", report.path)
        val usage = JSONObject(report.body.readUtf8())
        assertEquals(2, usage.getInt("audio_seconds"))
        assertEquals("turn1", usage.getString("session_id"))
        assertEquals("gpt-live-transcribe", usage.getString("model"))
        assertEquals(2, server.requestCount)
        assertTrue(closed)
    }

    @Test fun cancelReportsOnlySentAudioToTheOriginalAccountWithoutCommit() = runBlocking {
        server.enqueue(MockResponse().setBody(issued))
        server.enqueue(MockResponse().setBody("{}"))
        val appended = CompletableDeferred<Unit>()
        val socket = responder("gpt-realtime-whisper") {
            if (it == "session.update") """{"type":"error"}"""
            else {
                appended.complete(Unit)
                null
            }
        }
        val task = launch {
            transcribeVoice(api, flow { emit(ByteArray(4_800)); awaitCancellation() }, socket) {}
        }
        withTimeout(4_000) { appended.await() }
        bearer = "other-account"
        task.cancelAndJoin()
        assertTrue(closed)
        assertEquals(listOf("session.update", "session.update", "input_audio_buffer.append"), sent.map { it.getString("type") })
        assertEquals(2, server.requestCount)
        server.takeRequest()
        val report = server.takeRequest()
        assertEquals("tenant-a", report.getHeader("x-operator-id"))
        assertEquals("Bearer test-token", report.getHeader("Authorization"))
        val usage = JSONObject(report.body.readUtf8())
        assertEquals(1, usage.getInt("audio_seconds"))
        assertEquals("gpt-realtime-whisper", usage.getString("model"))
    }

    @Test fun rejectedAudioStopsCaptureAndReportsWhatWasSent() = runBlocking {
        server.enqueue(MockResponse().setBody(issued))
        server.enqueue(MockResponse().setBody("{}"))
        val socket = responder {
            """{"type":"conversation.item.input_audio_transcription.failed"}"""
        }
        val microphoneReleased = CompletableDeferred<Unit>()
        val audio = flow {
            try {
                emit(ByteArray(4_800))
                awaitCancellation()
            } finally {
                microphoneReleased.complete(Unit)
            }
        }
        val error = runCatching { withTimeout(4_000) { transcribeVoice(api, audio, socket) {} } }.exceptionOrNull()
        assertTrue(error is ApiError)
        assertTrue(microphoneReleased.isCompleted)
        assertTrue(closed)
        assertEquals(2, server.requestCount)
    }

    @Test fun emptyRecordingNeverCommitsOrReports() = runBlocking {
        server.enqueue(MockResponse().setBody(issued))
        val result = runCatching { transcribeVoice(api, emptyFlow(), responder { null }) {} }
        assertTrue(result.exceptionOrNull() is ApiError)
        assertTrue(sent.isEmpty())
        assertTrue(closed)
        assertEquals(1, server.requestCount)
    }
}
