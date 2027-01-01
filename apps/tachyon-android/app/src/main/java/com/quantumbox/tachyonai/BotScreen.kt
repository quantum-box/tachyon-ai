package com.quantumbox.tachyonai

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.*
import org.json.JSONObject

internal enum class BotPanel(val title: String) {
    Main("Bot"), Create("Bot を作る"), Edit("Bot を編集"), Schedule("予定と自動実行"),
    Memory("記憶"), Friends("Bot の友達"), Connections("外部接続と Marketplace"), Mac("Mac に実装を依頼")
}

internal class BotWork(private val scope: CoroutineScope, private val expired: () -> Unit) {
    var busy by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)

    fun run(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        error = null
        scope.launch {
            try {
                block()
            } catch (e: CancellationException) {
                throw e
            } catch (_: AuthExpired) {
                expired()
            } catch (e: ApiError) {
                error = e.message
            } catch (_: Exception) {
                error = "Bot の情報を取得できません。通信環境を確認してください。"
            } finally {
                busy = false
            }
        }
    }
}

@Composable
fun BotScreen(chat: Chat, back: () -> Unit) {
    val library = chat.bots
    val bot = library.selected
    var search by remember { mutableStateOf("") }
    var panel by remember { mutableStateOf(BotPanel.Main) }
    var menu by remember { mutableStateOf(false) }
    fun goBack() {
        when {
            panel != BotPanel.Main -> panel = BotPanel.Main
            bot != null -> library.selected = null
            else -> back()
        }
    }
    BackHandler { goBack() }
    key(panel, bot?.id) {
        val scope = rememberCoroutineScope()
        val work = remember { BotWork(scope, chat::expire) }
        Column(
            Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)
                .safeDrawingPadding().imePadding().wrapContentWidth().widthIn(max = 760.dp).padding(horizontal = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            if (panel == BotPanel.Main && bot == null) {
                MobileHeader("Bot", if (chat.isDemo) "オフラインデモ" else chat.login.selected.name, leading = {
                    MobileIcon(!work.busy, { work.run { library.list() } }) { Icon(Icons.Default.Refresh, "Bot を更新") }
                }, trailing = {
                    MobileIcon(action = { panel = BotPanel.Create }) { Icon(Icons.Default.Add, "Bot を作る") }
                })
            } else Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = ::goBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "戻る") }
                Column(Modifier.weight(1f)) {
                    Text(when {
                        panel == BotPanel.Main && bot != null -> bot.name
                        panel == BotPanel.Edit && bot?.editable == false -> "Bot の情報"
                        else -> panel.title
                    },
                        fontWeight = FontWeight.Bold, fontSize = 18.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(if (chat.isDemo) "オフラインデモ" else chat.login.selected.name,
                        style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (panel == BotPanel.Main && bot != null) {
                    Box {
                        IconButton(onClick = { menu = true }, enabled = !work.busy) {
                            Icon(Icons.Default.MoreVert, "Bot の設定")
                        }
                        DropdownMenu(menu, onDismissRequest = { menu = false }) {
                            val choices = buildList {
                                add(BotPanel.Edit)
                                if (!chat.isDemo) {
                                    add(BotPanel.Schedule)
                                    add(BotPanel.Memory)
                                    if (bot.privateOwner) {
                                        add(BotPanel.Friends)
                                        add(BotPanel.Mac)
                                    }
                                    add(BotPanel.Connections)
                                }
                            }
                            choices.forEach { choice ->
                                DropdownMenuItem(text = { Text(if (choice == BotPanel.Edit && !bot.editable) "Bot の情報" else choice.title) }, onClick = { menu = false; panel = choice })
                            }
                        }
                    }
                }
            }
            if (work.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            work.error?.let { message ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(message, Modifier.weight(1f), color = MaterialTheme.colorScheme.error)
                    IconButton(onClick = { work.error = null }) { Icon(Icons.Default.Close, "閉じる") }
                }
            }
            when {
                panel == BotPanel.Create || panel == BotPanel.Edit -> BotEditor(chat, bot, work) { panel = BotPanel.Main }
                bot == null -> {
                    Spacer(Modifier.height(12.dp))
                    SearchField(search, "Bot を検索") { search = it }
                    Box(Modifier.weight(1f)) {
                        BotList(chat, work, search) { panel = BotPanel.Create }
                    }
                    MobileTabs(chat)
                }
                panel == BotPanel.Main -> BotConversation(chat, bot, work)
                else -> BotSettings(chat, bot, panel, work)
            }
        }
    }
}

