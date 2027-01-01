package com.quantumbox.tachyonai

import android.app.Activity
import android.app.KeyguardManager
import android.content.Intent
import android.os.Build
import android.os.SystemClock
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.ui.text.input.PasswordVisualTransformation
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.biometric.BiometricManager.Authenticators.*
import androidx.biometric.BiometricPrompt
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.Color
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.*
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.delay
import org.json.JSONObject

private class MacAccess(private val activity: FragmentActivity, private val demo: Boolean) {
    var open by mutableStateOf(false)
        private set
    var problem by mutableStateOf<String?>(null)
    private var until = 0L
    private var pending: (() -> Unit)? = null
    private var prompt: BiometricPrompt? = null

    fun lock() {
        pending = null
        prompt?.cancelAuthentication()
        prompt = null
        open = false
        until = 0L
    }

    var awaitingCredential = false
        private set
    lateinit var launchCredential: (Intent) -> Unit

    fun finish(success: Boolean) {
        awaitingCredential = false
        val run = pending ?: return
        pending = null
        if (!success) {
            problem = "画面ロックを設定し、端末の本人確認を完了してください。"
            return
        }
        if (!activity.lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) return
        until = SystemClock.elapsedRealtime() + 300_000
        open = true
        run()
    }

    fun verify(fresh: Boolean = false, action: () -> Unit) {
        if (pending != null) return
        if (demo || (!fresh && SystemClock.elapsedRealtime() < until)) {
            open = true
            action()
            return
        }
        pending = action
        problem = null
        val title = "この端末から Mac を操作する"
        if (Build.VERSION.SDK_INT < 30) {
            val lock = activity.getSystemService(KeyguardManager::class.java)
            val intent = lock.createConfirmDeviceCredentialIntent(title, null) ?: return finish(false)
            awaitingCredential = true
            launchCredential(intent)
            return
        }
        val callback = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationError(code: Int, message: CharSequence) = finish(false)
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = finish(true)
        }
        val info = BiometricPrompt.PromptInfo.Builder().setTitle(title)
            .setAllowedAuthenticators(BIOMETRIC_STRONG or DEVICE_CREDENTIAL).build()
        prompt = BiometricPrompt(activity, activity.mainExecutor, callback).also { it.authenticate(info) }
    }
}

