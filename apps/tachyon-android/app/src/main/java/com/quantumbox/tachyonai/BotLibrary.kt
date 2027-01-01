package com.quantumbox.tachyonai

import androidx.compose.runtime.*
import java.net.URLEncoder
import kotlinx.coroutines.flow.Flow
import org.json.JSONObject

internal data class Bot(
    val id: String,
    val name: String,
    val description: String,
    val instructions: String,
    val model: String,
    val shared: Boolean,
    val editable: Boolean,
) {
    val privateOwner get() = editable && !shared

    fun fields(): JSONObject {
        val trimmed = name.trim()
        if (trimmed.isBlank() || trimmed.codePointCount(0, trimmed.length) > 120)
            throw ApiError("名前を1〜120文字で入力してください。")
        if (description.codePointCount(0, description.length) > 1024)
            throw ApiError("説明を1,024文字以内で入力してください。")
        if (instructions.toByteArray().size > 32 * 1024)
            throw ApiError("指示は32 KiB以内で入力してください。")
        return JSONObject().put("name", trimmed).put("description", description)
            .put("instructions", instructions).put("model", model)
            .put("visibility", if (shared) "tenant" else "private")
    }

    companion object {
        fun read(row: JSONObject): Bot {
            val visibility = row.getString("visibility")
            if (visibility !in setOf("private", "tenant")) throw ApiError("Bot の公開設定を確認できません。")
            return Bot(
                botId(row.getString("id")), row.getString("name"), row.stringOrNull("description").orEmpty(),
                row.stringOrNull("instructions").orEmpty(), row.stringOrNull("model").orEmpty(),
                visibility == "tenant", row.optBoolean("can_edit")
            )
        }
    }
}

internal data class BotNotice(val id: String, val read: Boolean, val rateable: Boolean, val rating: String?)
internal data class BotRow(
    val raw: String,
    val user: Boolean = false,
    val options: List<String> = emptyList(),
    val notice: BotNotice? = null,
    val failed: Boolean = false,
    val app: McpAppView? = null,
    /** Written after the Bot read the person's Field data, so a link could carry that data away. */
    val inertLinks: Boolean = false,
) {
    val text get() = if (user) raw else SharedText.reply(raw)
}

internal class BotLog {
    val rows = mutableStateListOf<BotRow>()
    private var continuing = false

    fun append(chunk: JSONObject) {
        if (!chunk.isNull("agent")) return
        when (chunk.getString("type")) {
            "user" -> rows.add(BotRow(chunk.getString("text"), user = true))
            "say", "attempt_completion" -> {
                val final = chunk.getString("type") == "attempt_completion"
                val content = chunk.getString(if (final) "result" else "text")
                if (content.isEmpty()) return
                val fieldRead = chunk.optBoolean("field_read")
                val notice = chunk.optJSONObject("notice")?.let {
                    BotNotice(botId(it.getString("id")), it.getBoolean("read"), it.optBoolean("rateable"), it.stringOrNull("rating"))
                }
                if (notice == null && continuing) {
                    val last = rows.last().let { if (fieldRead) it.copy(inertLinks = true) else it }
                    rows[rows.lastIndex] = last
                    if (!final || last.raw.trim() != content.trim()) rows[rows.lastIndex] = last.copy(raw = last.raw + content)
                } else {
                    rows.add(BotRow(content, notice = notice, inertLinks = fieldRead))
                }
                continuing = notice == null
                return
            }
            "ask" -> {
                val options = chunk.strings("options")
                val text = chunk.getString("text")
                // Never turn data read from Field into a tappable outgoing request.
                rows.add(if (chunk.optBoolean("field_read")) {
                    BotRow(text + options.joinToString("") { "\n• $it" }, inertLinks = true)
                } else BotRow(text, options = options))
            }
            "error" -> rows.add(BotRow(chunk.stringOrNull("message") ?: "返答を完了できませんでした。", failed = true))
            // Nothing else of a tool result is read.
            "tool_result" -> rows.add(BotRow("", app = McpAppView.read(chunk.optJSONObject("mcp_app")) ?: return))
            "tool_call", "usage", "done" -> Unit
            else -> return
        }
        continuing = false
    }
}

private fun JSONObject.strings(key: String): List<String> {
    val entries = optJSONArray(key) ?: return emptyList()
    return List(entries.length()) { entries.getString(it) }
}

