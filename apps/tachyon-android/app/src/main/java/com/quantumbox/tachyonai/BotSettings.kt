package com.quantumbox.tachyonai

import android.app.TimePickerDialog
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.CancellationException
import org.json.JSONArray
import org.json.JSONObject

private fun localTime(text: String): String = runCatching {
    DateTimeFormatter.ofPattern("M/d HH:mm").withZone(ZoneId.systemDefault()).format(Instant.parse(text))
}.getOrDefault(text)

private data class Confirmation(val title: String, val message: String, val action: suspend () -> Unit)
private class Settings(val library: BotLibrary, val bot: Bot, val work: BotWork) {
    var confirmation by mutableStateOf<Confirmation?>(null)
    var reload by mutableIntStateOf(0)
    var selectedFriend by mutableStateOf<String?>(null)

    fun confirm(title: String, message: String, action: suspend () -> Unit) {
        confirmation = Confirmation(title, message, action)
    }

    fun applyAction(action: suspend () -> Unit) {
        work.run {
            action()
            reload++
        }
    }
}

@Composable
internal fun BotSettings(chat: Chat, bot: Bot, panel: BotPanel, work: BotWork) {
    val settings = remember { Settings(chat.bots, bot, work) }
    Column(Modifier.widthIn(max = 680.dp).fillMaxWidth().verticalScroll(rememberScrollState())
        .padding(bottom = 18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(bot.name, Modifier.weight(1f), fontWeight = FontWeight.Bold)
            TextButton(enabled = !work.busy, onClick = { settings.reload++ }) { Text("更新") }
        }
        key(settings.reload) {
            when (panel) {
                BotPanel.Schedule -> Schedule(settings, requireNotNull(chat.tenantApi))
                BotPanel.Memory -> Memories(settings)
                BotPanel.Friends -> if (bot.privateOwner) Friends(settings)
                BotPanel.Mac -> if (bot.privateOwner) MacRequests(settings)
                BotPanel.Connections -> Connections(settings, requireNotNull(chat.tenantApi))
                else -> Unit
            }
        }
    }
    settings.confirmation?.let { choice ->
        AlertDialog(onDismissRequest = { settings.confirmation = null },
            title = { Text(choice.title) },
            text = { Text(choice.message, Modifier.verticalScroll(rememberScrollState())) },
            confirmButton = {
                TextButton(enabled = !work.busy, onClick = {
                    settings.confirmation = null
                    settings.applyAction(choice.action)
                }) { Text("実行する") }
            }, dismissButton = {
                TextButton(onClick = { settings.confirmation = null }) { Text("キャンセル") }
            })
    }
}

@Composable
private fun Memories(s: Settings) {
    var entries by remember { mutableStateOf<List<JSONObject>?>(null) }
    LaunchedEffect(Unit) { s.work.run { entries = s.library.call(s.bot, "memories").objects("memories") } }
    val memories = entries ?: return
    if (memories.isEmpty()) Text("記憶はまだありません。")
    memories.forEach { row ->
        val text = row.optString("text")
        Text(text)
        TextButton(enabled = !s.work.busy, onClick = {
            s.confirm("この記憶を削除しますか？", text) {
                s.library.call(s.bot, "memories", row.getString("id"), method = "DELETE")
            }
        }) { Text("忘れる") }
        HorizontalDivider()
    }
}

private suspend fun <T> optionalRead(read: suspend () -> T): T? = try {
    read()
} catch (e: CancellationException) {
    throw e
} catch (e: AuthExpired) {
    throw e
} catch (_: Exception) {
    null
}

internal suspend fun TenantApi.gmailStatus(): JSONObject =
    fetch(base.newBuilder().addPathSegments("v1/integrations/gmail-receive/connection").build()) {
        val value = it.string().trim()
        if (value == "null") JSONObject() else JSONObject(value)
    }