@Composable
internal fun MacScreen(chat: Chat, back: () -> Unit) {
    val activity = LocalActivity.current as FragmentActivity
    val scope = rememberCoroutineScope()
    val access = remember { MacAccess(activity, chat.isDemo) }
    val mac = remember {
        val registry = if (chat.isDemo) requireNotNull(demoMacs())
            else MacRegistry(activity.applicationContext, requireNotNull(chat.tenantApi))
        MacController(registry, scope, chat::expire)
    }
    val credential = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        access.finish(it.resultCode == Activity.RESULT_OK)
    }
    SideEffect { access.launchCredential = { credential.launch(it) } }
    val scan = rememberLauncherForActivityResult(ScanContract()) { result ->
        val text = result.contents
        if (text != null) access.verify { mac.pair(text) }
        else if (!access.open) access.verify { mac.refresh() }
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP && !access.awaitingCredential) {
                access.lock()
                mac.close()
            }
        }
        lifecycle.addObserver(observer)
        if (!chat.isDemo) activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        onDispose {
            lifecycle.removeObserver(observer)
            access.lock()
            mac.close()
            if (!chat.isDemo) activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }
    LaunchedEffect(Unit) { access.verify { mac.enter() } }
    val exit = {
        when {
            mac.session != null && !mac.busy -> mac.leave()
            mac.creating && mac.online -> if (!mac.busy) { mac.models = null; mac.creating = false }
            mac.active != null -> { mac.close(); mac.refresh() }
            else -> back()
        }
    }
    BackHandler { exit() }
    val opened = mac.session
    Column(Modifier.fillMaxSize().safeDrawingPadding().imePadding()
        .wrapContentWidth().widthIn(max = 760.dp).fillMaxWidth().padding(horizontal = 16.dp)) {
        if (opened == null && !(mac.creating && mac.online)) {
            Row(Modifier.padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = exit) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "戻る") }
                Column(Modifier.weight(1f)) {
                    Text(visible(mac.active?.name ?: "Mac"), fontWeight = FontWeight.Bold, fontSize = 18.sp,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    val detail = listOfNotNull(if (chat.isDemo) "オフラインデモ" else null, mac.power?.description)
                    if (detail.isNotEmpty()) Text(detail.joinToString("  ·  "), style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                if (access.open && (mac.active == null || mac.online || mac.problem != null)) IconButton(onClick = {
                    if (mac.online) mac.refreshSessions() else mac.active?.let(mac::connect) ?: mac.refresh()
                }, enabled = !mac.busy) { Icon(Icons.Default.Refresh, "Mac を更新") }
            }
        }
        if (mac.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        (access.problem ?: mac.problem)?.let {
            Text(it, Modifier.padding(vertical = 8.dp), color = MaterialTheme.colorScheme.error)
        }
        when {
            !access.open -> Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                Emblem(R.drawable.ic_mac, size = 72.dp)
                Text("Mac に接続", Modifier.padding(vertical = 20.dp), fontSize = 22.sp, fontWeight = FontWeight.Bold)
                Button(onClick = { access.verify { mac.enter() } }) {
                    Icon(Icons.Default.Lock, null, Modifier.size(18.dp))
                    Text("本人確認をする", Modifier.padding(start = 8.dp))
                }
            }
            mac.active == null && mac.busy && mac.hosts == null && mac.digits == null -> Unit
            mac.active == null -> Registration(mac, access, chat.isDemo) {
                scan.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                    .setPrompt("Mac の QR コードを読み取る").setOrientationLocked(false).setBeepEnabled(false))
            }
            !mac.online -> Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                Emblem(R.drawable.ic_mac, size = 64.dp)
                Spacer(Modifier.height(18.dp))
                if (mac.problem == null) {
                    Text("Mac に接続中…", style = MaterialTheme.typography.titleMedium)
                    LinearProgressIndicator(Modifier.width(168.dp).padding(top = 16.dp))
                } else {
                    Button(onClick = { mac.active?.let(mac::connect) }) { Text("再接続") }
                }
                TextButton(onClick = exit, modifier = Modifier.padding(top = 8.dp)) { Text("Mac 一覧に戻る") }
            }
            opened == null && mac.creating -> NewMacChat(chat, mac, access, exit)
            opened == null -> Sessions(mac)
            else -> key(opened) { MacChat(chat, mac, opened, access, exit) }
        }
    }
}

