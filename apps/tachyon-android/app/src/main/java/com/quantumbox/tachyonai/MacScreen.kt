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
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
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

    fun verify(action: () -> Unit) {
        if (pending != null) return
        if (demo || SystemClock.elapsedRealtime() < until) {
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
    LaunchedEffect(Unit) { access.verify { mac.refresh() } }
    val exit = {
        when {
            mac.session != null && !mac.busy -> mac.leave()
            mac.active != null -> { mac.close(); mac.refresh() }
            else -> back()
        }
    }
    BackHandler { exit() }
    val opened = mac.session
    Column(Modifier.fillMaxSize().safeDrawingPadding().imePadding().padding(horizontal = 14.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = exit) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "戻る") }
            Column(Modifier.weight(1f)) {
                Text(visible(opened?.title ?: mac.active?.name ?: "Mac"), fontWeight = FontWeight.Bold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                val detail = listOfNotNull(if (chat.isDemo) "オフラインデモ" else null, mac.power)
                if (detail.isNotEmpty()) Text(detail.joinToString("  "), style = MaterialTheme.typography.labelMedium)
            }
            if (access.open && opened == null && (mac.active == null || mac.online || mac.problem != null)) IconButton(onClick = {
                if (mac.online) mac.refreshSessions() else mac.active?.let(mac::connect) ?: mac.refresh()
            }, enabled = !mac.busy) { Icon(Icons.Default.Refresh, "Mac を更新") }
        }
        if (mac.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        (access.problem ?: mac.problem)?.let {
            Text(it, Modifier.padding(vertical = 8.dp), color = MaterialTheme.colorScheme.error)
        }
        when {
            !access.open -> Button(onClick = { access.verify { mac.refresh() } }) { Text("本人確認をする") }
            mac.active == null -> Registration(mac, access, chat.isDemo) {
                scan.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                    .setPrompt("Mac の QR コードを読み取る").setOrientationLocked(false).setBeepEnabled(false))
            }
            !mac.online -> if (mac.problem == null) Text("Mac に接続中…")
                else Button(onClick = { mac.active?.let(mac::connect) }) { Text("再接続") }
            opened == null -> Sessions(mac)
            else -> key(opened) { MacChat(chat, mac, opened, access) }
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
        if (!demo && mac.enabled) item {
            Text("Mac のターミナルで pi-remote pair を実行し、表示された QR コードを読み取ってください。")
            Button(enabled = !mac.busy, onClick = scan) { Text("QR コードで登録") }
            TextButton(enabled = !mac.busy, onClick = { manual = true }) { Text("登録用リンクを入力") }
        }
        if (mac.hosts?.isEmpty() == true) item { Text("このアカウントの Mac はまだありません。") }
        items(mac.hosts.orEmpty()) { host ->
            OutlinedCard(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp)) {
                    Text(visible(host.name), fontWeight = FontWeight.Bold)
                    if (host.paired) Row {
                        if (mac.enabled) Button(onClick = { mac.connect(host) }, enabled = !mac.busy) { Text("接続") }
                        if (!demo) TextButton(onClick = { removing = host }, enabled = !mac.busy) { Text("登録解除") }
                    } else Text("この端末は未登録です")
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
    var creating by remember { mutableStateOf(false) }
    var folder by remember { mutableStateOf<String?>(null) }
    var draft by remember { mutableStateOf("") }
    if (creating) BackHandler { creating = false }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(if (creating) "新しいセッション" else "セッション", Modifier.weight(1f), fontWeight = FontWeight.Bold)
        TextButton(onClick = { creating = !creating; search = "" }, enabled = !mac.busy) {
            Text(if (creating) "キャンセル" else "新規作成")
        }
    }
    OutlinedTextField(search, { search = it }, Modifier.fillMaxWidth(), singleLine = true,
        placeholder = { Text(if (creating) "作業フォルダを検索" else "セッションを検索") })
    LazyColumn(Modifier.fillMaxSize()) {
        if (creating) {
            item {
                OutlinedTextField(draft, { draft = it }, Modifier.fillMaxWidth().padding(vertical = 8.dp),
                    placeholder = { Text("Mac に依頼する内容") }, maxLines = 6)
                folder?.let { path ->
                    Text(visible(path))
                    Text("このフォルダでコマンドや変更を確認なしで実行する場合があります。", color = MaterialTheme.colorScheme.error)
                    Button(onClick = { mac.create(path, draft) }, enabled = draft.isNotBlank() && !mac.busy) { Text("作業を開始") }
                }
                if (mac.folders.isEmpty()) Text("Mac で作業フォルダを設定してください。")
            }
            items(mac.folders.filter { it.optString("path").contains(search, true) }) { row ->
                ListItem(headlineContent = { Text(visible(row.optString("name"))) },
                    supportingContent = { Text(visible(row.optString("path"))) },
                    modifier = Modifier.clickable { folder = row.getString("path") })
            }
        } else {
            if (mac.sessions.isEmpty()) item { Text("新規作成から作業を始められます。", Modifier.padding(16.dp)) }
            items(mac.sessions.filter { it.optString("title").contains(search, true) }) { row ->
                ListItem(headlineContent = { Text(visible(row.optString("title")), maxLines = 2) },
                    supportingContent = { Text(visible(row.optString("folder_name"))) },
                    trailingContent = { Text(stateLabel(row.optString("state")), color = MaterialTheme.colorScheme.primary) },
                    modifier = Modifier.clickable(enabled = !mac.busy) { mac.open(row.getString("id")) })
            }
        }
    }
}

private fun stateLabel(state: String) = when (state) {
    "running" -> "実行中"
    "waiting" -> "確認待ち"
    else -> "待機中"
}

@Composable
private fun ColumnScope.MacChat(chat: Chat, mac: MacController, session: MacSession, access: MacAccess) {
    val draft = mac.drafts[session.id].orEmpty()
    var reviewing by remember { mutableStateOf<Approval?>(null) }
    var switching by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), verticalAlignment = Alignment.CenterVertically) {
        Text(stateLabel(session.state), fontWeight = FontWeight.Bold)
        TextButton(onClick = mac::listModels, enabled = !mac.busy) { Text(session.model ?: "モデル") }
        TextButton(onClick = mac::showDiff, enabled = !mac.busy) { Text("差分") }
        if (session.mode in listOf("auto", "confirm")) {
            TextButton(onClick = {
                if (session.mode == "auto") mac.mode(session, false, false) else switching = true
            }, enabled = !mac.busy) { Text(if (session.mode == "auto") "自動 → 確認する" else "確認中 → 自動") }
        }
    }
    if (session.mode == "auto") Text("コマンドと変更を確認なしで実行します。",
        color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
    val list = rememberLazyListState()
    val atEnd = !list.canScrollForward
    LaunchedEffect(session.items.size, session.items.lastOrNull()?.text?.length) {
        if (session.items.isNotEmpty() && atEnd) list.scrollToItem(session.items.lastIndex)
    }
    LazyColumn(Modifier.weight(1f).fillMaxWidth(), state = list, verticalArrangement = Arrangement.spacedBy(12.dp),
        contentPadding = PaddingValues(vertical = 12.dp)) {
        items(session.items) { item ->
            when (item.kind) {
                "tool" -> {
                    var expanded by remember(item.id) { mutableStateOf(false) }
                    OutlinedCard(onClick = { expanded = !expanded }, modifier = Modifier.fillMaxWidth()) {
                        Column(Modifier.padding(12.dp)) {
                            Text(visible(item.title) + " · " + item.status, fontWeight = FontWeight.SemiBold)
                            if (expanded) Code(item.text + "\n" + item.diff)
                        }
                    }
                }
                "assistant", "notice", "user" -> {
                    val user = item.kind == "user"
                    Text(if (user) "あなた" else if (item.kind == "assistant") "pi" else "お知らせ",
                        style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
                    SelectionContainer { Text(visible(item.text)) }
                }
            }
        }
    }
    session.approvals.firstOrNull()?.let { approval ->
        FilledTonalButton(onClick = { reviewing = approval }, Modifier.fillMaxWidth(), enabled = !mac.busy) {
            Text("操作を確認する（${session.approvals.size} 件）")
        }
    }
    Row(Modifier.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        OutlinedTextField(draft, { mac.drafts[session.id] = it }, Modifier.weight(1f), maxLines = 5,
            shape = androidx.compose.foundation.shape.RoundedCornerShape(22.dp),
            placeholder = { Text("Mac に依頼") })
        VoiceButton(chat, !mac.busy) { mac.drafts[session.id] = listOf(mac.drafts[session.id].orEmpty(), it)
            .filter(String::isNotBlank).joinToString("\n") }
        if (session.state == "running" && draft.isBlank()) {
            IconButton(onClick = mac::abort, enabled = !mac.busy) { Icon(Icons.Default.Close, "作業を停止") }
        } else {
            FilledIconButton(onClick = mac::prompt, enabled = !mac.busy && draft.isNotBlank()) {
                Icon(Icons.AutoMirrored.Filled.Send, "Mac に送信")
            }
        }
    }
    if (switching) AlertDialog(
        onDismissRequest = { switching = false },
        title = { Text("自動実行に変更しますか？") },
        text = { Text("このセッションではコマンドの実行とファイル変更の前に確認しなくなります。") },
        confirmButton = { TextButton(onClick = {
            switching = false
            access.verify { if (session.mode == "confirm") mac.mode(session, true, true) }
        }) { Text("自動に変更") } },
        dismissButton = { TextButton(onClick = { switching = false }) { Text("キャンセル") } }
    )
    mac.diff?.let { diff ->
        AlertDialog(onDismissRequest = { mac.diff = null }, title = { Text("変更内容") },
            text = { Column(Modifier.verticalScroll(rememberScrollState())) { Code(diff) } },
            confirmButton = { TextButton(onClick = { mac.diff = null }) { Text("閉じる") } })
    }
    mac.models?.let { models ->
        AlertDialog(onDismissRequest = { mac.models = null }, title = { Text("モデルを選択") },
            text = {
                LazyColumn {
                    items(models) { model ->
                        TextButton(onClick = { mac.selectModel(model) }) {
                            Text(visible(model.optString("name", model.optString("id"))))
                        }
                    }
                }
            }, confirmButton = { TextButton(onClick = { mac.models = null }) { Text("閉じる") } })
    }
    reviewing?.let { approval ->
        if (approval in session.approvals) key(approval) {
            Review(mac, session, approval, access) { reviewing = null }
        }
    }
}

@Composable
private fun Code(value: String) {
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
                    if (decision == Decision.Session && !approval.session) continue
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
