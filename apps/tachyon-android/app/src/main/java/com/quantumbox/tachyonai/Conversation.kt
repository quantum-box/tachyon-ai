package com.quantumbox.tachyonai

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.*
import androidx.compose.ui.unit.*
import kotlinx.coroutines.launch

private val colors @Composable get() = MaterialTheme.colorScheme

@Composable
fun Conversation(chat: Chat, select: (Tenant) -> Unit, logout: () -> Unit) {
    val back = { chat.tab = MobileTab.Chat }
    when (chat.tab) {
        MobileTab.Bot -> return BotScreen(chat, back)
        MobileTab.Workspace -> return MacScreen(chat, back)
        MobileTab.Chat -> Unit
    }
    val drawer = rememberDrawerState(DrawerValue.Closed)
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val input = remember { FocusRequester() }
    val streaming = chat.turn is Turn.Streaming
    val inThread = chat.session != null || chat.currentProject != null || chat.messages.isNotEmpty()
    val home = { focus.clearFocus(); chat.open(null) }
    val showHistory = { focus.clearFocus(); scope.launch { drawer.open() }; Unit }
    val closeHistory = {
        focus.clearFocus()
        scope.launch { drawer.close() }
        Unit
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val expanded = maxWidth >= 840.dp
        // Back leads to the list and never stops a reply. A wide screen already shows the list.
        BackHandler(enabled = if (expanded) inThread && !streaming else inThread && drawer.isClosed,
            onBack = if (expanded) home else showHistory)
        val content: @Composable () -> Unit = {
            Column(Modifier.fillMaxSize().background(colors.background).safeDrawingPadding().imePadding(),
                horizontalAlignment = Alignment.CenterHorizontally) {
                Box(Modifier.padding(horizontal = 16.dp)) {
                    MobileHeader(chat.session?.name ?: if (chat.currentProject != null) "プロジェクト" else "Chat",
                        if (chat.isDemo) "オフラインデモ" else (chat.currentProject?.name?.takeIf { chat.session != null } ?: chat.login.selected.name),
                        leading = {
                            if (inThread && expanded) MobileIcon(!streaming, home) {
                                Icon(Icons.AutoMirrored.Filled.ArrowBack, "Chat ホームに戻る")
                            } else if (inThread) MobileIcon(action = showHistory) {
                                Icon(Icons.AutoMirrored.Filled.ArrowBack, "チャット一覧に戻る")
                            } else if (!expanded) MobileIcon(action = showHistory) {
                                Glyph(R.drawable.ic_history, "チャット一覧", 24.dp)
                            }
                            else Brand(36.dp)
                        }, trailing = {
                            MobileIcon(!streaming, home) {
                                Glyph(R.drawable.ic_chat, "新規チャット", 23.dp)
                            }
                        })
                }
                ChatBody(chat, input)
                if (chat.turn !is Turn.LoadError && chat.turn !is Turn.Loading) Composer(chat, input)
                MobileTabs(chat)
            }
        }
        if (expanded) {
            Row {
                Surface(modifier = Modifier.width(312.dp).fillMaxHeight(), color = colors.surface) {
                    Box(Modifier.safeDrawingPadding()) { History(chat, select, logout, active = true) { focus.clearFocus() } }
                }
                VerticalDivider(color = colors.outlineVariant)
                Box(Modifier.weight(1f)) { content() }
            }
        } else {
            ModalNavigationDrawer(
                drawerState = drawer,
                drawerContent = {
                    ModalDrawerSheet(drawerState = drawer, drawerContainerColor = colors.surface) {
                        // The list is above the conversation, so back from it goes home, not into the conversation again.
                        BackHandler(enabled = drawer.isOpen && inThread && !streaming) { home(); closeHistory() }
                        History(chat, select, logout, drawer.isOpen, closeHistory)
                    }
                }, content = content
            )
        }
    }
}

