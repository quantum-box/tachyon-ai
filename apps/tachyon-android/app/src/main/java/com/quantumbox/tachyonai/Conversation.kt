package com.quantumbox.tachyonai

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import kotlinx.coroutines.CancellationException
import androidx.compose.ui.*
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.*
import androidx.compose.ui.unit.*
import kotlinx.coroutines.launch

private val colors @Composable get() = MaterialTheme.colorScheme

private enum class Destination { Chat, Bot, Mac }

@Composable
fun Conversation(chat: Chat, select: (Tenant) -> Unit, logout: () -> Unit) {
    var destination by rememberSaveable { mutableStateOf(Destination.Chat) }
    val back = { destination = Destination.Chat }
    when (destination) {
        Destination.Bot -> return BotScreen(chat, back)
        Destination.Mac -> return MacScreen(chat, back)
        Destination.Chat -> Unit
    }
    val drawer = rememberDrawerState(DrawerValue.Closed)
    var remote by remember { mutableStateOf(chat.isDemo) }
    LaunchedEffect(drawer.isOpen) {
        if (drawer.isOpen && !chat.isDemo) {
            remote = try {
                val data = requireNotNull(chat.tenantApi).request("v1/ai/remote-hosts")
                data.opt("enabled") == true || data.objects("hosts").any { it.objects("clients").isNotEmpty() }
            } catch (e: CancellationException) {
                throw e
            } catch (_: AuthExpired) {
                chat.expire()
                false
            } catch (_: Exception) {
                false
            }
        }
    }
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val input = remember { FocusRequester() }
    val streaming = chat.turn is Turn.Streaming
    ModalNavigationDrawer(
        drawerState = drawer, gesturesEnabled = !streaming,
        drawerContent = {
            ModalDrawerSheet(drawerState = drawer, drawerContainerColor = colors.surface) {
                History(chat, select, logout, remote, { destination = it }) { scope.launch { drawer.close() } }
            }
        }
    ) {
        Column(
            Modifier.fillMaxSize().background(colors.background).safeDrawingPadding().imePadding(),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = {
                    focus.clearFocus()
                    scope.launch { drawer.open() }
                }, enabled = !streaming) { Glyph(R.drawable.ic_history, "チャット履歴", 24.dp) }
                Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(chat.session?.name ?: "Tachyon AI", fontSize = 19.sp, fontWeight = FontWeight.Bold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(chat.login.selected.name, color = colors.onSurfaceVariant, fontSize = 13.sp,
                        lineHeight = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                IconButton(onClick = { chat.open(null) }, enabled = !streaming) {
                    Glyph(R.drawable.ic_chat, "新規チャット", 23.dp)
                }
            }
            Box(Modifier.weight(1f).widthIn(max = 760.dp).fillMaxWidth(), contentAlignment = Alignment.Center) {
                when (val turn = chat.turn) {
                    Turn.Loading -> CircularProgressIndicator()
                    is Turn.LoadError -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(turn.detail, Modifier.padding(20.dp), color = colors.error)
                        OutlinedButton(onClick = { chat.open(chat.session) }) { Text("もう一度読み込む") }
                    }
                    else -> if (chat.messages.isEmpty()) {
                        Starters {
                            chat.draft = if (chat.draft.isBlank()) it else chat.draft + "\n" + it
                            input.requestFocus()
                        }
                    } else {
                        key(chat.messages.first()) { Transcript(chat) }
                    }
                }
            }
            if (chat.turn !is Turn.LoadError && chat.turn !is Turn.Loading) Composer(chat, input)
        }
    }
}

