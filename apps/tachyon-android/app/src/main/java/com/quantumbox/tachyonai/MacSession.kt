package com.quantumbox.tachyonai

import androidx.compose.runtime.*
import org.json.JSONObject

internal fun visible(text: String) = buildString {
    text.replace("\r\n", "\n").codePoints().forEach { c ->
        when {
            c == 9 || c == 10 || c == 32 || c == 0x3000 -> appendCodePoint(c)
            Character.getType(c) in 12..19 || !Character.isDefined(c) ||
                c in 0x115f..0x1160 || c in 0xfe00..0xfe0e || c == 0x034f || c == 0x3164 ->
                append("⟨U+%04X⟩".format(c))
            else -> appendCodePoint(c)
        }
    }
}

internal enum class MacMode(val value: String, val label: String) {
    Confirm("confirm", "承認制"), AiReview("ai", "AI確認"), Auto("auto", "全自動");

    companion object {
        // Macs report AI review as confirmation for clients predating this option.
        fun read(data: JSONObject): MacMode? = when (data.opt("mode")) {
            "confirm" -> if (data.opt("aiReview") == true) AiReview else Confirm
            "auto" -> Auto
            else -> null
        }
    }
}

internal enum class Decision(val value: String) {
    Once("allow_once"), Session("allow_session"), Always("allow_always"), Deny("deny")
}

internal class Approval(row: JSONObject) {
    val id = (row.get("id") as String).also { require(it.isNotBlank()) }
    val tool = row.opt("tool") as? String
    val folder = row.opt("folder") as? String
    val detail = row.opt("detail") as? String
    val diff = row.opt("diff") as? String
    val expires = (row.opt("expires_at") as? Number)?.toLong() ?: 0L
    val complete = row.opt("complete") == true && !tool.isNullOrBlank() && folder != null &&
        detail != null && (row.isNull("diff") || diff != null)
    val session = row.opt("can_allow_session") == true
    /** The very same command in the same folder, also in later sessions. */
    val always = row.opt("can_allow_always") == true
    /** Why the agent wants it, in its own words. Nobody checked them. */
    val reason = (row.opt("reason") as? String)?.takeIf { it.isNotBlank() }
    /** A permission for the session covers changes to files, or only this very command. */
    val changesFile = tool == "edit" || tool == "write"
    val sessionLabel = if (changesFile) "このセッションでは許可" else "同じコマンドはこのセッション中許可"
    /** Short enough to read to its end in the card of the conversation. */
    val fitsCard = complete && listOf(reason.orEmpty(), detail.orEmpty(), diff.orEmpty()).joinToString("\n")
        .let { text -> text.length <= 4000 && text.count { it == '\n' } < 60 }

    fun allows(decision: Decision, current: Boolean, seen: Boolean, verified: Boolean, now: Long): Boolean =
        current && (decision == Decision.Deny ||
            (complete && seen && expires > now && verified && when (decision) {
                Decision.Session -> session
                Decision.Always -> always
                else -> true
            }))

    companion object {
        const val ALWAYS = "このフォルダの同じコマンドは常に許可"
    }
}

internal data class MacItem(
    val id: String, val kind: String, val text: String,
    val title: String = "", val diff: String = "", val status: String = "", val name: String = "",
    /** The MCP server whose page shows the result of this tool. */
    val app: String? = null,
) {
    val output get() = text

    companion object {
        fun read(row: JSONObject): MacItem {
            val kind = row.getString("kind")
            return MacItem(row.getString("id"), kind,
                row.opt(if (kind == "tool") "output" else "text") as? String ?: "",
                row.optString("title"), row.opt("diff") as? String ?: "", row.optString("status"),
                row.optString("name"), row.optJSONObject("app")?.stringOrNull("server"))
        }
    }
}

internal data class MacModel(val id: String, val provider: String, val name: String) {
    fun matches(other: MacModel) = id == other.id && provider == other.provider

    companion object {
        fun from(row: JSONObject): MacModel {
            val id = row.optString("id")
            return MacModel(id, row.optString("provider"), (row.opt("name") as? String)?.takeIf { it.isNotBlank() } ?: id)
        }
    }
}

/** Work that a Tachyon Bot asked the Mac to do. A Mac before 0.6.5 does not tell the job
 * it started with, which the server needs to continue it. */
internal class MacBotWork(val job: String?, val pullRequest: String?) {
    companion object {
        fun from(session: JSONObject): MacBotWork? = session.optJSONObject("bot")?.let { bot ->
            MacBotWork((bot.opt("job") as? String)?.takeIf { it.matches(Regex("[0-9A-Za-z_-]+")) },
                (bot.opt("pull_request") as? String)?.takeIf { it.startsWith("https://github.com/") })
        }
    }
}

internal class MacSession(val id: String, data: JSONObject) {
    private val details = data.getJSONObject("session")
    private val epoch = data.get("epoch")
    private var seq = data.getLong("seq")

    init {
        require(data.opt("reset") == true && details.getString("id") == id)
        require(epoch is String || epoch is Int || epoch is Long)
    }

    val title = details.optString("title").ifBlank { details.optString("folder_name") }
    val folder: String = details.optString("folder")
    /** The name of the repository where the folder is a worktree, or else of the folder. */
    val place = details.optString("folder_name").ifBlank { folder.substringAfterLast('/') }
    val worktree = details.optBoolean("worktree")
    val bot = MacBotWork.from(details)
    val agent: String = WorkAgent.of(details)?.label ?: details.optString("agent")
    var state by mutableStateOf(details.getString("state"))
    var mode by mutableStateOf(MacMode.read(data))
        private set
    var model by mutableStateOf(data.optJSONObject("model")?.let(MacModel::from))
        private set
    val items = data.objects("items").map(MacItem::read).toMutableStateList()
    val approvals = data.objects("approvals").map(::Approval).toMutableStateList()

    fun canAllowSession(approval: Approval) = mode == MacMode.Confirm && approval.session

    fun apply(envelope: JSONObject): Boolean {
        if (envelope.opt("session") != id) return true
        if (envelope.opt("epoch") != epoch) return false
        val next = envelope.getLong("seq")
        if (next <= seq) return true
        if (next != seq + 1) return false
        val event = envelope.getJSONObject("event")
        when (event.getString("type")) {
            "item" -> {
                val item = MacItem.read(event.getJSONObject("item"))
                val index = items.indexOfLast { it.id == item.id }
                if (index < 0) items.add(item) else items[index] = item
            }
            "append" -> {
                val index = items.indexOfLast { it.id == event.getString("id") }
                if (index < 0) return false
                items[index] = items[index].copy(text = items[index].text + event.getString("text"))
            }
            "state" -> state = event.getString("state")
            "mode" -> mode = MacMode.read(event)
            "model" -> model = MacModel.from(event)
            "approval" -> {
                val nextApproval = Approval(event.getJSONObject("approval"))
                approvals.removeAll { it.id == nextApproval.id }
                approvals.add(nextApproval)
            }
            "approval_done" -> approvals.removeAll { it.id == event.getString("id") }
        }
        seq = next
        return true
    }
}