@Composable
private fun Registration(mac: MacController, access: MacAccess, demo: Boolean, scan: () -> Unit) {
    var manual by remember { mutableStateOf(false) }
    var removing by remember { mutableStateOf<MacHost?>(null) }
    val digits = mac.digits
    if (digits != null) {
        Text("Mac と同じ番号であることを確認し、Mac 側で登録を許可してください。")
        Text(digits, Modifier.padding(vertical = 20.dp), fontFamily = FontFamily.Monospace,
            style = MaterialTheme.typography.displayMedium)
        TextButton(onClick = { mac.close(); mac.refresh() }) { Text("キャンセル") }
        return
    }
    LazyColumn(verticalArrangement = Arrangement.spacedBy(12.dp), contentPadding = PaddingValues(vertical = 16.dp)) {
        if (!demo && mac.hosts != null && !mac.enabled) item {
            Text("現在はこの端末の登録解除のみ行えます。")
        }
        items(mac.hosts.orEmpty()) { host ->
            Surface(shape = RoundedCornerShape(22.dp), border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
                Column(Modifier.fillMaxWidth().padding(18.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                        Emblem(R.drawable.ic_mac, size = 52.dp)
                        Column(Modifier.weight(1f)) {
                            Text(visible(host.name), fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
                            Text(if (host.paired) "この端末は登録済みです" else "この端末は未登録です",
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.bodyMedium)
                        }
                    }
                    if (host.paired) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (mac.enabled) Button(onClick = { mac.connect(host) }, enabled = !mac.busy,
                            modifier = Modifier.weight(1f).heightIn(min = 50.dp), shape = RoundedCornerShape(16.dp)) {
                            Text("接続")
                        }
                        if (!demo) TextButton(onClick = { removing = host }, enabled = !mac.busy,
                            colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.onSurfaceVariant)) {
                            Text("登録解除")
                        }
                    }
                }
            }
        }
        if (!demo && mac.enabled) item {
            Column(Modifier.padding(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("Mac を登録", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                Text("Mac のターミナルで次のコマンドを実行し、表示された QR コードを読み取ってください。",
                    color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(14.dp),
                    color = MaterialTheme.colorScheme.surfaceContainer) {
                    SelectionContainer {
                        Text("pi-remote pair", Modifier.padding(16.dp), fontFamily = FontFamily.Monospace)
                    }
                }
                FilledTonalButton(enabled = !mac.busy, onClick = scan,
                    modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp), shape = RoundedCornerShape(16.dp)) {
                    Text("QR コードで登録")
                }
                TextButton(enabled = !mac.busy, onClick = { manual = true }, modifier = Modifier.align(Alignment.CenterHorizontally)) {
                    Text("登録用リンクを入力")
                }
            }
        }
    }
    if (manual) {
        var link by remember { mutableStateOf("") }
        AlertDialog(onDismissRequest = { manual = false }, title = { Text("登録用リンク") },
            text = {
                Column {
                    Text("自分の Mac に表示されたリンクだけを入力してください。")
                    OutlinedTextField(link, { link = it.take(514) }, singleLine = true,
                        visualTransformation = PasswordVisualTransformation(),
                        keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(
                            keyboardType = androidx.compose.ui.text.input.KeyboardType.Password))
                }
            },
            confirmButton = { TextButton(enabled = link.isNotBlank(), onClick = {
                manual = false
                access.verify { mac.pair(link) }
            }) { Text("登録する") } },
            dismissButton = { TextButton(onClick = { manual = false }) { Text("キャンセル") } })
    }
    removing?.let { host ->
        AlertDialog(onDismissRequest = { removing = null },
            title = { Text("この端末の登録を解除しますか？") },
            text = { Text("再接続するには ${visible(host.name)} で新しい QR コードが必要です。") },
            confirmButton = { TextButton(onClick = {
                removing = null
                access.verify { mac.remove(host.id) }
            }) { Text("登録解除") } },
            dismissButton = { TextButton(onClick = { removing = null }) { Text("キャンセル") } })
    }
}

@Composable
private fun Sessions(mac: MacController) {
    var search by remember { mutableStateOf("") }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("セッション", Modifier.weight(1f), fontWeight = FontWeight.Bold)
        TextButton(onClick = { mac.creating = true }, enabled = !mac.busy && mac.supportsAiReview) {
            Text("新規作成")
        }
    }
    if (!mac.supportsAiReview) {
        Text("AI確認で新しいセッションを作成するには、Mac の pi-remote を更新してください。",
            Modifier.padding(bottom = 12.dp), color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.bodySmall)
    }
    SearchField(search, "セッションを検索") { search = it }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        val matches = mac.sessions.filter { it.optString("title").contains(search, true) }
        if (matches.isEmpty()) item {
            Text(when {
                search.isNotBlank() -> "一致するセッションはありません"
                mac.supportsAiReview -> "新規作成から作業を始められます。"
                else -> "セッションはありません。"
            },
                Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        items(matches) { row ->
            Surface(onClick = { mac.open(row.getString("id")) }, enabled = !mac.busy,
                shape = RoundedCornerShape(18.dp), border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
                Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(visible(row.optString("title")), maxLines = 2, overflow = TextOverflow.Ellipsis,
                        fontWeight = FontWeight.SemiBold)
                    if (MacBotWork.from(row) != null) BotLabel()
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(visible(row.optString("folder_name")), Modifier.weight(1f).padding(end = 8.dp),
                            color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium,
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                        SessionState(row.optString("state"))
                    }
                }
            }
        }
    }
}