private val safePart = Regex("[A-Za-z0-9_-]+")
internal fun botId(value: String) = value.takeIf { safePart.matches(it) }
    ?: throw ApiError("Bot の識別子を確認できません。")

internal interface BotTransport {
    suspend fun request(path: String, body: JSONObject?, method: String): JSONObject
    fun stream(path: String, body: JSONObject): Flow<JSONObject>
}

internal class BotLibrary(tenant: TenantApi?) {
    private val transport = if (tenant == null) demoBots() else object : BotTransport {
        // Only a read may be repeated.
        override suspend fun request(path: String, body: JSONObject?, method: String) =
            if (method == "GET") tenant.read(path) else tenant.request(path, body, method)
        override fun stream(path: String, body: JSONObject) = tenant.stream(path, body)
    }

    private val drafts = mutableMapOf<String, MutableState<String>>()
    fun draftFor(id: String) = drafts.getOrPut(id) { mutableStateOf("") }
    var bots by mutableStateOf(emptyList<Bot>())
        private set
    var unread by mutableStateOf(emptySet<String>())
        private set
    var selected by mutableStateOf<Bot?>(null)
    private val root = "v1/ai/bots"

    suspend fun list() {
        val page = transport.request(root, null, "GET")
        bots = page.objects("bots").map(Bot::read)
        unread = page.strings("unread").toSet()
        drafts.keys.retainAll(bots.map { it.id }.toSet())
    }

    suspend fun save(bot: Bot) {
        val created = bot.id.isEmpty()
        if (!created && !bot.editable) throw ApiError("この Bot を編集できません。")
        val saved = Bot.read(transport.request(
            if (created) root else "$root/" + botId(bot.id), bot.fields(), if (created) "POST" else "PATCH"
        ))
        bots = listOf(saved) + bots.filterNot { it.id == saved.id }
        selected = saved
    }

    suspend fun delete(bot: Bot) {
        if (!bot.editable) throw ApiError("この Bot を削除できません。")
        call(bot, method = "DELETE")
        drafts.remove(bot.id)
        bots = bots.filterNot { it.id == bot.id }
        selected = null
    }

    private fun path(bot: Bot, parts: Array<out String>) =
        (listOf(root, botId(bot.id)) + parts.map(::botId)).joinToString("/")

    suspend fun call(
        bot: Bot, vararg parts: String, query: String = "", body: JSONObject? = null,
        method: String = if (body == null) "GET" else "POST"
    ): JSONObject {
        if ((parts.firstOrNull() == "friends" || parts.firstOrNull() == "mac-requests") && !bot.privateOwner) {
            throw ApiError("この操作は自分の非公開 Bot だけで利用できます。")
        }
        return transport.request(path(bot, parts) + query, body, method)
    }

    /** A job the Bot started. Read only: the agent pushes and opens the pull request itself. */
    suspend fun codingJob(id: String) =
        transport.request("v1/agent/coding-jobs/" + botId(id), null, "GET")

    suspend fun history(bot: Bot, from: String? = null, before: String? = null): BotPage {
        fun encode(cursor: String) = URLEncoder.encode(cursor, "UTF-8")
        val query = when {
            from != null -> "?from=" + encode(from)
            before != null -> "?limit=30&before=" + encode(before)
            else -> "?limit=30"
        }
        val data = call(bot, "messages", query = query)
        val log = BotLog()
        data.objects("messages").forEach(log::append)
        return BotPage(log, data.stringOrNull("start"), data.getBoolean("has_earlier"), data.getBoolean("answering"))
    }

    suspend fun send(bot: Bot, message: String, log: BotLog) {
        val text = message.trim()
        if (text.toByteArray().size !in 1..65536) throw ApiError("メッセージを1〜65,536バイトで入力してください。")
        log.append(JSONObject().put("type", "user").put("text", text))
        transport.stream(path(bot, arrayOf("messages")), JSONObject().put("message", text)).collect {
            if (it.optString("type") != "user") log.append(it)
        }
    }

    suspend fun markRead(bot: Bot, notice: BotNotice) {
        call(bot, "read", body = JSONObject().put("notice_id", notice.id))
        unread = unread - bot.id
    }
}

internal data class BotPage(val log: BotLog, val start: String?, val hasEarlier: Boolean, val answering: Boolean)
