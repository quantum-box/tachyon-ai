package com.quantumbox.tachyonai

import java.io.IOException
import java.net.SocketTimeoutException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.channels.trySendBlocking
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.ConnectionPool
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.Response
import okhttp3.ResponseBody
import okio.BufferedSink
import org.json.JSONException
import org.json.JSONObject

internal fun JSONObject.stringOrNull(key: String) = opt(key) as? String
internal fun JSONObject.objects(key: String): List<JSONObject> {
    val entries = getJSONArray(key)
    return List(entries.length()) { entries.getJSONObject(it) }
}

class TenantApi(
    val tenantId: String,
    private val token: suspend () -> String,
    internal val base: HttpUrl = "https://api.n1.tachy.one/".toHttpUrl(),
) {
    suspend fun bearer() = token()

    suspend fun snapshot(): TenantApi {
        val value = bearer()
        return TenantApi(tenantId, { value }, base)
    }

    private fun endpoint(path: String): HttpUrl {
        require(path.startsWith("v1/"))
        val url = requireNotNull(base.resolve(path))
        require(url.encodedPath.startsWith("/v1/"))
        return url
    }

    suspend fun request(
        path: String,
        body: JSONObject? = null,
        method: String = if (body == null) "GET" else "POST",
        client: OkHttpClient = this.client,
    ): JSONObject = fetch(endpoint(path), body, method = method, client = client) {
        val json = it.string()
        if (json.isBlank()) JSONObject() else JSONObject(json)
    }

    /**
     * A read that gives up on a silent connection and tries once more. A read normally takes
     * under a second; [client]'s own limit is sized for a quiet agent turn and is far longer.
     */
    suspend fun read(path: String, timeouts: List<Long> = READ_TIMEOUTS): JSONObject {
        for (timeout in timeouts.dropLast(1)) {
            try {
                return request(path, client = impatient(timeout))
            } catch (_: ConnectionLost) {
                currentCoroutineContext().ensureActive()
            }
        }
        return request(path, client = impatient(timeouts.last()))
    }

    // A stalled connection would be handed out again, so each attempt opens its own.
    private fun impatient(millis: Long) = client.newBuilder()
        // After a failure OkHttp starts with the host's other addresses, which may not answer on this network.
        .retryOnConnectionFailure(true)
        .connectTimeout(millis, TimeUnit.MILLISECONDS)
        .readTimeout(millis, TimeUnit.MILLISECONDS)
        .connectionPool(ConnectionPool(0, 1, TimeUnit.SECONDS))
        .build()

    fun stream(path: String, body: JSONObject): Flow<JSONObject> =
        stream(endpoint(path), body) { listOf(it) }

    private val client = OkHttpClient.Builder()
        .followRedirects(false)
        .retryOnConnectionFailure(false)
        .readTimeout(120, TimeUnit.SECONDS)
        .build()

    internal fun <T> stream(
        url: HttpUrl, payload: JSONObject, opened: T? = null, decode: (JSONObject) -> List<T>,
    ) = channelFlow<T> {
        try {
            fetch(url, payload, stream = true) { body ->
                if (opened != null && trySendBlocking(opened).isClosed) return@fetch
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
                    if (chunk.opt("type") == "done") break
                    for (event in decode(chunk)) {
                        if (trySendBlocking(event).isClosed) return@fetch
                    }
                }
            }
        } catch (error: ApiError) {
            // Drain any text already queued before surfacing the interrupted turn.
            close(error)
        }
    }

    internal suspend fun <T> fetch(
        url: HttpUrl,
        body: JSONObject? = null,
        stream: Boolean = false,
        method: String = if (body == null) "GET" else "POST",
        client: OkHttpClient = this.client,
        read: (ResponseBody) -> T,
    ): T {
        require(url.scheme == base.scheme && url.host == base.host && url.port == base.port)
        val request = Request.Builder().url(url)
            .header("Authorization", "Bearer ${token()}")
            .header("x-operator-id", tenantId)
        if (stream) request.header("Accept", "text/event-stream")
        request.method(method, body?.let(::OneShotJson))
        return suspendCancellableCoroutine { continuation ->
            val call = client.newCall(request.build())
            continuation.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    continuation.resumeWithException(lost(e))
                }

                override fun onResponse(call: Call, response: Response) {
                    continuation.resumeWith(runCatching {
                        response.use {
                            when (it.code) {
                                401 -> throw AuthExpired()
                                402 -> throw ApiError(PAYMENT_REQUIRED)
                                in 502..504 -> throw ApiError(it.body?.string()?.let(::reason) ?: UNREACHABLE)
                                !in 200..299 -> throw ApiError("リクエストに失敗しました（HTTP ${it.code}）。", it.code)
                            }
                            read(it.body ?: throw ApiError(BAD_RESPONSE))
                        }
                    }.recoverCatching {
                        when (it) {
                            is IOException -> throw lost(it)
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

private fun lost(error: IOException) =
    ConnectionLost(if (error is SocketTimeoutException) NO_ANSWER else NETWORK_ERROR)

/** Why the server cannot answer, in its own words. A gateway in front of it sends no JSON. */
private fun reason(body: String): String? = try {
    val json = JSONObject(body)
    (json.stringOrNull("message") ?: json.optJSONObject("error")?.stringOrNull("message"))?.takeIf { it.isNotBlank() }
} catch (_: JSONException) {
    null
}

private val READ_TIMEOUTS = listOf(8_000L, 15_000L)
private const val UNREACHABLE = "サーバーに接続できません。しばらくしてからもう一度お試しください。"
private const val NO_ANSWER = "サーバーから応答がありません。もう一度お試しください。"
internal const val BAD_RESPONSE = "サーバーの応答を読み取れませんでした。"
private const val NETWORK_ERROR = "通信に失敗しました。接続を確認してください。"
internal const val PAYMENT_REQUIRED = "課金設定が必要です。"