@Composable
private fun BotLabel() {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Glyph(R.drawable.ic_bot, size = 16.dp, tint = MaterialTheme.colorScheme.primary)
        Text("Botの依頼", Modifier.padding(start = 6.dp), style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.primary)
    }
}

/** Takes the place of the message bar. */
@Composable
private fun BotWorkNote(work: MacBotWork) {
    val links = LocalUriHandler.current
    Surface(Modifier.fillMaxWidth().padding(vertical = 10.dp), shape = RoundedCornerShape(18.dp),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            BotLabel()
            Text("ここでは内容を見られます。続きの指示は Bot の会話から送ってください。",
                style = MaterialTheme.typography.bodyMedium)
            work.pullRequest?.let { url ->
                TextButton(onClick = { runCatching { links.openUri(url) } }, contentPadding = PaddingValues(0.dp)) {
                    Text("PR を開く")
                }
            }
        }
    }
}

private fun stateLabel(state: String) = when (state) {
    "running" -> "実行中"
    "waiting" -> "確認待ち"
    else -> "待機中"
}

private val attention @Composable get() = if (isSystemInDarkTheme()) Color(0xFFFFCA75) else Color(0xFF915000)

@Composable
internal fun SessionState(state: String) {
    val color = when (state) {
        "waiting" -> attention
        "running" -> MaterialTheme.colorScheme.primary
        else -> MaterialTheme.colorScheme.onSurfaceVariant
    }
    Row(Modifier.background(color.copy(.10f), RoundedCornerShape(12.dp)).padding(horizontal = 10.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(7.dp).background(color, CircleShape))
        Text(stateLabel(state), Modifier.padding(start = 6.dp), style = MaterialTheme.typography.labelMedium, color = color)
    }
}