@Composable
private fun BotList(chat: Chat, work: BotWork, search: String, create: () -> Unit) {
    val library = chat.bots
    LaunchedEffect(Unit) { work.run { library.list() } }
    val colors = MaterialTheme.colorScheme
    LazyColumn(Modifier.widthIn(max = 720.dp).fillMaxWidth(), contentPadding = PaddingValues(vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        val query = search.trim()
        val results = library.bots.filter { it.name.contains(query, true) || it.description.contains(query, true) }
            .sortedBy { it.shared }
        if (results.isEmpty() && query.isNotEmpty() && !work.busy) item {
            Text("一致する Bot はありません。", Modifier.padding(12.dp), color = colors.onSurfaceVariant)
        }
        itemsIndexed(results, key = { _, bot -> bot.id }) { index, bot ->
            if (index == 0 || results[index - 1].shared != bot.shared) {
                Text(if (bot.shared) "共有の Bot" else "自分の Bot", Modifier.padding(bottom = 10.dp),
                    style = MaterialTheme.typography.titleSmall, color = colors.onSurfaceVariant)
            }
            Surface(onClick = { library.selected = bot }, shape = RoundedCornerShape(22.dp),
                border = BorderStroke(1.dp, colors.outlineVariant)) {
                Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    Emblem(R.drawable.ic_bot, if (bot.shared) colors.secondary else colors.primary, 48.dp)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(bot.name, fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
                        if (bot.description.isNotBlank()) Text(bot.description, maxLines = 2,
                            overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium,
                            color = colors.onSurfaceVariant)
                        Row(Modifier.padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                            Icon(if (bot.shared) Icons.Default.Person else Icons.Default.Lock, null,
                                Modifier.size(14.dp), tint = colors.onSurfaceVariant)
                            Text(if (bot.shared) "会社に公開" else "非公開",
                                color = colors.onSurfaceVariant, style = MaterialTheme.typography.labelMedium)
                            if (bot.id in library.unread) {
                                Spacer(Modifier.width(3.dp))
                                Box(Modifier.size(7.dp).background(colors.primary, CircleShape))
                                Text("未読", color = colors.primary, style = MaterialTheme.typography.labelMedium)
                            }
                        }
                    }
                    Glyph(R.drawable.ic_next, size = 18.dp, tint = colors.onSurfaceVariant)
                }
            }
        }
        item {
            Button(onClick = create, modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp),
                shape = RoundedCornerShape(17.dp)) {
                Icon(Icons.Default.Add, null, Modifier.size(20.dp))
                Text("新しい Bot を作る", Modifier.padding(start = 8.dp), fontSize = 16.sp)
            }
            Text("Bot を共有しても、会話と記憶は利用者ごとに分かれます。", Modifier.padding(12.dp),
                color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
        }
    }
}

@Composable
private fun BotEditor(chat: Chat, bot: Bot?, work: BotWork, done: () -> Unit) {
    var draft by remember {
        mutableStateOf(bot ?: Bot("", "", "", "仕事の相談相手として、短く具体的に答えてください。", "", false, true))
    }
    if (!draft.editable) {
        SelectionContainer {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(draft.name, fontWeight = FontWeight.Bold)
                Text(draft.description)
                Text("モデル　" + draft.model.ifBlank { "既定" })
                Text("指示", fontWeight = FontWeight.Bold)
                Text(draft.instructions)
            }
        }
        return
    }
    fun save() {
        val value = draft
        work.run { chat.bots.save(value); done() }
    }
    var sharing by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var models by remember { mutableStateOf(false) }
    Column(Modifier.widthIn(max = 680.dp).verticalScroll(rememberScrollState()).padding(bottom = 18.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        OutlinedTextField(draft.name, { draft = draft.copy(name = it) }, Modifier.fillMaxWidth(),
            singleLine = true, label = { Text("名前") })
        OutlinedTextField(draft.description, { draft = draft.copy(description = it) }, Modifier.fillMaxWidth(),
            label = { Text("説明") }, maxLines = 4)
        OutlinedTextField(draft.instructions, { draft = draft.copy(instructions = it) }, Modifier.fillMaxWidth(),
            label = { Text("指示") }, minLines = 4, maxLines = 8)
        Box {
            val label = chat.models.find { it.id == draft.model }?.name ?: draft.model.ifEmpty { "既定" }
            OutlinedButton(onClick = { models = true }) { Text("モデル　$label"); Icon(Icons.Default.ArrowDropDown, null) }
            DropdownMenu(models, { models = false }, modifier = Modifier.heightIn(max = 320.dp)) {
                (listOf(Model("", "既定")) + chat.models).forEach { model ->
                    DropdownMenuItem(text = { Text(model.name) }, onClick = { draft = draft.copy(model = model.id); models = false })
                }
            }
        }
        if (!chat.isDemo) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("会社に公開", Modifier.weight(1f))
                Switch(draft.shared, { draft = draft.copy(shared = it) })
            }
            if (draft.shared) Text("同じ会社の全員が名前と指示を読めます。指示に秘密情報を書かないでください。")
        }
        if (sharing) AlertDialog(onDismissRequest = { sharing = false },
            title = { Text("会社全員に名前と指示を共有しますか？") },
            text = { Text("友達登録、自動回答の許可、Mac の登録と待機中の依頼は解除され、非公開に戻しても復活しません。") },
            confirmButton = { TextButton(onClick = { sharing = false; save() }) { Text("共有して保存") } },
            dismissButton = { TextButton(onClick = { sharing = false }) { Text("キャンセル") } })
        Button(onClick = { if (draft.shared && bot?.shared != true) sharing = true else save() },
            enabled = !work.busy && draft.name.isNotBlank(), modifier = Modifier.fillMaxWidth()) {
            Text(if (draft.shared) "会社に公開して保存" else "保存")
        }
        if (bot != null) {
            TextButton(onClick = { deleting = true }, enabled = !work.busy) {
                Text("Bot を削除", color = MaterialTheme.colorScheme.error)
            }
            if (deleting) AlertDialog(onDismissRequest = { deleting = false },
                title = { Text("「${bot.name}」を削除しますか？") },
                text = { Text("全員が使えなくなり、自動実行も停止します。友達や Mac の登録、待機中の依頼は解除されます。元に戻せません。") },
                confirmButton = { TextButton(onClick = { deleting = false; work.run { chat.bots.delete(bot); done() } }) { Text("削除する") } },
                dismissButton = { TextButton(onClick = { deleting = false }) { Text("キャンセル") } })
        }
    }
}