@Composable
private fun History(chat: Chat, select: (Tenant) -> Unit, logout: () -> Unit,
                    remote: Boolean, navigate: (Destination) -> Unit, close: () -> Unit) {
    var search by remember { mutableStateOf("") }
    var tenants by remember { mutableStateOf(false) }
    Column(Modifier.padding(horizontal = 16.dp)) {
        Row(Modifier.padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Brand(32.dp)
            Text("チャット履歴", Modifier.weight(1f).padding(start = 12.dp), fontSize = 19.sp, fontWeight = FontWeight.Bold)
            IconButton(onClick = chat::refreshSessions) { Icon(Icons.Default.Refresh, "履歴を更新") }
        }
        Row(Modifier.fillMaxWidth().padding(bottom = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            FilledTonalButton(onClick = { navigate(Destination.Bot) }, modifier = Modifier.weight(1f).heightIn(min = 54.dp), shape = RoundedCornerShape(16.dp)) {
                Glyph(R.drawable.ic_bot, size = 20.dp)
                Text("Bot", Modifier.padding(start = 8.dp))
            }
            if (remote) {
                FilledTonalButton(onClick = { navigate(Destination.Mac) }, modifier = Modifier.weight(1f).heightIn(min = 54.dp), shape = RoundedCornerShape(16.dp)) {
                    Glyph(R.drawable.ic_mac, size = 20.dp)
                    Text("Mac", Modifier.padding(start = 8.dp))
                }
            }
        }
        SearchField(search, "チャットを検索") { search = it }
        Spacer(Modifier.height(14.dp))
        NavigationDrawerItem(
            shape = RoundedCornerShape(16.dp), label = { Text("新規チャット") }, selected = chat.session == null,
            icon = { Icon(Icons.Default.Add, null) }, onClick = { chat.open(null); close() }
        )
        if (chat.listError != null) Text(chat.listError.orEmpty(), Modifier.padding(12.dp), color = colors.error)
        LazyColumn(Modifier.weight(1f)) {
            val results = chat.sessions.filter { it.name.contains(search.trim(), ignoreCase = true) }
            if (results.isEmpty() && search.isNotBlank()) item {
                Text("一致するチャットはありません", Modifier.padding(12.dp), color = colors.onSurfaceVariant)
            }
            items(results, key = { it.id }) { session ->
                NavigationDrawerItem(
                    shape = RoundedCornerShape(16.dp), icon = { Glyph(R.drawable.ic_new_message, size = 18.dp) },
                    label = { Text(session.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    selected = chat.session?.id == session.id,
                    onClick = { chat.open(session); close() }
                )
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
private fun Starters(insert: (String) -> Unit) {
    BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        val compact = maxHeight < 460.dp || WindowInsets.ime.getBottom(LocalDensity.current) > 0
        val spacious = !compact && maxWidth >= 450.dp && maxHeight >= 580.dp
        Column(Modifier.verticalScroll(rememberScrollState()).padding(vertical = 12.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            if (!compact) {
                ChatMark(spacious)
                Text("何から始めますか？", fontWeight = FontWeight.Bold, fontSize = if (spacious) 31.sp else 26.sp,
                    lineHeight = 40.sp, textAlign = TextAlign.Center)
                Text("マイクをタップして音声でも入力できます",
                    Modifier.padding(top = 8.dp, bottom = if (spacious) 36.dp else 26.dp),
                    color = colors.onSurfaceVariant, fontSize = if (spacious) 16.sp else 14.sp, textAlign = TextAlign.Center)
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
            chat.messages.forEachIndexed { index, message ->
                Message(remember(message.raw) { message.text }, message.user, "Tachyon AI")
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
                        TextButton(onClick = { chat.draft = turn.request }) { Text("入力欄に戻す") }
                    }
                }
                else -> Unit
            }
        }
        if (!follow) {
            FilledTonalButton(onClick = { follow = true }, modifier = Modifier.align(Alignment.BottomCenter)) {
                Text("最新へ")
            }
        }
    }
}

@Composable
private fun Composer(chat: Chat, input: FocusRequester) {
    val streaming = chat.turn is Turn.Streaming
    val focus = LocalFocusManager.current
    var picker by remember { mutableStateOf(false) }
    val model = chat.model
    Column(Modifier.widthIn(max = 760.dp).padding(horizontal = 14.dp, vertical = 10.dp)) {
        chat.modelError?.let {
            TextButton(onClick = chat::refreshModels) { Text("$it 再試行", color = colors.error) }
        }
        MessageBar(chat, chat.draft, { chat.draft = it }, "メッセージを入力",
            actionLabel = if (streaming) "生成を停止" else "送信",
            enabled = streaming || (model != null && chat.draft.isNotBlank()),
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
            stop = streaming, voiceEnabled = !streaming, request = input
        ) {
            Box(Modifier.weight(1f)) {
                TextButton(onClick = { picker = true }, enabled = model != null && !streaming && !chat.isDemo,
                    contentPadding = PaddingValues(horizontal = 12.dp),
                    colors = ButtonDefaults.textButtonColors(contentColor = colors.onSurface,
                        containerColor = colors.surfaceContainer,
                        disabledContentColor = colors.onSurfaceVariant)) {
                    Text(model?.name ?: "モデルを取得中…", fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false))
                    if (!chat.isDemo) Icon(Icons.Default.ArrowDropDown, "モデルを選択")
                }
                DropdownMenu(expanded = picker, onDismissRequest = { picker = false },
                    modifier = Modifier.heightIn(max = 360.dp)) {
                    chat.models.forEach { item ->
                        DropdownMenuItem(text = { Text(item.name) }, onClick = { chat.choose(item); picker = false },
                            trailingIcon = { if (item == model) Icon(Icons.Default.Check, "選択中") })
                    }
                }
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