@Composable
private fun ColumnScope.ChatBody(chat: Chat, input: FocusRequester) {
    Box(Modifier.weight(1f).widthIn(max = 760.dp).fillMaxWidth(), contentAlignment = Alignment.Center) {
        when (val turn = chat.turn) {
            Turn.Loading -> CircularProgressIndicator()
            is Turn.LoadError -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Text(turn.detail, Modifier.padding(20.dp), color = colors.error)
                OutlinedButton(onClick = { chat.open(chat.session) }) { Text("もう一度読み込む") }
            }
            else -> when {
                chat.messages.isNotEmpty() -> key(chat.messages.first()) { Transcript(chat) }
                chat.currentProject != null && chat.session == null -> ProjectIntro(chat)
                else -> Starters {
                    chat.draft = if (chat.draft.isBlank()) it else chat.draft + "\n" + it
                    input.requestFocus()
                }
            }
        }
    }
}

@Composable
private fun History(chat: Chat, select: (Tenant) -> Unit, logout: () -> Unit,
                    active: Boolean, close: () -> Unit) {
    var search by remember { mutableStateOf("") }
    var tenants by remember { mutableStateOf(false) }
    var archived by remember { mutableStateOf(false) }
    val archive = chat.archive
    val focus = LocalFocusManager.current
    val leaveArchive = { focus.clearFocus(); archived = false; search = "" }
    BackHandler(enabled = active && archived, onBack = leaveArchive)
    var pending by remember { mutableStateOf<(() -> Unit)?>(null) }
    // Leaving for another conversation ends the running reply, so ask first.
    val leave = { move: () -> Unit -> if (chat.turn is Turn.Streaming) pending = move else move() }
    pending?.let { move ->
        AlertDialog(onDismissRequest = { pending = null },
            title = { Text("生成を停止して移動しますか？") },
            confirmButton = { TextButton(onClick = { pending = null; chat.stop(); move() }) { Text("停止して移動") } },
            dismissButton = { TextButton(onClick = { pending = null }) { Text("キャンセル") } })
    }

    Column(Modifier.padding(horizontal = 16.dp)) {
        Row(Modifier.padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            if (archived) {
                IconButton(onClick = leaveArchive) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "チャット一覧に戻る") }
            } else Brand(32.dp)
            Text(if (archived) "アーカイブ済み" else "チャット一覧", Modifier.weight(1f).padding(start = 12.dp),
                fontSize = 19.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Bold)
            IconButton(onClick = chat::refreshSessions) { Icon(Icons.Default.Refresh, "履歴を更新") }
        }
        SearchField(search, if (archived) "アーカイブを検索" else "チャットを検索") { search = it }
        if (archived) {
            Text("この端末でアーカイブしたチャットです。", Modifier.padding(horizontal = 12.dp, vertical = 16.dp),
                style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
        } else {
            ProjectMenu(chat, search, close)
            Spacer(Modifier.height(8.dp))
            NavigationDrawerItem(
                shape = RoundedCornerShape(16.dp), label = { Text("新規チャット") },
                selected = chat.session == null && chat.currentProject == null,
                icon = { Icon(Icons.Default.Add, null) }, onClick = { leave { chat.open(null); close() } }
            )
            if (archive.ids.isNotEmpty()) NavigationDrawerItem(
                shape = RoundedCornerShape(16.dp), label = { Text("アーカイブ済み") }, selected = false,
                icon = { Glyph(R.drawable.ic_archive) }, onClick = { focus.clearFocus(); search = ""; archived = true }
            )
        }
        archive.error?.let { Text(it, Modifier.padding(12.dp), color = colors.error) }
        chat.listError?.let { Text(it, Modifier.padding(12.dp), color = colors.error) }
        val source = if (archived) chat.archivedSessions else chat.visibleSessions
        val results = source.filter { session ->
            session.name.contains(search.trim(), true) || chat.book.projects.any {
                it.id == session.projectId && it.name.contains(search.trim(), true)
            }
        }
        val more = chat.hasOlderSessions && (!archived || source.size < archive.ids.size)
        key(archived) {
            LazyColumn(Modifier.weight(1f)) {
                if (results.isEmpty() && !chat.loadingSessions && !more && (search.isNotBlank() || archived)) item {
                    Text(if (search.isNotBlank()) "一致するチャットはありません" else "アーカイブしたチャットはありません",
                        Modifier.padding(12.dp), color = colors.onSurfaceVariant)
                }
                items(results, key = { it.id }) { session ->
                    NavigationDrawerItem(
                        shape = RoundedCornerShape(16.dp), icon = { Glyph(R.drawable.ic_new_message, size = 18.dp) },
                        label = { Text(session.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                        selected = chat.session?.id == session.id,
                        badge = { ArchiveAction(chat, session, archived) },
                        onClick = {
                            if (chat.session?.id == session.id) close() else leave { chat.open(session); close() }
                        }
                    )
                }
                if (chat.loadingSessions) item {
                    Box(Modifier.fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator(Modifier.size(24.dp))
                    }
                } else if (more) item {
                    TextButton(onClick = chat::loadOlderSessions, modifier = Modifier.fillMaxWidth()) { Text("さらに前のチャットを読み込む") }
                }
            }
        }
        HorizontalDivider(color = colors.outlineVariant)
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) {
                TextButton(onClick = { tenants = true }, enabled = chat.login.tenants.size > 1,
                    colors = ButtonDefaults.textButtonColors(disabledContentColor = colors.onSurface)) {
                    Icon(Icons.Default.AccountCircle, null)
                    Text(chat.login.selected.name, Modifier.weight(1f, fill = false).padding(start = 8.dp),
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (chat.login.tenants.size > 1) Icon(Icons.Default.ArrowDropDown, "会社を切り替える")
                }
                DropdownMenu(expanded = tenants, onDismissRequest = { tenants = false }) {
                    chat.login.tenants.forEach { tenant ->
                        DropdownMenuItem(text = { Text(tenant.name) }, onClick = {
                            tenants = false
                            select(tenant)
                        })
                    }
                }
            }
            TextButton(onClick = logout) { Text(if (chat.isDemo) "デモを終了" else "ログアウト") }
        }
    }
}

