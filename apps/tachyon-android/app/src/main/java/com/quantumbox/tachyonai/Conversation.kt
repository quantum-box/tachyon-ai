package com.quantumbox.tachyonai

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import kotlinx.coroutines.CancellationException
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.SolidColor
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
            ModalDrawerSheet(drawerState = drawer) {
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
                }, enabled = !streaming) { Icon(Icons.Default.Menu, "チャット履歴") }
                Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(chat.session?.name ?: "Tachyon AI", fontWeight = FontWeight.SemiBold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(chat.login.selected.name, color = colors.onSurfaceVariant, fontSize = 12.sp,
                        lineHeight = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                IconButton(onClick = { chat.open(null) }, enabled = !streaming) {
                    Icon(Icons.Default.Add, "新規チャット")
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
            Brand(36.dp)
            Text("チャット履歴", Modifier.weight(1f).padding(start = 12.dp), fontWeight = FontWeight.Bold)
            IconButton(onClick = chat::refreshSessions) { Icon(Icons.Default.Refresh, "履歴を更新") }
        }
        Row(Modifier.fillMaxWidth().padding(bottom = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            FilledTonalButton(onClick = { navigate(Destination.Bot) }, modifier = Modifier.weight(1f)) {
                Text("Bot")
            }
            if (remote) {
                FilledTonalButton(onClick = { navigate(Destination.Mac) }, modifier = Modifier.weight(1f)) {
                    Text("Mac")
                }
            }
        }
        OutlinedTextField(value = search, onValueChange = { search = it }, singleLine = true,
            leadingIcon = { Icon(Icons.Default.Search, null) }, placeholder = { Text("チャットを検索") },
            shape = CircleShape, modifier = Modifier.fillMaxWidth())
        Spacer(Modifier.height(14.dp))
        NavigationDrawerItem(
            label = { Text("新規チャット") }, selected = chat.session == null,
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
                    label = { Text(session.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    selected = chat.session?.id == session.id,
                    onClick = { chat.open(session); close() }
                )
            }
        }
        HorizontalDivider()
        Box {
            TextButton(onClick = { tenants = true }, enabled = chat.login.tenants.size > 1) {
                Icon(Icons.Default.AccountCircle, null)
                Text(chat.login.selected.name, Modifier.padding(start = 8.dp), maxLines = 1)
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

@Composable
private fun Starters(insert: (String) -> Unit) {
    Column(
        Modifier.widthIn(max = 440.dp).verticalScroll(rememberScrollState()).padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Brand(64.dp)
        Spacer(Modifier.height(20.dp))
        Text("何をお手伝いしましょうか？", fontWeight = FontWeight.SemiBold,
            fontSize = 22.sp, lineHeight = 32.sp, textAlign = TextAlign.Center)
        Spacer(Modifier.height(28.dp))
        listOf(
            Triple(Icons.Default.Email, "メールを書く", "打ち合わせのお礼メールを、簡潔で丁寧な文面で書いてください。"),
            Triple(Icons.Default.Star, "アイデアを出す", "週末の朝を楽しむアイデアを提案してください。"),
            Triple(Icons.AutoMirrored.Filled.List, "文章を要約する", "次の文章の要点を3つにまとめてください。\n\n")
        ).forEach { (icon, title, prompt) ->
            Surface(onClick = { insert(prompt) }, shape = RoundedCornerShape(18.dp), color = colors.surface,
                border = BorderStroke(1.dp, colors.outlineVariant)) {
                Row(Modifier.fillMaxWidth().padding(17.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(icon, null, Modifier.size(20.dp), tint = colors.primary)
                    Text(title, Modifier.weight(1f).padding(start = 14.dp), fontSize = 15.sp)
                    Icon(Icons.Default.Add, null, Modifier.size(18.dp), tint = colors.onSurfaceVariant)
                }
            }
            Spacer(Modifier.height(10.dp))
        }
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
                if (message.user) {
                    Surface(Modifier.align(Alignment.End).fillMaxWidth(.87f).wrapContentWidth(Alignment.End),
                        shape = RoundedCornerShape(20.dp, 20.dp, 4.dp, 20.dp),
                        color = colors.primaryContainer, contentColor = colors.onPrimaryContainer) {
                        SelectionContainer { Text(message.text, Modifier.padding(14.dp), lineHeight = 25.sp) }
                    }
                } else {
                    Column {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Brand(24.dp)
                            Text("Tachyon AI", Modifier.padding(start = 8.dp), fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                        }
                        val text = remember(message.raw) { message.text }
                        SelectionContainer { Text(text, Modifier.padding(top = 10.dp), lineHeight = 26.sp) }
                        if (index == chat.messages.lastIndex && chat.turn == Turn.Ready) {
                            message.options.forEach { option ->
                                OutlinedButton(onClick = { chat.draft = option }, enabled = chat.draft.isBlank()) { Text(option) }
                            }
                        }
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
        Surface(shape = RoundedCornerShape(28.dp), color = colors.surface,
            border = BorderStroke(1.dp, colors.outlineVariant)) {
            Column(Modifier.padding(10.dp)) {
                BasicTextField(
                    value = chat.draft, onValueChange = { chat.draft = it },
                    modifier = Modifier.fillMaxWidth().focusRequester(input).padding(10.dp),
                    textStyle = MaterialTheme.typography.bodyLarge.copy(color = colors.onSurface),
                    maxLines = 6, cursorBrush = SolidColor(colors.primary),
                    decorationBox = { field ->
                        if (chat.draft.isEmpty()) Text("メッセージを入力", color = colors.onSurfaceVariant)
                        field()
                    }
                )
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.weight(1f)) {
                        TextButton(onClick = { picker = true }, enabled = model != null && !streaming && !chat.isDemo) {
                            Text(model?.name ?: "モデルを取得中…", maxLines = 1, overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f, fill = false))
                            if (!chat.isDemo) Icon(Icons.Default.ArrowDropDown, "モデルを選択")
                        }
                        DropdownMenu(expanded = picker, onDismissRequest = { picker = false },
                            modifier = Modifier.heightIn(max = 360.dp)) {
                            chat.models.forEach { item ->
                                DropdownMenuItem(text = { Text(item.name) }, onClick = { chat.choose(item); picker = false })
                            }
                        }
                    }
                    if (model?.supportsEffort == true) Effort(chat, streaming)
                    key(chat.session?.id) {
                        VoiceButton(chat, !streaming) { text ->
                            chat.draft = if (chat.draft.isBlank()) text else chat.draft + "\n" + text
                            input.requestFocus()
                        }
                    }
                    FilledIconButton(
                        onClick = {
                            if (streaming) chat.stop() else {
                                focus.clearFocus()
                                chat.send()
                            }
                        }, enabled = streaming || (model != null && chat.draft.isNotBlank())
                    ) {
                        if (streaming) Icon(Icons.Default.Close, "生成を停止") else Icon(Icons.AutoMirrored.Filled.Send, "送信")
                    }
                }
            }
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