@Composable
private fun Schedule(s: Settings, api: TenantApi) {
    var loaded by remember { mutableStateOf<JSONObject?>(null) }
    var gmail by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) {
        s.work.run {
            loaded = s.library.call(s.bot, "triggers")
            val status = optionalRead { api.gmailStatus() }
            gmail = when {
                status == null -> "Gmail の連携状態を確認できません。"
                !status.has("connected_by_caller") -> "Gmail の受信連携は未接続です。"
                !status.optBoolean("connected_by_caller") -> "別の人が連携しています。"
                status.optBoolean("reauthorization_required") -> "Gmail の再認証が必要です。"
                status.stringOrNull("agent_events_since").isNullOrEmpty() -> "受信連携側で Bot の利用を許可してください。"
                else -> "受信連携で Bot の利用が許可されています。"
            }
        }
    }
    val data = loaded ?: return
    val paused = !data.isNull("paused_at")
    val allowed = data.opt("mail_allowed") as? Boolean
    val enabled = data.optBoolean("mail_enabled")
    val mailReady = data.optBoolean("mail_available") && allowed != false
    fun change(key: String, value: Boolean, label: String) {
        s.confirm(label, "「${s.bot.name}」に対する自分の設定だけが変わります。") {
            val result = s.library.call(s.bot, "triggers", method = "PATCH", body = JSONObject().put(key, value))
            if (key == "mail_allowed" && result.opt(key) != value) throw ApiError("メールの許可設定を確認できませんでした。")
        }
    }
    Text("自動実行にもモデルの利用料がかかります。")
    val pauseLabel = if (paused) "自動実行を再開" else "自動実行を一時停止"
    OutlinedButton(enabled = !s.work.busy, onClick = { change("paused", !paused, pauseLabel) }) { Text(pauseLabel) }
    data.stringOrNull("paused_until")?.let { Text("停止期限　" + localTime(it)) }
    HorizontalDivider()
    Text("Gmail", fontWeight = FontWeight.Bold)
    gmail?.let { Text(it) }
    if (data.has("mail_allowed")) {
        Text(when (allowed) {
            true -> "この Bot にメールの読み取りを許可しています。"
            false -> "メールの読み取りを禁止しています。"
            null -> "これまでの個別設定を使用しています。"
        })
        if (allowed != true) OutlinedButton(onClick = { change("mail_allowed", true, "メールの読み取りを許可しますか？") },
            enabled = !s.work.busy && data.optBoolean("mail_available")) { Text("読み取りを許可") }
        if (allowed != false) OutlinedButton(onClick = { change("mail_allowed", false, "メールの読み取りを禁止しますか？") },
            enabled = !s.work.busy) { Text("読み取りを禁止") }
    }
    val mailLabel = if (enabled) "新着での起動を停止" else "新着で Bot を起動"
    OutlinedButton(onClick = { change("mail_enabled", !enabled, mailLabel) },
        enabled = !s.work.busy && (enabled || mailReady)) { Text(mailLabel) }
    data.stringOrNull("last_checked_at")?.let { Text("前回の確認　" + localTime(it)) }
    HorizontalDivider()
    Text("リマインダー", fontWeight = FontWeight.Bold)
    val reminders = data.optJSONArray("follow_ups") ?: JSONArray()
    if (reminders.length() == 0) Text("会話で「10分後に教えて」と頼むとここに表示されます。")
    for (i in 0 until reminders.length()) {
        val item = reminders.optJSONObject(i) ?: continue
        val text = localTime(item.optString("due_at")) + "　" + item.optString("reason")
        Text(text)
        TextButton(enabled = !s.work.busy, onClick = {
            s.confirm("この予定を取り消しますか？", text) {
                s.library.call(s.bot, "follow-ups", item.getString("id"), method = "DELETE")
            }
        }) { Text("取り消す") }
    }
    HorizontalDivider()
    Text("定期実行", fontWeight = FontWeight.Bold)
    val schedule = data.optJSONObject("schedule")
    schedule?.stringOrNull("next_at")?.let { Text("次回　" + localTime(it)) }
    if (schedule?.optJSONObject("delegated_task") != null) {
        Text("この予定はタスクを実行します。変更するには Bot に相談してください。")
    } else if (data.optBoolean("schedule_available")) {
        ScheduleForm(s, schedule, mailReady)
    }
    if (schedule != null) TextButton(enabled = !s.work.busy, onClick = {
        s.confirm("定期実行を削除しますか？", schedule.optString("task")) {
            s.library.call(s.bot, "schedule", method = "DELETE")
        }
    }) { Text("定期実行を削除") }
}

