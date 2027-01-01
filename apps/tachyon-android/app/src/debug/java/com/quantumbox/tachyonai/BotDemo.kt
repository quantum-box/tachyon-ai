package com.quantumbox.tachyonai

import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.flow
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

private fun demoWork(state: String, title: String) = JSONObject().put("id", state).put("title", title)
    .put("repository", "example/travel")
    .put("runs", JSONArray().put(JSONObject().put("status", "started").put("coding_job_id", state)))

private fun demoJob(state: String) = JSONObject().put("job", JSONObject().put("status", state)
    .put("normalized_output", JSONObject().put("format", "json").put("body", JSONObject()
        .put("pr_url", if (state == "succeeded") "https://github.com/example/travel/pull/12" else JSONObject.NULL))))

internal fun demoBots(): BotTransport = object : BotTransport {
    private val items = mutableMapOf("sample" to JSONObject()
        .put("id", "sample").put("name", "旅の案内人").put("description", "旅先の散歩や食事の相談に")
        .put("visibility", "private").put("can_edit", true))
    private val history = mutableMapOf<String, JSONArray>()

    override suspend fun request(path: String, body: JSONObject?, method: String): JSONObject {
        val parts = path.substringBefore('?').split('/')
        val id = parts.getOrNull(3)
        return when {
            parts.last() == "messages" -> JSONObject().put("messages", history[id] ?: JSONArray())
                .put("answering", false).put("has_earlier", false)
            path.startsWith("v1/agent/coding-jobs/") -> demoJob(parts.last())
            parts.last() == "work" -> JSONObject().put("available", id == "sample").put("work", JSONArray()
                .put(demoWork("running", "地図の画面に現在地を出す"))
                .put(demoWork("succeeded", "散歩コースの一覧を並べ替える")))
            parts.size > 4 -> throw ApiError("この操作にはログインが必要です。")
            method == "GET" -> JSONObject().put("bots", JSONArray(items.values.toList()))
            method == "DELETE" -> {
                items.remove(id)
                history.remove(id)
                JSONObject()
            }
            else -> {
                val key = id ?: UUID.randomUUID().toString()
                requireNotNull(body).put("id", key).put("can_edit", true).also { items[key] = it }
            }
        }
    }

    override fun stream(path: String, body: JSONObject) = flow {
        val entries = history.getOrPut(path.split('/')[3]) { JSONArray() }
        entries.put(JSONObject().put("type", "user").put("text", body.getString("message")))
        for (part in listOf("こんにちは。", "これはデモ用の返答です。", "実際の Bot と話すにはログインしてください。")) {
            delay(250)
            val chunk = JSONObject().put("type", "say").put("text", part)
            entries.put(chunk)
            emit(chunk)
        }
    }
}
