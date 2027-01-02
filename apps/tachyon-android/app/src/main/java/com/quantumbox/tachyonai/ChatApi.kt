package com.quantumbox.tachyonai

import kotlinx.coroutines.flow.Flow
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.ResponseBody
import org.json.JSONArray
import org.json.JSONObject

data class Model(val id: String, val name: String) {
    val supportsEffort get() = id.supportsReasoning()
}

private fun String.supportsReasoning() =
    startsWith("openai/gpt-5") || startsWith("openai/gpt-6") ||
        startsWith("openai:gpt-5") || startsWith("openai:gpt-6")

data class Session(val id: String, val name: String, val projectId: String? = null)

sealed interface Event {
    /** Successful HTTP response, even if the stream ends before the first message. */
    data object Accepted : Event
    data class User(val text: String) : Event
    data class Text(val text: String, val completion: Boolean = false) : Event
    data class Options(val options: List<String>) : Event
    data class Activity(val text: String) : Event
    /** A connected service offers a page for its result. */
    data class App(val view: McpAppView) : Event
}

open class ApiError(message: String, val status: Int? = null) : Exception(message)

/** The connection stalled or dropped before an answer arrived. */
class ConnectionLost(message: String) : ApiError(message)

internal const val SESSION_PAGE_SIZE = 50

interface ChatApi {
    suspend fun sessions(offset: Int = 0): List<Session>
    suspend fun models(): List<Model>
    suspend fun create(projectId: String? = null): String
    suspend fun history(id: String): List<Event>
    fun execute(
        id: String, task: String, model: String, effort: String?, project: ChatProject? = null,
        attachments: List<ChatAttachment> = emptyList(),
    ): Flow<Event>
    /** What the page of a tool result asks of its own server. */
    suspend fun operateApp(id: String, app: String, body: JSONObject): JSONObject = throw ApiError(BAD_RESPONSE)
}

class TachyonApi(
    private val tenantId: String,
    private val token: suspend () -> String,
    private val baseUrl: HttpUrl = "https://api.n1.tachy.one/".toHttpUrl(),
) : ChatApi {
    val tenant = TenantApi(tenantId, token, baseUrl)

    private fun url(path: String) = baseUrl.newBuilder().addPathSegments("v1/llms/$path")

    private fun session(id: String): HttpUrl.Builder {
        if (id.isBlank() || id == "." || id == "..") throw ApiError(BAD_RESPONSE)
        return url("sessions").addPathSegment(id).addPathSegment("agent")
    }

    override suspend fun sessions(offset: Int): List<Session> =
        tenant.fetch(url("sessions").query("limit=$SESSION_PAGE_SIZE&offset=$offset").build()) { body ->
            body.items("sessions").map { item ->
                Session(item.required("id"), item.string("name")?.trim().orEmpty().ifEmpty { "新規チャット" },
                    item.optJSONObject("metadata")?.string("project_id"))
            }
        }

    override suspend fun models(): List<Model> =
        tenant.fetch(url("models").build()) { body ->
            body.items("models").map { item ->
                val id = item.required("id")
                Model(id, item.string("name")?.takeIf { it.isNotBlank() } ?: id)
            }
        }

    override suspend fun create(projectId: String?): String {
        val fields = JSONObject()
        if (projectId != null) fields.put("metadata", JSONObject().put("project_id", projectId))
        return tenant.fetch(url("sessions").build(), fields) { body ->
            JSONObject(body.string()).required("session_id")
        }
    }

    override suspend fun history(id: String): List<Event> =
        tenant.fetch(session(id).addPathSegment("messages").query("limit=500&offset=0").build()) { body ->
            body.items("messages").flatMap { it.events(live = false) }
        }

    override suspend fun operateApp(id: String, app: String, body: JSONObject): JSONObject {
        if (id.isBlank() || id == "." || id == "..") throw ApiError(BAD_RESPONSE)
        return tenant.fetch(
            url("sessions").addPathSegment(id).addPathSegment("mcp-apps").addPathSegment(app).build(), body
        ) { JSONObject(it.string()) }
    }

    override fun execute(
        id: String, task: String, model: String, effort: String?, project: ChatProject?,
        attachments: List<ChatAttachment>,
    ): Flow<Event> {
        val tools = JSONArray()
        for (name in listOf("web_search", "url_fetch")) {
            tools.put(JSONObject().put("type", "builtin").put("name", name))
        }
        val payload = JSONObject().put("task", task).put("model", model).put("tool_access", tools)
            // The transcript shows the pages of connected services.
            .put("mcp_apps", true)
        project?.applyTo(payload)
        val files = JSONArray()
        project?.files?.forEach { files.put(it.attachment()) }
        attachments.forEach { files.put(it.json()) }
        if (files.length() > 0) payload.put("attachments", files)
        if (model.supportsReasoning() && effort in listOf("low", "medium", "high")) {
            payload.put("reasoning_effort", effort)
        }
        return tenant.stream<Event>(session(id).addPathSegment("execute").build(), payload, opened = Event.Accepted) {
            it.events(live = true)
        }
    }
}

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
        "tool_result" -> McpAppView.read(optJSONObject("mcp_app"))?.let { add(Event.App(it)) }
        "error" -> {
            val code = string("code") ?: optJSONObject("error")?.string("type")
            val message = if (code == "PAYMENT_REQUIRED") PAYMENT_REQUIRED else "返答を生成できませんでした。"
            if (live) throw ApiError(message)
            add(Event.Text(message))
        }
    }
}