@Composable
private fun ColumnScope.BotConversation(chat: Chat, bot: Bot, work: BotWork) {
    val library = chat.bots
    val focus = LocalFocusManager.current
    val list = rememberLazyListState()
    var page by remember { mutableStateOf<BotPage?>(null) }
    var before by remember { mutableStateOf<String?>(null) }
    var earlier by remember { mutableStateOf(emptyList<BotRow>()) }
    var failed by remember { mutableStateOf(false) }
    var sending by remember { mutableStateOf(false) }
    var draft by library.draftFor(bot.id)
    val canWrite = !work.busy && !failed && page?.answering == false
    val rows = earlier + page?.log?.rows.orEmpty()
    val apps = rememberMcpApps({ app, body -> library.call(bot, "mcp-apps", app, body = body) }, chat::expire) {
        draft = if (draft.isBlank()) it else draft + "\n" + it
    }
    val newestApp = page?.log?.rows?.lastOrNull { it.app != null }

    suspend fun reload() {
        failed = true
        val current = page
        val loaded = library.history(bot, from = current?.start)
        if (current?.start == null) before = loaded.start.takeIf { loaded.hasEarlier }
        page = loaded
        failed = false
    }

    val owner = LocalLifecycleOwner.current
    LaunchedEffect(owner) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            do {
                if (!work.busy && !failed) work.run { reload() }
                delay(60_000)
            } while (isActive)
        }
    }

    if (page?.answering == true) LaunchedEffect(owner) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            while (isActive) {
                delay(3000)
                if (!work.busy && !failed) work.run { reload() }
            }
        }
    }

    // An answer or a notice may have changed the development. Look more often while some runs.
    val developments = remember { BotDevelopments(library, bot) }
    val answering = sending || page?.answering == true
    val notice = rows.lastOrNull { it.notice != null }?.notice?.id
    if (!answering) LaunchedEffect(owner, notice) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            while (isActive && !developments.unavailable) {
                try {
                    developments.refresh()
                } catch (_: AuthExpired) {
                    chat.expire()
                    return@repeatOnLifecycle
                }
                delay(if (developments.active > 0) 15_000 else 60_000)
            }
        }
    }

    fun send() {
        if (!canWrite || draft.isBlank()) return
        val log = page?.log ?: return
        val text = draft
        val count = log.rows.size
        focus.clearFocus()
        work.run {
            sending = true
            draft = ""
            failed = true
            try {
                var problem: Exception? = null
                try {
                    library.send(bot, text, log)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: AuthExpired) {
                    throw e
                } catch (e: Exception) {
                    problem = e
                }
                try {
                    reload()
                } catch (error: Exception) {
                    if (error !is CancellationException && problem != null && draft.isEmpty()) draft = text
                    throw error
                }
                if (problem != null && page?.log?.rows?.drop(count)?.none { it.user && it.raw == text.trim() } == true) {
                    if (draft.isEmpty()) draft = text
                    throw problem
                }
            } finally {
                sending = false
            }
        }
    }

    val newest = rows.lastOrNull { it.notice?.read == false }?.notice
    val atBottom by remember { derivedStateOf { !list.canScrollBackward } }
    val resumed by owner.lifecycle.currentStateAsState()
    LaunchedEffect(newest?.id, atBottom, resumed, page) {
        if (newest == null || !atBottom || resumed != Lifecycle.State.RESUMED || sending || failed) return@LaunchedEffect
        try {
            library.markRead(bot, newest)
            if (rows.lastOrNull { it.notice?.read == false }?.notice?.id == newest.id) {
                fun read(row: BotRow) = row.copy(notice = row.notice?.copy(read = true))
                earlier = earlier.map(::read)
                page?.log?.rows?.let { log -> log.indices.forEach { i -> log[i] = read(log[i]) } }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: AuthExpired) {
            chat.expire()
        } catch (_: Exception) {
            // Keep unread notices until the next foreground refresh.
        }
    }

    if (failed && !work.busy) {
        TextButton(onClick = { work.run { reload() } }) { Text("会話を読み直す") }
    }
    BotDevelopmentPanel(developments)
    LazyColumn(Modifier.widthIn(max = 720.dp).fillMaxWidth().weight(1f), state = list, reverseLayout = true,
        verticalArrangement = Arrangement.spacedBy(14.dp), contentPadding = PaddingValues(vertical = 12.dp)) {
        if (sending || page?.answering == true) item { Text("返答中…", color = MaterialTheme.colorScheme.primary) }
        itemsIndexed(rows.asReversed()) { index, row ->
            Column(Modifier.fillMaxWidth(), horizontalAlignment = if (row.user) Alignment.End else Alignment.Start) {
                if (row.app != null) key(row.app.id) { McpAppPanel(apps, row.app, row == newestApp) }
                else Message(row.text, row.user, if (row.notice == null) bot.name else "お知らせ", row.failed, bot = true,
                    inertLinks = row.inertLinks)
                if (index == 0 && canWrite && draft.isBlank()) row.options.forEach { choice ->
                    OutlinedButton(onClick = { draft = choice }) { Text(choice) }
                }
                row.notice?.let { notice ->
                    Row(Modifier.horizontalScroll(rememberScrollState())) {
                        if (!notice.read) Text("未読", color = MaterialTheme.colorScheme.primary)
                        if (notice.rateable) listOf("good" to "役に立った", "bad" to "不要").forEach { (value, label) ->
                            TextButton(enabled = !work.busy, onClick = {
                                work.run {
                                    val rating = if (notice.rating == value) JSONObject.NULL else value
                                    library.call(bot, "notices", notice.id, "rating", body = JSONObject().put("rating", rating), method = "PUT")
                                    earlier = earlier.map { line ->
                                        if (line.notice?.id == notice.id) line.copy(notice = notice.copy(rating = rating as? String)) else line
                                    }
                                    reload()
                                }
                            }) { Text(if (notice.rating == value) "✓ $label" else label) }
                        }
                    }
                }
            }
        }
        if (before != null) item {
            TextButton(enabled = !work.busy, onClick = {
                val cursor = before
                work.run {
                    val previous = library.history(bot, before = cursor)
                    before = previous.start.takeIf { previous.hasEarlier && it != cursor }
                    earlier = previous.log.rows + earlier
                }
            }) { Text("以前の会話を読む") }
        }
        if (page != null && rows.isEmpty()) item {
            Column(Modifier.fillParentMaxHeight(.86f).verticalScroll(rememberScrollState()).fillMaxWidth().padding(vertical = 20.dp),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                Emblem(R.drawable.ic_bot, size = 72.dp)
                Text(bot.name, Modifier.padding(top = 18.dp), style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold)
                Text(bot.description.ifEmpty { "話しかけてみましょう。" }, Modifier.padding(top = 8.dp),
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    val tooLong = draft.toByteArray().size > 65536
    if (tooLong) Text("メッセージを短くしてください。", color = MaterialTheme.colorScheme.error)
    Box(Modifier.widthIn(max = 720.dp).fillMaxWidth().padding(vertical = 10.dp)) {
        MessageBar(chat, draft, { draft = it }, "メッセージを入力",
            actionLabel = "Bot に送信", enabled = canWrite && draft.isNotBlank() && !tooLong, action = ::send,
            dictate = { text -> draft = listOf(draft, text).filter(String::isNotBlank).joinToString("\n") })
    }
}
