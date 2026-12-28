package com.quantumbox.tachyonai

import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.produceIn
import kotlinx.coroutines.selects.select
import okhttp3.*
import org.json.JSONObject
import java.util.Base64
import java.util.concurrent.TimeUnit

private const val MODEL = "gpt-live-transcribe"
private const val PROMPT = "音声入力の書き起こし。数字は算用数字で書き、句読点を付ける。"
private const val TRANSCRIPT = "conversation.item.input_audio_transcription"
private const val BYTES_PER_SECOND = 24_000 * 2
private const val REALTIME = "v1/ai/realtime"
private val sockets = OkHttpClient.Builder().followRedirects(false)
    .retryOnConnectionFailure(false).pingInterval(15, TimeUnit.SECONDS).build()

private class VoiceEvents : WebSocketListener() {
    val incoming = Channel<JSONObject>(64)

    override fun onMessage(webSocket: WebSocket, text: String) {
        val event = runCatching { JSONObject(text) }.getOrNull()
        if (event == null || !incoming.trySend(event).isSuccess) disconnect()
    }

    override fun onClosing(webSocket: WebSocket, code: Int, reason: String) = disconnect()
    override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) = disconnect()

    private fun disconnect() {
        incoming.close(ApiError("音声入力の接続が切れました。"))
    }
}

private fun WebSocket.write(event: JSONObject) {
    if (!send(event.toString())) throw ApiError("音声を送信できませんでした。")
}

private fun JSONObject.transcription() = optJSONObject("session")?.optJSONObject("audio")
    ?.optJSONObject("input")?.optJSONObject("transcription")

private suspend fun VoiceEvents.configure(socket: WebSocket, issued: String): String {
    // Informational events may precede session creation. Keep the microphone
    // buffered until the server confirms that the session is ready.
    var created = incoming.receive()
    while (created.optString("type") != "session.created") {
        if (created.optString("type") == "error") {
            if (created.optJSONObject("error")?.optString("code") == "credit_balance_exhausted") {
                throw ApiError("文字起こし用の OpenAI クレジットが不足しています。管理者にご確認ください。")
            }
            throw ApiError("文字起こしを開始できませんでした。")
        }
        created = incoming.receive()
    }
    val original = created.transcription()?.optString("model") ?: issued
    if (original == MODEL) return original

    // Older gateways issue a default model. Negotiate before any audio leaves the phone.
    for (prompt in listOf(PROMPT, null)) {
        val transcription = JSONObject().put("model", MODEL).put("language", "ja").put("prompt", prompt)
        val audio = JSONObject().put("input", JSONObject().put("transcription", transcription))
        val session = JSONObject().put("type", "transcription").put("audio", audio)
        socket.write(JSONObject().put("type", "session.update").put("session", session))
        val response = withTimeoutOrNull(3_000) {
            var event = incoming.receive()
            while (event.optString("type") !in setOf("session.updated", "error")) event = incoming.receive()
            event
        } ?: return original
        if (response.optString("type") == "session.updated") {
            return response.transcription()?.optString("model") ?: MODEL
        }
    }
    return original
}

internal suspend fun transcribeVoice(
    tenant: TenantApi,
    audio: Flow<ByteArray>,
    factory: WebSocket.Factory = sockets,
    partial: (String) -> Unit,
): String = coroutineScope {
    val captured = audio.buffer(180).produceIn(this)
    val api = tenant.snapshot()
    val issued = withTimeout(10_000) {
        api.request("$REALTIME/client-secret", JSONObject()
            .put("mode", "whisper").put("transcription", "ja").put("vad", "off")
            .put("model", MODEL).put("transcription_prompt", PROMPT))
    }
    val sessionId = issued.opt("session_id") as? String
    val secret = issued.opt("client_secret") as? String
    if (sessionId.isNullOrBlank() || secret.isNullOrBlank() ||
        issued.optString("provider", "openai") != "openai" || issued.optString("mode", "whisper") != "whisper") {
        throw ApiError("音声入力を開始できませんでした。")
    }

    val events = VoiceEvents()
    val socket = factory.newWebSocket(Request.Builder().url("wss://api.openai.com/v1/realtime")
        .header("Authorization", "Bearer $secret").build(), events)
    var bytes = 0L
    var model = issued.optString("model")
    val text = StringBuilder()
    try {
        model = withTimeout(12_000) { events.configure(socket, model) }
        fun read(event: JSONObject): String? {
            when (event.optString("type")) {
                "$TRANSCRIPT.delta" -> {
                    text.append(event.optString("delta"))
                    partial(text.toString())
                }
                "$TRANSCRIPT.completed" -> return event.opt("transcript") as? String ?: text.toString()
                "$TRANSCRIPT.failed", "error" -> throw ApiError("文字起こしに失敗しました。もう一度お試しください。")
            }
            return null
        }

        var recording = true
        while (recording) {
            select<Unit> {
                events.incoming.onReceive { event ->
                    if (read(event) != null) throw ApiError("音声入力が途中で終了しました。")
                }
                captured.onReceiveCatching { chunk ->
                    chunk.exceptionOrNull()?.let { throw it }
                    val pcm = chunk.getOrNull()
                    if (pcm == null) {
                        recording = false
                    } else {
                        socket.write(JSONObject().put("type", "input_audio_buffer.append")
                            .put("audio", Base64.getEncoder().encodeToString(pcm)))
                        bytes += pcm.size
                    }
                }
            }
        }
        if (bytes == 0L) throw ApiError("マイクから音が届きませんでした。")
        socket.write(JSONObject().put("type", "input_audio_buffer.commit"))
        val transcript = withTimeout(15_000) {
            var confirmed: String? = null
            while (confirmed == null) {
                val event = if (text.isEmpty()) events.incoming.receive()
                    else withTimeoutOrNull(1200) { events.incoming.receive() } ?: return@withTimeout text.toString()
                confirmed = read(event)
            }
            confirmed
        }
        cleanVoiceText(transcript).ifBlank { throw ApiError("音声を聞き取れませんでした。") }
    } finally {
        captured.cancel()
        socket.cancel()
        events.incoming.cancel()
        // The gateway meters streamed audio even if the user cancels before committing.
        if (bytes > 0) withContext(NonCancellable) {
            val usage = JSONObject().put("session_id", sessionId)
                .put("audio_seconds", (bytes + BYTES_PER_SECOND - 1) / BYTES_PER_SECOND)
            if (model.isNotBlank()) usage.put("model", model)
            try {
                withTimeout(10_000) { api.request("$REALTIME/transcription-usage", usage) }
            } catch (_: Exception) {
                // Replaying a usage report after an ambiguous response can double-charge the turn.
            }
        }
    }
}

private val fillerRules = listOf(
    Regex("""(?:えーっと|えーと|えっとー*|ええと|えー+|あのー+|あのう|うーん+|んー+|あー+)[、,]?[ 　]*""") to "",
    Regex("""(^|[、。！？!?\n])[ 　]*(?:あの|えと|まあ|まぁ)[、,][ 　]*""") to "$1",
    Regex("""\b(?:um+|uh+|erm+|uhm+)\b[,]?[ ]*""", RegexOption.IGNORE_CASE) to "",
    Regex("、{2,}") to "、",
    Regex("""(^|[。！？!?\n])[ 　]*、""") to "$1",
    Regex("、(?=[。！？!?])") to "",
    Regex(" {2,}") to " ",
)

internal fun cleanVoiceText(raw: String) = fillerRules.fold(raw) { text, (pattern, replacement) ->
    text.replace(pattern, replacement)
}.trim()