@Composable
private fun ScheduleForm(s: Settings, value: JSONObject?, mailReady: Boolean) {
    val context = LocalContext.current
    val zone = value?.stringOrNull("timezone") ?: ZoneId.systemDefault().id
    val days = listOf("*" to "毎日", "1-5" to "平日", "1" to "毎週月曜", "2" to "毎週火曜", "3" to "毎週水曜",
        "4" to "毎週木曜", "5" to "毎週金曜", "6" to "毎週土曜", "0" to "毎週日曜")
    val cron = value?.stringOrNull("cron") ?: "0 9 * * 1-5"
    val fields = cron.split(' ')
    var hour by remember { mutableIntStateOf(fields.getOrNull(1)?.toIntOrNull() ?: 9) }
    var minute by remember { mutableIntStateOf(fields.first().toIntOrNull() ?: 0) }
    var day by remember { mutableStateOf(days.find { it.first == fields.last() } ?: days.first()) }
    var expanded by remember { mutableStateOf(false) }
    var task by remember { mutableStateOf(value?.stringOrNull("task").orEmpty()) }
    var mail by remember { mutableStateOf(value?.optBoolean("reads_mail") == true) }
    val standard = remember { cron == "$minute $hour * * " + day.first && hour in 0..23 && minute in 0..59 }
    val time = if (standard) day.second + String.format(Locale.JAPAN, " %02d:%02d", hour, minute) else cron
    Text(zone)
    if (standard) {
        Row {
            Box {
                OutlinedButton(onClick = { expanded = true }) { Text(day.second) }
                DropdownMenu(expanded, { expanded = false }) {
                    days.forEach { item ->
                        DropdownMenuItem(text = { Text(item.second) }, onClick = { day = item; expanded = false })
                    }
                }
            }
            OutlinedButton(onClick = {
                TimePickerDialog(context, { _, h, m -> hour = h; minute = m }, hour, minute, true).show()
            }) { Text(String.format(Locale.JAPAN, "%02d:%02d", hour, minute)) }
        }
    } else Text(time)
    OutlinedTextField(task, { task = it }, label = { Text("実行する内容") }, modifier = Modifier.fillMaxWidth(), minLines = 2)
    Row(verticalAlignment = Alignment.CenterVertically) {
        Checkbox(mail, { mail = it }, enabled = mail || mailReady)
        Text("実行時に Gmail を確認する")
    }
    Button(enabled = !s.work.busy && task.trim().toByteArray().size in 1..2048 && (mailReady || !mail), onClick = {
        val payload = JSONObject().put("cron", if (standard) "$minute $hour * * " + day.first else cron)
            .put("timezone", zone).put("task", task.trim()).put("reads_mail", mail)
        val mailNote = if (mail) "Gmail を確認します。\n" else ""
        s.confirm("定期実行を保存しますか？", "$time　$zone\n$task\n${mailNote}自動実行にも利用料がかかります。") {
            s.library.call(s.bot, "schedule", body = payload, method = "PUT")
        }
    }) { Text("定期実行を保存") }
}