@Composable
internal fun ArchiveAction(chat: Chat, session: Session, archived: Boolean) {
    val focus = LocalFocusManager.current
    val enabled = chat.archive.ready && !chat.archive.saving &&
        !(chat.turn is Turn.Streaming && chat.session?.id == session.id)
    IconButton(enabled = enabled, onClick = { focus.clearFocus(); chat.setArchived(session, !archived) }) {
        Glyph(if (archived) R.drawable.ic_unarchive else R.drawable.ic_archive,
            if (archived) "履歴に戻す" else "アーカイブ", 20.dp,
            tint = colors.onSurfaceVariant.copy(alpha = if (enabled) .8f else .38f))
    }
}

@Composable
private fun Starters(insert: (String) -> Unit) {
    BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        val compact = maxHeight < 460.dp || WindowInsets.ime.getBottom(LocalDensity.current) > 0
        val spacious = !compact && maxWidth >= 450.dp && maxHeight >= 580.dp
        Column(Modifier.verticalScroll(rememberScrollState()).padding(vertical = 12.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            if (!compact) {
                Brand(if (spacious) 82.dp else 64.dp)
                Text("何をお手伝いしましょうか？", Modifier.padding(top = 18.dp, bottom = 32.dp),
                    fontWeight = FontWeight.Bold, fontSize = if (spacious) 24.sp else 21.sp,
                    lineHeight = 32.sp, textAlign = TextAlign.Center)
            }
            Surface(Modifier.widthIn(max = 472.dp).padding(horizontal = 22.dp),
                shape = RoundedCornerShape(24.dp), color = colors.surface,
                shadowElevation = 1.dp, border = BorderStroke(1.dp, colors.outlineVariant)) {
                Column {
                    Starter(spacious, R.drawable.ic_mail, colors.primary, "メールを書く") {
                        insert("打ち合わせのお礼メールを、簡潔で丁寧な文面で書いてください。")
                    }
                    HorizontalDivider(Modifier.padding(start = 68.dp), color = colors.outlineVariant)
                    Starter(spacious, R.drawable.ic_idea, if (isSystemInDarkTheme()) Color(0xFFFFC76A) else Color(0xFFAF6400),
                        "アイデアを出す") { insert("週末の朝を楽しむアイデアを提案してください。") }
                    HorizontalDivider(Modifier.padding(start = 68.dp), color = colors.outlineVariant)
                    Starter(spacious, R.drawable.ic_summary, if (isSystemInDarkTheme()) Color(0xFF61DACB) else Color(0xFF008378),
                        "文章を要約する") { insert("次の文章の要点を3つにまとめてください。\n\n") }
                }
            }
        }
    }
}

