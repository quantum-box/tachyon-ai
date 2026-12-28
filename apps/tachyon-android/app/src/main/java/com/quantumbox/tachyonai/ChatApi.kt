package com.quantumbox.tachyonai

import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.channels.trySendBlocking
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.Response
import okhttp3.ResponseBody
import okio.BufferedSink
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

data class Model(val id: String, val name: String) {
    val supportsEffort get() = id.supportsReasoning()
}

private fun String.supportsReasoning() =
    startsWith("openai/gpt-5") || startsWith("openai/gpt-6") ||
        startsWith("openai:gpt-5") || startsWith("openai:gpt-6")

data class Session(val id: String, val name: String)

sealed interface Event {
    data class User(val text: String) : Event
    data class Text(val text: String, val completion: Boolean = false) : Event
    data class Options(val options: List<String>) : Event
    data class Activity(val text: String) : Event
}

class ApiError(message: String) : Exception(message)

interface ChatApi {
    suspend fun sessions(): List<Session>
    suspend fun models(): List<Model>
    suspend fun create(): String
    suspend fun history(id: String): List<Event>
    fun execute(id: String, task: String, model: String, effort: String?): Flow<Event>
}

class TachyonApi(
    private val tenantId: String,
    private val token: suspend () -> String,
    private val baseUrl: HttpUrl = "https://api.n1.tachy.one/".toHttpUrl(),
) : ChatApi {
    private val client = OkHttpClient.Builder()
        .followRedirects(false)
        .retryOnConnectionFailure(false)
        .readTimeout(120, TimeUnit.SECONDS)
        .build()

    private fun url(path: String) = baseUrl.newBuilder().addPathSegments("v1/llms/$path")

    private fun session(id: String): HttpUrl.Builder {
        if (id.isBlank() || id == "." || id == "..") throw ApiError(BAD_RESPONSE)
        return url("sessions").addPathSegment(id).addPathSegment("agent")
    }

    override suspend fun sessions(): List<Session> =
        request(url("sessions").query("limit=50&offset=0").build()) { body ->
            body.items("sessions").map { item ->
                Session(item.required("id"), item.string("name")?.trim().orEmpty().ifEmpty { "新規チャット" })
            }
        }

    override suspend fun models(): List<Model> =
        request(url("models").build()) { body ->
            body.items("models").map { item ->
                val id = item.required("id")
                Model(id, item.string("name")?.takeIf { it.isNotBlank() } ?: id)
            }
        }

    override suspend fun create(): String =
        request(url("sessions").build(), JSONObject()) { body ->
            JSONObject(body.string()).required("session_id")
        }

    override suspend fun history(id: String): List<Event> =
        request(session(id).addPathSegment("messages").query("limit=500&offset=0").build()) { body ->
            body.items("messages").flatMap { it.events(live = false) }
        }

    override fun execute(id: String, task: String, model: String, effort: String?) = channelFlow<Event> {
        val tools = JSONArray()
        for (name in listOf("web_search", "url_fetch")) {
            tools.put(JSONObject().put("type", "builtin").put("name", name))
        }
        val payload = JSONObject().put("task", task).put("model", model).put("tool_access", tools)
        if (model.supportsReasoning() && effort in listOf("low", "medium", "high")) {
            payload.put("reasoning_effort", effort)
        }
        try {
            request(session(id).addPathSegment("execute").build(), payload, stream = true) { body ->
                val source = body.source()
                while (true) {
                    val line = source.readUtf8Line() ?: throw ApiError("返答の途中で接続が切れました。")
                    if (line.startsWith("event:") && line.substring(6).trim() == "done") break
                    if (!line.startsWith("data:")) continue
                    val chunk = try {
                        JSONObject(line.substring(5))
                    } catch (_: JSONException) {
                        continue
                    }
                    if (chunk.string("type") == "done") break
                    for (event in chunk.events(live = true)) {
                        if (trySendBlocking(event).isClosed) return@request
                    }
                }
            }
        } catch (error: ApiError) {
            // Drain any text already queued before surfacing the interrupted turn.
            close(error)
        }
    }

    private suspend fun <T> request(
        url: HttpUrl,
        body: JSONObject? = null,
        stream: Boolean = false,
        read: (ResponseBody) -> T,
    ): T {
        val request = Request.Builder().url(url)
            .header("Authorization", "Bearer ${token()}")
            .header("x-operator-id", tenantId)
        if (stream) request.header("Accept", "text/event-stream")
        if (body != null) request.post(OneShotJson(body))
        return suspendCancellableCoroutine { continuation ->
            val call = client.newCall(request.build())
            continuation.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    continuation.resumeWithException(ApiError(NETWORK_ERROR))
                }

                override fun onResponse(call: Call, response: Response) {
                    continuation.resumeWith(runCatching {
                        response.use {
                            when (it.code) {
                                401 -> throw AuthExpired()
                                402 -> throw ApiError(PAYMENT_REQUIRED)
                                !in 200..299 -> throw ApiError("リクエストに失敗しました（HTTP ${it.code}）。")
                            }
                            read(it.body ?: throw ApiError(BAD_RESPONSE))
                        }
                    }.recoverCatching {
                        when (it) {
                            is IOException -> throw ApiError(NETWORK_ERROR)
                            is JSONException -> throw ApiError(BAD_RESPONSE)
                            else -> throw it
                        }
                    })
                }
            })
        }
    }
}