@Composable
private fun Connections(s: Settings, api: TenantApi) {
    val browser = LocalUriHandler.current
    val groups = listOf("連携" to "integrations", "プロバイダー" to "integrations/providers", "Marketplace" to "ai/marketplace")
    Text("この会社の連携先と Agent 用の機能は管理画面で確認できます。導入しても Bot に利用権限は付きません。")
    var rows by remember { mutableStateOf<List<String>>(emptyList()) }
    var selected by remember { mutableIntStateOf(0) }
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        groups.forEachIndexed { index, group ->
            SegmentedButton(selected = index == selected, shape = SegmentedButtonDefaults.itemShape(index, groups.size),
                enabled = !s.work.busy, onClick = { rows = emptyList(); selected = index }) { Text(group.first) }
        }
    }
    val path = groups[selected].second
    LaunchedEffect(selected) {
        s.work.run {
            rows = when (selected) {
                0 -> {
                    val states = optionalRead { api.request("v1/integrations/connections").objects("connections") }
                    api.request("v1/integrations").objects("integrations").map { service ->
                        val active = states?.any { it.optString("integration_id") == service.optString("id") && it.optString("status") == "active" }
                        val status = when {
                            !service.optBoolean("is_enabled") -> "利用停止中"
                            service.optBoolean("requires_setup") -> "初期設定が必要"
                            active == null -> "状態不明"
                            active -> "接続済み"
                            else -> "未接続"
                        }
                        val name = if (service.optString("provider") == "gmail") "Gmail（送信専用）" else service.getString("name")
                        "$name　$status"
                    }
                }
                1 -> api.fetch(api.base.newBuilder().addPathSegments("v1/integrations/providers").build()) { response ->
                    val list = JSONArray(response.string())
                    List(list.length()) { i ->
                        val provider = list.getJSONObject(i)
                        val active = provider.optJSONObject("connection")?.optString("status") == "active"
                        provider.getString("name") + if (active) "　接続済み" else "　未接続"
                    }
                }
                else -> api.request("v1/ai/marketplace/items").objects("items").map {
                    val state = when {
                        it.optString("availability") == "coming_soon" -> "提供予定"
                        !it.isNull("installation") || (it.optJSONArray("bundled_by_plugins")?.length() ?: 0) > 0 -> "導入済み"
                        else -> "未導入"
                    }
                    it.getString("display_name") + "　" + state
                }
            }
        }
    }
    if (api.tenantId.matches(Regex("tn_[a-zA-Z0-9_]+"))) {
        TextButton(onClick = { browser.openUri("https://platform-ui.txcloud.app/$path?tenant=" + api.tenantId) }) { Text("管理画面を開く") }
    }
    var search by remember(selected) { mutableStateOf("") }
    OutlinedTextField(search, { search = it }, label = { Text("名前で検索") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
    rows.filter { it.contains(search.trim(), true) }.forEach { Text(it) }
}

@Composable
private fun Friends(s: Settings) {
    var selected by s::selectedFriend
    var inbox by remember { mutableStateOf<JSONObject?>(null) }
    var candidates by remember { mutableStateOf(emptyList<JSONObject>()) }
    LaunchedEffect(selected) {
        s.work.run {
            val query = selected?.let { "?friendship_id=" + botId(it) }.orEmpty()
            inbox = s.library.call(s.bot, "friends", query = query)
            if (selected == null) {
                candidates = optionalRead {
                    val found = s.library.call(s.bot, "friends", "candidates")
                    if (found.optBoolean("enabled")) found.objects("candidates") else emptyList()
                }.orEmpty()
            }
        }
    }
    val data = inbox ?: return
    val friends = data.objects("friends")
    fun ask(title: String, detail: String, action: String, id: String, extra: JSONObject = JSONObject()) {
        val payload = extra.put("action", action).put(if (action == "invite") "peer_bot_id" else "friendship_id", id)
        s.confirm(title, detail) { s.library.call(s.bot, "friends", body = payload) }
    }
    if (selected == null) {
        Text("自分の Bot ID")
        SelectionContainer { Text(s.bot.id) }
        friends.forEach { peer ->
            val id = peer.optString("id")
            val name = peer.stringOrNull("peer_name") ?: peer.optString("peer_bot_id")
            HorizontalDivider()
            Text(name, fontWeight = FontWeight.Bold)
            Text(peer.optString("peer_bot_id"))
            when (peer.optString("status")) {
                "incoming" -> Button(onClick = { ask("友達申請を承認しますか？", name, "accept", id) }, enabled = !s.work.busy) { Text("承認") }
                "outgoing" -> Text("申請中")
                "accepted" -> Button(enabled = !s.work.busy, onClick = { inbox = null; selected = id }) {
                    Text("やり取りを開く　未回答 " + peer.optInt("pending_questions"))
                }
            }
            TextButton(enabled = !s.work.busy, onClick = { ask("この関係を解除しますか？", name, "remove", id) }) { Text("解除") }
        }
        HorizontalDivider()
        Text("友達を追加", fontWeight = FontWeight.Bold)
        candidates.filter { candidate -> friends.none { it.optString("peer_bot_id") == candidate.optString("bot_id") } }.forEach {
            val name = it.optString("owner_name") + "　" + it.optString("bot_name")
            OutlinedButton(onClick = { ask("友達申請を送りますか？", name, "invite", it.optString("bot_id")) }, enabled = !s.work.busy) { Text(name) }
        }
        var peer by remember { mutableStateOf("") }
        OutlinedTextField(peer, { peer = it }, label = { Text("相手の Bot ID") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
        Button(enabled = !s.work.busy && peer.trim().matches(Regex("[a-zA-Z0-9_-]+")) && peer.trim() != s.bot.id,
            onClick = { ask("友達申請を送りますか？", peer, "invite", peer.trim()) }) { Text("申請する") }
    } else {
        TextButton(enabled = !s.work.busy, onClick = { inbox = null; selected = null }) { Text("友達一覧へ") }
        val peer = friends.find { it.optString("id") == selected && it.optString("status") == "accepted" } ?: return
        val id = peer.getString("id")
        val name = peer.stringOrNull("peer_name") ?: peer.optString("peer_bot_id")
        Text(name, fontWeight = FontWeight.Bold)
        Text("入力した質問と許可した回答だけをやり取りします。チャットや記憶は共有しません。")
        var question by remember { mutableStateOf("") }
        val requestId = remember(question) { UUID.randomUUID().toString().replace("-", "") }
        OutlinedTextField(question, { question = it }, label = { Text("質問") }, modifier = Modifier.fillMaxWidth())
        Button(enabled = !s.work.busy && question.trim().toByteArray().size in 1..2048, onClick = {
            ask("質問を送りますか？", name + "\n" + question, "ask", id,
                JSONObject().put("question", question.trim()).put("request_id", requestId))
        }) { Text("質問する") }
        data.objects("exchanges").forEach { exchange ->
            val mine = exchange.optBoolean("sent_by_me", true)
            val text = exchange.optString("question")
            val outcome = exchange.optString("outcome")
            fun response() = JSONObject().put("exchange_id", exchange.optString("id"))
            HorizontalDivider()
            Text((if (mine) "自分の質問　" else "届いた質問　") + text)
            when (outcome) {
                "pending" -> if (mine) Text("回答待ち") else {
                    var answer by remember { mutableStateOf("") }
                    var repeat by remember { mutableStateOf(false) }
                    OutlinedTextField(answer, { answer = it }, label = { Text("回答") }, modifier = Modifier.fillMaxWidth())
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(repeat, { repeat = it })
                        Text("同じ相手の同じ質問にこの回答を自動で返す")
                    }
                    Button(enabled = !s.work.busy && answer.trim().toByteArray().size in 1..2048,
                        onClick = {
                            ask(if (repeat) "回答を送り、自動回答を許可しますか？" else "回答を送りますか？",
                                name + "\n" + text + "\n" + answer, "answer", id,
                                response().put("answer", answer.trim()).put("allow_repeat", repeat))
                        }) { Text("回答する") }
                    TextButton(enabled = !s.work.busy, onClick = { ask("回答を断りますか？", text, "decline", id, response()) }) { Text("断る") }
                }
                "answered", "automatic" -> {
                    Text("回答　" + exchange.stringOrNull("answer").orEmpty())
                    if (!mine && outcome == "answered" && exchange.optBoolean("allow_repeat")) {
                        TextButton(enabled = !s.work.busy, onClick = { ask("自動回答を解除しますか？", text, "revoke", id, response()) }) {
                            Text("自動回答を解除")
                        }
                    }
                }
                "declined" -> Text("回答なし")
            }
        }
    }
}

private val macExtensions = setOf(
    "rs", "py", "ts", "tsx", "js", "jsx", "mjs", "swift", "css", "html", "go", "java", "kt", "rb",
    "cpp", "c", "h", "md", "txt", "vue", "svelte", "dart", "cs", "sql"
)

internal fun validBotFile(file: String): Boolean =
    file.toByteArray().size <= 240 && file.substringAfterLast('.', "").lowercase() in macExtensions &&
        file.split('/').all { part ->
            part.isNotEmpty() && part.first() !in ".- " && part.last() !in ". " &&
                !part.equals("node_modules", true) && part.all { it.isLetterOrDigit() || it in " ._-" }
        }

@Composable
private fun MacRequests(s: Settings) {
    var targets by remember { mutableStateOf<List<JSONObject>?>(null) }
    LaunchedEffect(Unit) { s.work.run { targets = s.library.call(s.bot, "mac-requests").objects("destinations") } }
    Text("登録した Mac で変更案を作ります。差分の確認と反映は Mac で行います。依頼文に秘密情報を書かないでください。")
    if (targets?.isEmpty() == true) Text("先に Mac 版でこの Bot に Mac を登録してください。")
    targets?.forEach { target ->
        val label = target.optString("label")
        val id = target.optString("id")
        val request = target.stringOrNull("request_id")
        val phase = target.optString("state")
        HorizontalDivider()
        Text(label, fontWeight = FontWeight.Bold)
        Text(when (phase) {
            "idle" -> "依頼できます"
            "queued" -> "Mac の受け取り待ち"
            "preparing" -> "変更案を作成中"
            "review" -> "Mac で差分を確認できます"
            "applying" -> "Mac で反映中"
            "applied" -> "反映しました"
            "discarded" -> "変更案を破棄しました"
            "cancelled" -> "取り消しました"
            "failed" -> "Mac で確認してください"
            "expired" -> "期限切れ"
            else -> "状態不明"
        })
        target.stringOrNull("file_name")?.let { Text(it) }
        target.stringOrNull("instruction")?.let { Text(it) }
        target.stringOrNull("last_seen_at")?.let { Text("Mac の最終接続　" + localTime(it)) }
        if (phase in listOf("idle", "applied", "discarded", "cancelled", "failed", "expired")) {
            var file by remember { mutableStateOf("") }
            var instructions by remember { mutableStateOf("") }
            OutlinedTextField(file, { file = it }, label = { Text("相対ファイル名（例：src/main.py）") },
                modifier = Modifier.fillMaxWidth(), singleLine = true)
            OutlinedTextField(instructions, { instructions = it }, label = { Text("依頼文") }, modifier = Modifier.fillMaxWidth())
            if (file.isNotBlank() && !validBotFile(file)) Text("作業フォルダ内のソースファイルを相対パスで指定してください。")
            val cleaned = instructions.trim()
            val valid = validBotFile(file) && cleaned.toByteArray().size in 1..4096 && cleaned.none {
                (it.isISOControl() && it != '\n') || Character.getType(it) == Character.FORMAT.toInt()
            }
            Button(enabled = valid && !s.work.busy, onClick = {
                val payload = JSONObject().put("action", "submit").put("destination_id", id)
                    .put("file_name", file).put("instruction", cleaned).put("previous_id", request ?: JSONObject.NULL)
                s.confirm("Mac に変更案を依頼しますか？", label + "\n" + file + "\n" + cleaned) {
                    s.library.call(s.bot, "mac-requests", body = payload)
                }
            }) { Text("依頼する") }
            TextButton(enabled = !s.work.busy, onClick = {
                s.confirm("この Mac の登録を解除しますか？", label + " への依頼を停止します。再登録は Mac で行います。") {
                    s.library.call(s.bot, "mac-requests", body = JSONObject().put("action", "unregister").put("destination_id", id))
                }
            }) { Text("登録を解除") }
        } else if (phase in listOf("queued", "preparing", "review") && request != null) {
            TextButton(enabled = !s.work.busy, onClick = {
                s.confirm("依頼を取り消しますか？", label) {
                    s.library.call(s.bot, "mac-requests", body = JSONObject().put("action", "cancel")
                        .put("destination_id", id).put("request_id", request))
                }
            }) { Text("依頼を取り消す") }
        }
    }
}