@Composable
private fun Starter(spacious: Boolean, icon: Int, color: Color, title: String, click: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = click)
        .padding(horizontal = 16.dp, vertical = if (spacious) 17.dp else 14.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Emblem(icon, color, if (spacious) 42.dp else 36.dp)
        Text(title, Modifier.weight(1f).padding(horizontal = 14.dp), fontWeight = FontWeight.Medium,
            fontSize = if (spacious) 18.sp else 16.sp)
        Glyph(R.drawable.ic_insert, size = 17.dp, tint = colors.onSurfaceVariant)
    }
}

@Composable
private fun Transcript(chat: Chat) {
    val scroll = rememberScrollState()
    var follow by remember { mutableStateOf(true) }
    LaunchedEffect(scroll) {
        snapshotFlow { scroll.isScrollInProgress to scroll.canScrollForward }.collect { (moving, below) ->
            if (moving || !below) follow = !below
        }
    }
    LaunchedEffect(scroll.maxValue, follow) {
        if (follow) scroll.scrollTo(scroll.maxValue)
    }
    Box(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(20.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
            val apps = rememberMcpApps(chat::operateApp, chat::expire) {
                chat.draft = if (chat.draft.isBlank()) it else chat.draft + "\n" + it
            }
            val newestApp = chat.messages.lastOrNull { it.apps.isNotEmpty() }?.apps?.last()
            chat.messages.forEachIndexed { index, message ->
                if (message.raw.isNotEmpty()) MessageText(remember(message.raw) { message.text }, message.user)
                message.apps.forEach { view -> key(view.id) { McpAppPanel(apps, view, view == newestApp) } }
                if (!message.user && index == chat.messages.lastIndex && chat.turn == Turn.Ready) {
                    message.options.forEach { option ->
                        OutlinedButton(onClick = { chat.draft = option }, enabled = chat.draft.isBlank()) { Text(option) }
                    }
                }
            }
            when (val turn = chat.turn) {
                is Turn.Streaming -> if (turn.status.isNotEmpty()) {
                    Text(turn.status, color = colors.primary)
                }
                is Turn.Interrupted -> {
                    Text(turn.detail, color = colors.onSurfaceVariant)
                    if (chat.draft.isBlank()) {
                        TextButton(onClick = {
                            chat.draft = turn.request
                            chat.restoreAttachments(turn.files)
                        }) { Text("入力欄に戻す") }
                    }
                }
                else -> Unit
            }
        }
        val far by remember(scroll) { derivedStateOf { isFar(scroll.maxValue - scroll.value, scroll.viewportSize) } }
        if (!follow && far) LatestButton(Modifier.align(Alignment.BottomCenter)) { follow = true }
    }
}