// Even a 503 with Retry-After: 0 must not replay a billable turn.
private class OneShotJson(json: JSONObject) : RequestBody() {
    private val bytes = json.toString().toByteArray()
    override fun contentType() = "application/json".toMediaType()
    override fun contentLength() = bytes.size.toLong()
    override fun writeTo(sink: BufferedSink) { sink.write(bytes) }
    override fun isOneShot() = true
}

private const val BAD_RESPONSE = "サーバーの応答を読み取れませんでした。"
private const val NETWORK_ERROR = "通信に失敗しました。接続を確認してください。"
private const val PAYMENT_REQUIRED = "課金設定が必要です。"

private fun JSONObject.string(key: String) = opt(key) as? String
private fun JSONObject.required(key: String) = string(key)?.takeIf { it.isNotBlank() } ?: throw ApiError(BAD_RESPONSE)

private fun ResponseBody.items(key: String): List<JSONObject> {
    val array = JSONObject(string()).getJSONArray(key)
    return List(array.length()) { array.getJSONObject(it) }
}

private fun JSONObject.events(live: Boolean): List<Event> = buildList {
    if (has("agent")) return@buildList
    when (string("type")) {
        "user" -> string("text")?.let { add(Event.User(it)) }
        "say" -> string("text")?.let { add(Event.Text(it)) }
        "attempt_completion" -> string("result")?.let { add(Event.Text(it, completion = true)) }
        "ask" -> {
            string("text")?.takeIf { it.isNotEmpty() }?.let { add(Event.Text(it)) }
            optJSONArray("options")?.let { options ->
                val values = (0 until options.length()).mapNotNull { options.opt(it) as? String }
                if (values.isNotEmpty()) add(Event.Options(values))
            }
        }
        "thinking" -> if (live && !optBoolean("is_finished")) add(Event.Activity("考え中…"))
        "tool_call" -> if (live) {
            add(Event.Activity(when (string("tool_name")) {
                "web_search" -> "Web を検索中…"
                "url_fetch" -> "ページを読み込み中…"
                else -> "ツールを実行中…"
            }))
        }
        "error" -> {
            val code = string("code") ?: optJSONObject("error")?.string("type")
            val message = if (code == "PAYMENT_REQUIRED") PAYMENT_REQUIRED else "返答を生成できませんでした。"
            if (live) throw ApiError(message)
            add(Event.Text(message))
        }
    }
}