@Composable
private fun ColumnScope.MacChat(chat: Chat, mac: MacController, session: MacSession, access: MacAccess, back: () -> Unit) {
    val draft = mac.drafts[session.id].orEmpty()
    var reviewing by remember { mutableStateOf<Approval?>(null) }
    var switching by remember(session.mode) { mutableStateOf<MacMode?>(null) }
    val focus = LocalFocusManager.current
    MacChatHeader(mac, session, back)
    val list = rememberLazyListState()
    val atEnd = !list.canScrollForward
    val rows by remember(session) { derivedStateOf { MacRow.of(session.items) } }
    LaunchedEffect(session.items.size, session.items.lastOrNull()?.text?.length) {
        if (rows.isNotEmpty() && atEnd) list.scrollToItem(rows.lastIndex)
    }
    LazyColumn(Modifier.weight(1f).fillMaxWidth().pointerInput(focus) {
        awaitEachGesture {
            awaitFirstDown(requireUnconsumed = false)
            focus.clearFocus()
        }
    }, state = list, verticalArrangement = Arrangement.spacedBy(20.dp),
        contentPadding = PaddingValues(vertical = 22.dp)) {
        items(rows) { row ->
            when (row) {
                is MacRow.Tools -> ToolRows(row, session.folder)
                is MacRow.Item -> row.item.let { item ->
                    Message(visible(item.text), item.kind == "user", if (item.kind == "assistant") "pi" else "お知らせ")
                }
            }
        }
    }
    session.approvals.firstOrNull()?.let { approval ->
        Surface(onClick = { reviewing = approval }, enabled = !mac.busy,
            modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(18.dp),
            color = if (isSystemInDarkTheme()) Color(0xFF2C241C) else Color(0xFFFFF8EB),
            contentColor = attention, border = BorderStroke(1.dp, attention.copy(.26f))) {
            Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Emblem(R.drawable.ic_shield, attention, 36.dp)
                Column(Modifier.weight(1f)) {
                    Text("操作を確認する（${session.approvals.size} 件）", fontWeight = FontWeight.Bold)
                    (approval.detail?.takeIf { it.isNotBlank() } ?: approval.tool)?.let {
                        Text(visible(it), maxLines = 1, overflow = TextOverflow.Ellipsis,
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                Glyph(R.drawable.ic_next, size = 16.dp)
            }
        }
    }
    if (session.bot != null) {
        // The pull request is made after the phone opened the work.
        val row = mac.sessions.firstOrNull { it.optString("id") == session.id }
        BotWorkNote(row?.let(MacBotWork::from) ?: session.bot)
    } else {
        AutoModeStatus(mac, session)
        val stop = session.state == "running" && draft.isBlank()
        Box(Modifier.padding(vertical = 10.dp)) {
            MessageBar(chat, draft, { mac.drafts[session.id] = it }, "Mac に依頼",
                actionLabel = if (stop) "作業を停止" else "Mac に送信",
                enabled = !mac.busy && (stop || draft.isNotBlank()),
                action = {
                    if (stop) mac.abort() else {
                        focus.clearFocus()
                        mac.prompt()
                    }
                },
                dictate = { text -> mac.drafts[session.id] = listOf(mac.drafts[session.id].orEmpty(), text)
                    .filter(String::isNotBlank).joinToString("\n") },
                stop = stop, voiceEnabled = !mac.busy, controlsOnFocus = true) {
                MacInputControls(session.model, session.mode, !mac.busy, mac.supportsAiReview, mac::listModels) { target ->
                    if (target == MacMode.Confirm) mac.mode(session, target, verified = false)
                    else switching = target
                }
            }
        }
    }
    switching?.let { target ->
        val previous = session.mode
        ModeWarning(target, { switching = null }) {
            access.verify(fresh = true) {
                if (session.mode == previous) mac.mode(session, target, verified = true)
            }
        }
    }
    mac.diff?.let { diff ->
        AlertDialog(onDismissRequest = { mac.diff = null }, title = { Text("変更内容") },
            text = { Column(Modifier.verticalScroll(rememberScrollState())) { Code(diff) } },
            confirmButton = { TextButton(onClick = { mac.diff = null }) { Text("閉じる") } })
    }
    mac.models?.let { ModelDialog(it, session.model, { mac.models = null }, mac::selectModel) }
    reviewing?.let { approval ->
        if (approval in session.approvals) key(approval) {
            Review(mac, session, approval, access) { reviewing = null }
        }
    }
}

/** The chat before its first message. Folder, model and mode are chosen around the message bar. */
@Composable
private fun ColumnScope.NewMacChat(chat: Chat, mac: MacController, access: MacAccess, back: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val focus = LocalFocusManager.current
    val draft = mac.drafts[NEW_DRAFT].orEmpty()
    var chosen by remember { mutableStateOf<String?>(null) }
    var model by remember { mutableStateOf<MacModel?>(null) }
    var mode by remember { mutableStateOf(MacMode.AiReview) }
    var choosing by remember { mutableStateOf(false) }
    var warning by remember { mutableStateOf(false) }
    var outdated by remember { mutableStateOf(false) }
    // The one used last, until another is chosen.
    val folder = mac.folders.firstOrNull { it.optString("path") == chosen }
        ?: mac.sessions.firstOrNull()?.let { last ->
            mac.folders.firstOrNull { it.optString("path") == last.optString("folder") }
        } ?: mac.folders.firstOrNull()
    val path = folder?.optString("path")
    val known by produceState<FolderModels?>(null, path, mac.supportsModelChoice) {
        value = null
        value = path?.let { mac.folderModels(it) }
    }
    val usual = known?.usual
    val name = folder?.let { row -> visible(row.optString("name").ifBlank { row.optString("path") }) }

    Row(Modifier.fillMaxWidth().heightIn(min = 54.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = back, enabled = !mac.busy) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "戻る") }
        Column(Modifier.weight(1f)) {
            Text("新しいセッション", Modifier.semantics { heading() }, fontWeight = FontWeight.Bold, fontSize = 18.sp)
            Text(listOfNotNull(visible(mac.active?.name ?: "Mac"), mac.power?.description).joinToString("  ·  "),
                style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
    HorizontalDivider(color = colors.outlineVariant)
    Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(vertical = 22.dp),
        verticalArrangement = if (mac.starting == null) Arrangement.Center else Arrangement.Top,
        horizontalAlignment = Alignment.CenterHorizontally) {
        val starting = mac.starting
        if (starting != null) {
            Message(visible(starting), true, "")
            Text("Mac で始めています…", Modifier.align(Alignment.End).padding(top = 6.dp),
                style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
        } else {
            Emblem(R.drawable.ic_mac, size = 56.dp)
            Text("何を頼みますか？", Modifier.padding(top = 14.dp), fontSize = 20.sp, fontWeight = FontWeight.Bold)
        }
    }
    if (outdated) {
        Text("始める前に選ぶには、Mac の pi-remote を更新して再接続してください。始めたあとは、いまのままでも変更できます。",
            Modifier.padding(vertical = 6.dp), style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
    }
    Picker(Modifier, R.drawable.ic_history, name ?: "作業フォルダがありません", "作業フォルダ",
        !mac.busy && mac.folders.size > 1, false) { choosing = true }
    Box(Modifier.padding(top = 4.dp, bottom = 10.dp)) {
        MessageBar(chat, draft, { mac.drafts[NEW_DRAFT] = it }, "Mac に依頼", actionLabel = "Mac に送信",
            enabled = !mac.busy && path != null && draft.isNotBlank() && mac.supportsAiReview,
            action = {
                focus.clearFocus()
                val start = { verified: Boolean -> mac.create(requireNotNull(path), draft, model, mode, verified) }
                if (mode == MacMode.Auto) access.verify { start(true) } else start(false)
            },
            dictate = { text -> mac.drafts[NEW_DRAFT] = listOf(mac.drafts[NEW_DRAFT].orEmpty(), text)
                .filter(String::isNotBlank).joinToString("\n") },
            voiceEnabled = !mac.busy) {
            MacInputControls(model ?: usual, mode, !mac.busy && path != null, mac.supportsAiReview,
                onModel = {
                    when {
                        !mac.supportsModelChoice -> outdated = true
                        else -> known?.let { mac.models = it.rows } ?: mac.listModels(requireNotNull(path))
                    }
                }) { target ->
                when {
                    !mac.supportsModeChoice -> outdated = true
                    target == MacMode.Auto -> warning = true
                    // Every session starts with AI review unless something else is chosen.
                    else -> mode = target
                }
            }
        }
    }
    if (warning) ModeWarning(MacMode.Auto, { warning = false }) {
        access.verify(fresh = true) { mode = MacMode.Auto }
    }
    mac.models?.let { models ->
        ModelDialog(models, model ?: usual, { mac.models = null }) {
            model = MacModel.from(it)
            mac.models = null
        }
    }
    if (choosing) {
        var search by remember { mutableStateOf("") }
        AlertDialog(onDismissRequest = { choosing = false }, title = { Text("作業フォルダ") },
            text = {
                Column {
                    SearchField(search, "作業フォルダを検索") { search = it }
                    LazyColumn {
                        items(mac.folders.filter { it.optString("path").contains(search, true) }) { row ->
                            val own = row.getString("path")
                            Choice(row.optString("name").ifBlank { own }, own, own == path) {
                                // Each folder has its own models and default.
                                if (own != path) model = null
                                chosen = own
                                choosing = false
                            }
                        }
                    }
                }
            }, confirmButton = { TextButton(onClick = { choosing = false }) { Text("閉じる") } })
    }
}

@Composable
private fun ModeWarning(target: MacMode, close: () -> Unit, accept: () -> Unit) {
    AlertDialog(
        onDismissRequest = close,
        title = { Text("${target.label}に変更しますか？") },
        text = {
            Text(if (target == MacMode.AiReview)
                "Mac 上の AI が操作を審査します。許可された操作はそのまま実行し、判断できない場合は承認を求めます。"
            else "このセッションでは AI の審査や操作ごとの承認なしで、コマンドの実行やファイル変更を行います。")
        },
        confirmButton = { TextButton(onClick = {
            close()
            accept()
        }) { Text("${target.label}に変更") } },
        dismissButton = { TextButton(onClick = close) { Text("キャンセル") } }
    )
}

@Composable
private fun ModelDialog(models: List<JSONObject>, current: MacModel?, close: () -> Unit, select: (JSONObject) -> Unit) {
    AlertDialog(onDismissRequest = close, title = { Text("モデルを選択") },
        text = {
            LazyColumn {
                items(models) { row ->
                    val model = MacModel.from(row)
                    Choice(model.name, model.provider, current?.matches(model) == true) { select(row) }
                }
            }
        }, confirmButton = { TextButton(onClick = close) { Text("閉じる") } })
}

@Composable
private fun Choice(title: String, detail: String, selected: Boolean, choose: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Surface(onClick = choose, shape = RoundedCornerShape(14.dp),
        color = if (selected) colors.secondaryContainer else Color.Transparent) {
        Row(Modifier.fillMaxWidth().padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(visible(title), fontWeight = FontWeight.SemiBold, color = colors.onSurface)
                if (detail.isNotBlank()) Text(visible(detail), color = colors.onSurfaceVariant,
                    style = MaterialTheme.typography.bodySmall)
            }
            if (selected) Icon(Icons.Default.Check, "選択中", tint = colors.primary)
        }
    }
}

@Composable
internal fun Code(value: String) {
    SelectionContainer {
        Text(visible(value), fontFamily = FontFamily.Monospace, fontSize = 14.sp, lineHeight = 21.sp,
            style = MaterialTheme.typography.bodyMedium.copy(textDirection = androidx.compose.ui.text.style.TextDirection.Ltr))
    }
}

@Composable
private fun Review(mac: MacController, session: MacSession, approval: Approval, access: MacAccess, close: () -> Unit) {
    val scroll = rememberScrollState()
    var seen by remember { mutableStateOf(false) }
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(scroll) {
        snapshotFlow { scroll.maxValue != Int.MAX_VALUE && scroll.value == scroll.maxValue }
            .collect { if (it) seen = true }
    }
    LaunchedEffect(Unit) {
        while (now < approval.expires) {
            delay(500)
            now = System.currentTimeMillis()
        }
    }
    AlertDialog(onDismissRequest = close, title = { Text("Mac での操作") }, text = {
        Column(Modifier.verticalScroll(scroll)) {
            Code(listOfNotNull(approval.folder, approval.tool, approval.detail, approval.diff).joinToString("\n\n"))
            if (!approval.complete) Text("内容が不完全です。Mac で確認してください。")
            if (now >= approval.expires) Text("確認の期限が切れました。")
        }
    }, confirmButton = {
        Column {
            if (!seen) Text("最後までスクロールしてください。", style = MaterialTheme.typography.labelSmall)
            if (approval.complete) {
                for (decision in listOf(Decision.Once, Decision.Session)) {
                    if (decision == Decision.Session && !session.canAllowSession(approval)) continue
                    TextButton(enabled = approval.allows(decision, mac.online && !mac.busy, seen, true, now),
                        onClick = {
                            access.verify {
                                mac.answer(session, approval, decision, seen, true)
                                close()
                            }
                        }) { Text(if (decision == Decision.Once) "今回だけ許可" else "セッション中は許可") }
                }
            }
        }
    }, dismissButton = {
        TextButton(enabled = mac.online && !mac.busy, onClick = {
            mac.answer(session, approval, Decision.Deny, seen, false)
            close()
        }) { Text("拒否") }
    })
}