@Composable
private fun Composer(chat: Chat, input: FocusRequester) {
    val streaming = chat.turn is Turn.Streaming
    val focus = LocalFocusManager.current
    val context = LocalContext.current
    var picker by remember { mutableStateOf(false) }
    var attachMenu by remember { mutableStateOf(false) }
    val model = chat.model
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(4)) { uris ->
        chat.attach(context, uris)
    }
    val files = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        chat.attach(context, uris)
    }
    Column(Modifier.widthIn(max = 760.dp).padding(horizontal = 16.dp, vertical = 4.dp)) {
        chat.modelError?.let {
            TextButton(onClick = chat::refreshModels) { Text("$it 再試行", color = colors.error) }
        }
        if (chat.attachments.isNotEmpty() || chat.attachmentError != null) {
            Column(Modifier.padding(bottom = 6.dp)) {
                if (chat.attachments.isNotEmpty()) {
                    Row(Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        chat.attachments.forEach { file ->
                            Surface(shape = RoundedCornerShape(16.dp), color = colors.surfaceContainer,
                                border = BorderStroke(1.dp, colors.outlineVariant)) {
                                Row(Modifier.heightIn(min = 36.dp).padding(start = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically) {
                                    Glyph(R.drawable.ic_file, size = 16.dp, tint = colors.onSurfaceVariant)
                                    Text(file.filename, Modifier.padding(horizontal = 6.dp).widthIn(max = 160.dp),
                                        maxLines = 1, overflow = TextOverflow.Ellipsis, fontSize = 13.sp)
                                    IconButton(onClick = { chat.removeAttachment(file.id) },
                                        modifier = Modifier.size(36.dp)) {
                                        Icon(Icons.Default.Close, "${file.filename}を削除", Modifier.size(16.dp))
                                    }
                                }
                            }
                        }
                    }
                }
                chat.attachmentError?.let { Text(it, color = colors.error, fontSize = 12.sp) }
            }
        }
        MessageBar(chat, chat.draft, { chat.draft = it }, "メッセージを入力",
            actionLabel = if (streaming) "生成を停止" else "送信",
            enabled = streaming || (model != null && (chat.draft.isNotBlank() || chat.attachments.isNotEmpty())),
            action = {
                if (streaming) chat.stop() else {
                    focus.clearFocus()
                    chat.send()
                }
            },
            dictate = { text ->
                chat.draft = if (chat.draft.isBlank()) text else chat.draft + "\n" + text
                input.requestFocus()
            },
            stop = streaming, voiceEnabled = !streaming, request = input, controlsOnFocus = true,
            leading = {
                Box {
                    IconButton(onClick = { attachMenu = true }, enabled = !streaming) {
                        Icon(Icons.Default.Add, "写真やファイルを添付")
                    }
                    DropdownMenu(expanded = attachMenu, onDismissRequest = { attachMenu = false }) {
                        DropdownMenuItem(text = { Text("写真を選ぶ") }, onClick = {
                            attachMenu = false
                            photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                        })
                        DropdownMenuItem(text = { Text("ファイルを選ぶ") }, onClick = {
                            attachMenu = false
                            files.launch(arrayOf("*/*"))
                        })
                    }
                }
            }
        ) {
            Box(Modifier.weight(1f)) {
                TextButton(onClick = { picker = true }, enabled = model != null && !streaming,
                    contentPadding = PaddingValues(horizontal = 12.dp),
                    colors = ButtonDefaults.textButtonColors(contentColor = colors.onSurface,
                        containerColor = colors.surfaceContainer,
                        disabledContentColor = colors.onSurfaceVariant)) {
                    Text(model?.name ?: "モデルを取得中…", fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false))
                    Icon(Icons.Default.ArrowDropDown, "モデルを選択")
                }
                if (picker) ChatModels(chat) { picker = false }
            }
            if (model?.supportsEffort == true) Effort(chat, streaming)
        }
    }
}

@Composable
private fun Effort(chat: Chat, streaming: Boolean) {
    var open by remember { mutableStateOf(false) }
    val labels = mapOf(null to "標準", "low" to "低", "medium" to "中", "high" to "高")
    Box {
        TextButton(onClick = { open = true }, enabled = !streaming) {
            Text("思考 " + labels[chat.effort])
            Icon(Icons.Default.ArrowDropDown, "思考量を選択")
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            labels.forEach { (value, title) ->
                DropdownMenuItem(text = { Text(title) }, onClick = { chat.effort = value; open = false })
            }
        }
    }
}
