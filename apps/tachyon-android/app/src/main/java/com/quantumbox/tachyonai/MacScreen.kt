package com.quantumbox.tachyonai

import android.app.Activity
import android.app.KeyguardManager
import android.content.Intent
import android.os.Build
import android.os.SystemClock
import android.content.Context
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.ui.text.input.PasswordVisualTransformation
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
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalContext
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
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.DialogProperties
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.*
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import androidx.compose.foundation.selection.toggleable
import androidx.compose.ui.semantics.Role

/** Opening Workspace asks as [WorkspaceEntry] says. Allowing an operation on the Mac asks again after 5 minutes. */
private class MacAccess(private val activity: FragmentActivity, private val chat: Chat) {
    private val demo = chat.isDemo
    private val entry = WorkspaceEntry(activity.applicationContext, chat.login.selected.id)
    var asks by mutableStateOf(entry.asks)
        private set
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
    private val remembered get() = demo || entry.opens
    private var left = false

    fun enter(action: () -> Unit) {
        if (!remembered) return verify(action = action)
        problem = null
        open = true
        action()
    }

    fun leave() { lock(); left = true }

    /** Only the owner can turn the question off. */
    fun ask(value: Boolean) {
        fun save() { entry.asks = value; asks = value }
        if (value) save() else verify(fresh = true) { save() }
    }

    /** Opens without a question, or leaves the button that asks. */
    fun comeBack(action: () -> Unit) {
        if (left && remembered) enter(action)
        left = false
    }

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
        entry.verified()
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
        val title = "Workspace で作業する"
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
    val access = remember { MacAccess(activity, chat) }
    val work = remember {
        val registry = if (chat.isDemo) requireNotNull(demoMacs())
            else MacRegistry(activity.applicationContext, requireNotNull(chat.tenantApi))
        // The demo leaves nothing behind.
        val choices = if (chat.isDemo) WorkChoiceStore() else WorkChoiceStore.of(activity.applicationContext, chat.login.selected.id)
        Workspace(registry, scope, chat.workDrafts, choices, chat::expire)
    }
    val directory = work.directory
    val credential = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        access.finish(it.resultCode == Activity.RESULT_OK)
    }
    SideEffect { access.launchCredential = { credential.launch(it) } }
    val scan = rememberLauncherForActivityResult(ScanContract()) { result ->
        val text = result.contents
        if (text != null) access.verify { directory.pair(text, connectAfterPairing = false) }
        else if (!access.open) access.enter { directory.refresh() }
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP && !access.awaitingCredential) {
                access.leave()
                work.close()
            } else if (event == Lifecycle.Event.ON_START) access.comeBack { directory.refresh() }
        }
        lifecycle.addObserver(observer)
        // As on iPhone, the app switcher hides the Workspace; the user's own screen captures still work.
        val hidesRecents = !chat.isDemo && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
        if (hidesRecents) activity.setRecentsScreenshotEnabled(false)
        onDispose {
            lifecycle.removeObserver(observer)
            access.lock()
            work.close()
            if (hidesRecents) activity.setRecentsScreenshotEnabled(true)
        }
    }
    LaunchedEffect(Unit) { access.enter { directory.refresh() } }
    val mac = work.selected?.takeIf { it.session != null || (it.online && it.creating) }
    val exit: () -> Unit = {
        when {
            !access.open -> back()
            mac?.session != null -> if (!mac.busy) mac.leave()
            mac?.creating == true -> if (!mac.busy) { mac.models = null; mac.creating = false }
            work.newCloud -> work.newCloud = false
            work.cloudKey != null -> work.cloudKey = null
            work.archive -> work.archive = false
            work.allowed -> work.allowed = false
            work.usage -> work.usage = false
            work.management -> {
                if (directory.digits != null) { directory.close(); directory.refresh() }
                work.management = false
            }
            else -> back()
        }
    }
    BackHandler { exit() }
    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)
        .safeDrawingPadding().imePadding().wrapContentWidth().widthIn(max = 760.dp)
        .fillMaxWidth().padding(horizontal = 16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        (access.problem ?: mac?.problem)?.let {
            Text(it, Modifier.padding(vertical = 8.dp), color = MaterialTheme.colorScheme.error)
        }
        if (!access.open) {
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                Emblem(R.drawable.ic_shield, size = 72.dp)
                Text("Workspace", Modifier.padding(vertical = 20.dp), fontSize = 22.sp, fontWeight = FontWeight.Bold)
                Button(onClick = { access.enter { directory.refresh() } }) {
                    Icon(Icons.Default.Lock, null, Modifier.size(18.dp))
                    Text("本人確認をする", Modifier.padding(start = 8.dp))
                }
            }
            MobileTabs(chat)
            return@Column
        }
        // The cloud history and all live connections belong to this unlocked composition.
        val cloud = remember { chat.tenantApi?.let(::WorkspaceCloud) }
        val archivedCloud = remember { chat.tenantApi?.let { WorkspaceCloud(it, archived = true) } }
        val cloudScope = rememberCoroutineScope()
        fun reloadCloud(more: Boolean = false) {
            cloudScope.launch {
                try { cloud?.refresh(more) } catch (_: AuthExpired) { chat.expire() }
            }
        }
        fun moveCloud(from: WorkspaceCloud, session: CloudSession) {
            cloudScope.launch {
                try {
                    from.move(session) { if (work.cloudKey == session.latest.key) work.cloudKey = null }
                    (if (from === cloud) archivedCloud else cloud)?.refresh()
                } catch (_: AuthExpired) {
                    chat.expire()
                } catch (e: Exception) {
                    ensureActive()
                    work.failure = if (e is ApiError && e.status == 409) "作業中の会話はアーカイブできません。"
                        else "操作できませんでした。一覧を更新して確かめてください。"
                }
            }
        }
        LaunchedEffect(cloud) { reloadCloud() }
        LaunchedEffect(directory.hosts, directory.enabled) { work.reconcile() }
        val opened = mac?.session
        if (mac?.busy == true || directory.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        when {
            work.management -> {
                MobileHeader("コンピュータ", leading = { ScreenBack(exit) }, trailing = {
                    MobileIcon(!directory.busy, directory::refresh) { Icon(Icons.Default.Refresh, "コンピュータを更新") }
                })
                directory.problem?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                Registration(directory, access, chat.isDemo, { host ->
                    work.filter = Place.Mac(host.id)
                    work.management = false
                    work.computers[host.id]?.connect(host)
                }) {
                    scan.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                        .setPrompt("コンピュータの QR コードを読み取る").setOrientationLocked(false).setBeepEnabled(false))
                }
            }
            mac != null && opened != null -> key(mac, opened) { MacChat(chat, work, mac, opened, access, exit) }
            mac != null && mac.creating -> key(mac) { NewMacChat(chat, work, mac, cloud?.permissions?.canStart == true, access, exit) }
            cloud != null && (work.cloudKey != null || work.newCloud) -> {
                CloudScreen(chat, cloud, work, exit, archive = { moveCloud(cloud, it) }, verify = access::enter)
            }
            work.allowed -> WorkspaceAllowed(work, exit)
            work.usage -> WorkspaceUsage(work, exit)
            work.archive -> WorkspaceArchive(chat, work, archivedCloud, exit) { moveCloud(requireNotNull(archivedCloud), it) }
            else -> {
                WorkspaceHome(chat, work, cloud, refresh = { work.refresh(); reloadCloud() }, more = { reloadCloud(true) },
                    archiveCloud = { moveCloud(requireNotNull(cloud), it) })
                MobileTabs(chat)
            }
        }
        RemovalDialogs(work)
        JoinDialog(work, access)
    }
}

/** Another phone of this account shows the same digits and waits for a yes here. */
@Composable
private fun JoinDialog(work: Workspace, access: MacAccess) {
    val mac = work.computers.values.firstOrNull { it.asking != null } ?: return
    val join = mac.asking ?: return
    AlertDialog(onDismissRequest = {}, title = { Text("新しい端末を追加しますか？") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("「${visible(join.label)}」が「${visible(mac.active?.name.orEmpty())}」を使おうとしています。")
                Text(join.digits, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.displaySmall)
                Text("新しい端末に同じ数字が出ているときだけ許可してください。許可すると、その端末からこのコンピュータの会話を読み、作業を頼めます。")
            }
        },
        confirmButton = { TextButton(onClick = {
            access.verify(fresh = true) { mac.answer(join, allow = true, verified = true) }
        }) { Text("同じ数字なので許可") } },
        dismissButton = { TextButton(onClick = { mac.answer(join, allow = false, verified = false) }) { Text("断る") } })
}

@Composable
internal fun OwnerQuestion(asks: Boolean, change: (Boolean) -> Unit) {
    Column(Modifier.padding(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(asks, role = Role.Switch, onValueChange = change),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("Workspaceを開く時に本人確認", Modifier.weight(1f), fontWeight = FontWeight.Bold)
            Switch(asks, null)
        }
        Text("オンでは8時間に1回、本人か確かめます。オフでは、ロックを解除したこの端末を持つ人なら、会話を読んで作業を依頼できます。" +
            "オフでも、コンピュータでの操作の許可と、全自動への切り替えでは本人確認をします。",
            color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
    }
}

@Composable
private fun Registration(mac: MacController, access: MacAccess, demo: Boolean, connect: (MacHost) -> Unit, scan: () -> Unit) {
    var manual by remember { mutableStateOf(false) }
    var removing by remember { mutableStateOf<MacHost?>(null) }
    var models by remember { mutableStateOf(false) }
    if (models) ModelSettings(rememberModelShelf()) { models = false }
    val digits = mac.digits
    if (digits != null) {
        Text(if (mac.joining) "つなぎ済みのスマホや Mac で Tachyon AI の Workspace を開くと、確認が出ます。同じ番号なら許可してください。違うときは断ってください。"
            else "コンピュータと同じ番号であることを確認し、コンピュータ側で登録を許可してください。")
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
                            Text(if (host.paired) "この端末は登録済みです"
                                else if (host.joinable) "つなぎ済みの端末で許可すると、QR コードなしで使えます"
                                else "この端末は未登録です",
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.bodyMedium)
                        }
                    }
                    if (host.joinable && mac.enabled && !demo) FilledTonalButton(enabled = !mac.busy,
                        onClick = { access.verify { mac.join(host.id) } },
                        modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp), shape = RoundedCornerShape(16.dp)) {
                        Text("許可を求める")
                    }
                    if (host.paired) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (mac.enabled) Button(onClick = { connect(host) }, enabled = !mac.busy,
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
                Text("コンピュータを登録", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                Text("コンピュータのターミナルで次のコマンドを実行し、表示された QR コードを読み取ってください。",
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
        item {
            TextButton(onClick = { models = true }, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
                contentPadding = PaddingValues(0.dp)) {
                Text("表示するモデル", Modifier.weight(1f), color = MaterialTheme.colorScheme.onSurface, fontWeight = FontWeight.Bold)
                Glyph(R.drawable.ic_next, size = 14.dp, tint = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (!demo) item { OwnerQuestion(access.asks, access::ask) }
    }
    if (manual) {
        var link by remember { mutableStateOf("") }
        AlertDialog(onDismissRequest = { manual = false }, title = { Text("登録用リンク") },
            text = {
                Column {
                    Text("自分のコンピュータに表示されたリンクだけを入力してください。")
                    OutlinedTextField(link, { link = it.take(514) }, singleLine = true,
                        visualTransformation = PasswordVisualTransformation(),
                        keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(
                            keyboardType = androidx.compose.ui.text.input.KeyboardType.Password))
                }
            },
            confirmButton = { TextButton(enabled = link.isNotBlank(), onClick = {
                manual = false
                access.verify { mac.pair(link, connectAfterPairing = false) }
            }) { Text("登録する") } },
            dismissButton = { TextButton(onClick = { manual = false }) { Text("キャンセル") } })
    }
    removing?.let { host ->
        AlertDialog(onDismissRequest = { removing = null },
            title = { Text("この端末の登録を解除しますか？") },
            text = { Text("再接続するには、ほかのつなぎ済みの端末での許可か、${visible(host.name)} の新しい QR コードが必要です。") },
            confirmButton = { TextButton(onClick = {
                removing = null
                access.verify { mac.remove(host.id) }
            }) { Text("登録解除") } },
            dismissButton = { TextButton(onClick = { removing = null }) { Text("キャンセル") } })
    }
}

@Composable
internal fun BotLabel() {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Glyph(R.drawable.ic_bot, size = 16.dp, tint = MaterialTheme.colorScheme.primary)
        Text("Botの依頼", Modifier.padding(start = 6.dp), style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.primary)
    }
}

@Composable
private fun BotWorkNote(work: MacBotWork, running: Boolean) {
    val links = LocalUriHandler.current
    val note = when {
        work.job == null -> "続きは Bot の会話から送れます。ここから送るには、コンピュータの pi-remote を 0.6.5 以降にしてください。"
        running -> "作業が終わると、続きを送れます。"
        else -> null
    }
    Column(Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 40.dp), verticalAlignment = Alignment.CenterVertically) {
            BotLabel()
            Spacer(Modifier.weight(1f))
            work.pullRequest?.let { url ->
                TextButton(onClick = { runCatching { links.openUri(url) } }) { Text("PR を開く") }
            }
        }
        note?.let {
            Text(it, Modifier.padding(bottom = 6.dp), style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

private fun stateLabel(state: String) = when (state) {
    "running" -> "実行中"
    "waiting" -> "確認待ち"
    else -> "待機中"
}

internal val attention @Composable get() = if (isSystemInDarkTheme()) Color(0xFFFFCA75) else Color(0xFF915000)

@Composable
private fun ColumnScope.MacChat(chat: Chat, work: Workspace, mac: MacController, session: MacSession, access: MacAccess, back: () -> Unit) {
    val draft = mac.drafts[session.id].orEmpty()
    var reviewing by remember { mutableStateOf<Approval?>(null) }
    var switching by remember(session.mode) { mutableStateOf<MacMode?>(null) }
    val focus = LocalFocusManager.current
    val awaiting = mac.awaiting(session)
    val dictate = { text: String ->
        mac.drafts[session.id] = listOf(mac.drafts[session.id].orEmpty(), text)
            .filter(String::isNotBlank).joinToString("\n")
    }
    MacChatHeader(work, mac, session, back)
    val apps = key(session) {
        rememberMcpApps({ item, request -> mac.operateApp(session, item, request) }, chat::expire) {
            mac.drafts[session.id] = listOf(mac.drafts[session.id].orEmpty(), it)
                .filter(String::isNotBlank).joinToString("\n")
        }
    }
    val newestApp by remember(session) { derivedStateOf { session.items.lastOrNull { it.app != null }?.id } }
    val list = rememberLazyListState()
    val following by list.following()
    val rows by remember(session) { derivedStateOf { MacRow.of(session.items, session.state == "running") } }
    // The line of the tools says it where there is one.
    val working = session.state == "running" && rows.none { it is MacRow.Tools && it.live }
    LaunchedEffect(session.items.size, session.items.lastOrNull()?.text?.length, working, following) {
        // The list has not measured its new rows yet.
        if (rows.isNotEmpty() && following) list.scrollToEnd(rows.lastIndex + listOf(awaiting != null, working).count { it })
    }
    LaunchedEffect(awaiting) {
        if (awaiting != null) list.scrollToItem(rows.size)
    }
    LatestBox(list, following, Modifier.weight(1f).fillMaxWidth()) {
        LazyColumn(Modifier.fillMaxSize().pointerInput(focus) {
            awaitEachGesture {
                awaitFirstDown(requireUnconsumed = false)
                focus.clearFocus()
            }
        }, state = list, verticalArrangement = Arrangement.spacedBy(20.dp),
            contentPadding = PaddingValues(vertical = 22.dp)) {
            items(rows) { row ->
                when (row) {
                    is MacRow.Tools -> Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        ToolRows(row, session.folder, mac.online)
                        row.steps.forEach { step ->
                            step.app?.let { server ->
                                key(step.id) {
                                    McpAppPanel(apps, McpAppView(step.id, server, "{}", "{}"), step.id == newestApp)
                                }
                            }
                        }
                    }
                    is MacRow.Item -> row.item.let { item ->
                        MessageText(visible(item.text), item.kind == "user", notice = item.kind != "assistant",
                            markdown = item.kind == "assistant")
                    }
                }
            }
            awaiting?.let { text ->
                item {
                    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.End) {
                        MessageText(visible(text), true)
                        Text("受け付けました。コンピュータで順番が来ると始まります。", Modifier.padding(top = 6.dp),
                            style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            if (working) item {
                Text("作業中…", Modifier.shine(mac.online), style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    session.approvals.firstOrNull()?.let { approval ->
        // What was seen of one request says nothing about the next.
        key(approval) { ApprovalCard(mac, session, approval, access) { reviewing = approval } }
    }
    val botWork = mac.botWork(session)
    if (botWork != null) {
        BotWorkNote(botWork, session.state != "idle")
        if (botWork.job != null) Box(Modifier.padding(bottom = 10.dp)) {
            MessageBar(chat, draft, { mac.drafts[session.id] = it }, "続きの指示を入力", actionLabel = "続きを送信",
                enabled = !mac.busy && draft.isNotBlank() && session.state == "idle" && awaiting == null,
                action = {
                    focus.clearFocus()
                    mac.continueWork()
                },
                dictate = dictate, voiceEnabled = !mac.busy)
        }
    } else {
        AutoModeStatus(mac, session)
        val stop = session.state == "running" && draft.isBlank()
        Box(Modifier.padding(vertical = 10.dp)) {
            MessageBar(chat, draft, { mac.drafts[session.id] = it }, "コンピュータに依頼",
                actionLabel = if (stop) "作業を停止" else "コンピュータに送信",
                enabled = !mac.busy && (stop || draft.isNotBlank()),
                action = {
                    if (stop) mac.abort() else {
                        focus.clearFocus()
                        mac.prompt()
                    }
                },
                dictate = dictate,
                stop = stop, voiceEnabled = !mac.busy, controlsOnFocus = true) {
                MacInputControls(session.model, session.mode, !mac.busy, mac.supportsAiReview, onModel = mac::listModels) { target ->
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
    mac.models?.let { ModelDialog(it, session.model, { mac.models = null },
        if (session.agent == WorkAgent.Pi.label) "Antigravity のモデルは、新しいセッションで選べます。" else null, mac::selectModel) }
    reviewing?.let { approval ->
        if (approval in session.approvals) key(approval) {
            Review(mac, session, approval, access) { reviewing = null }
        }
    }
}

/** The chat before its first message. Folder, model and mode are chosen around the message bar. */
@Composable
private fun ColumnScope.NewMacChat(chat: Chat, work: Workspace, mac: MacController, canCloud: Boolean,
                                   access: MacAccess, back: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val focus = LocalFocusManager.current
    val context = LocalContext.current
    val draft = mac.drafts[NEW_DRAFT].orEmpty()
    val chosen = mac.draftFolder
    val host = mac.active?.id
    var agent by remember { mutableStateOf(work.choices.agent) }
    var picked by remember { mutableStateOf<MacModel?>(null) }
    var loading by remember { mutableStateOf(false) }
    // Counts up to ask the computer for its models again.
    var tries by remember { mutableIntStateOf(0) }
    var mode by remember { mutableStateOf(work.choices.mode(host)) }
    var choosing by remember { mutableStateOf(false) }
    var warning by remember { mutableStateOf(false) }
    var outdated by remember { mutableStateOf(false) }
    fun keep(target: MacMode) {
        mode = target
        if (host != null) work.choices = work.choices.choose(host, target)
    }
    // The one chosen last. Without it the one used last, and a worktree only without another.
    val kept = work.choices.folder(host)
    val folder = mac.folders.firstOrNull { it.optString("path") == chosen }
        ?: mac.folders.firstOrNull { it.optString("path") == kept }
        ?: (mac.sessions.firstOrNull { !it.optBoolean("worktree") } ?: mac.sessions.firstOrNull())?.let { last ->
            mac.folders.firstOrNull { it.optString("path") == last.optString("folder") }
        } ?: mac.folders.firstOrNull()
    val path = folder?.optString("path")
    val known by produceState<FolderModels?>(null, path, mac.supportsModelChoice, mac.online, tries) {
        value = null
        loading = true
        value = path?.let { mac.folderModels(it) }
        loading = false
    }
    // Chosen for this session, or for one before it.
    val wanted = picked ?: if (mac.supportsModelChoice) work.choices.model(agent, known) else null
    val model = wanted ?: known?.usual(agent)
    val preferences = remember { context.getSharedPreferences("workspace-new", Context.MODE_PRIVATE) }
    // Kept for the next session, as people tend to work one way.
    var prefersWorktree by remember { mutableStateOf(preferences.getBoolean("worktree", false)) }
    val canWorktree = folder?.optBoolean("new_worktree") == true
    val worktree = prefersWorktree && canWorktree
    val name = folder?.let { row -> visible(row.optString("name").ifBlank { row.optString("path") }) }

    MobileHeader("新しいセッション", listOfNotNull(visible(mac.active?.name ?: "コンピュータ"), mac.power?.description).joinToString(" · "),
        leading = { ScreenBack(back) })
    Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(vertical = 22.dp),
        verticalArrangement = if (mac.starting == null) Arrangement.Center else Arrangement.Top,
        horizontalAlignment = Alignment.CenterHorizontally) {
        val starting = mac.starting
        if (starting != null) {
            MessageText(visible(starting), true)
            Text(if (mac.startingApart) "worktree を作って始めています…" else "コンピュータで始めています…", Modifier.align(Alignment.End).padding(top = 6.dp),
                style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
        } else {
            Text("何を頼みますか？", fontSize = 20.sp, fontWeight = FontWeight.Bold)
        }
    }
    if (outdated) {
        Text("始める前に選ぶには、コンピュータの pi-remote を更新して再接続してください。始めたあとは、いまのままでも変更できます。",
            Modifier.padding(vertical = 6.dp), style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
    }
    if (agent != WorkAgent.Pi && model == null) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(if (loading) "${agent.label} の準備を確認しています…"
                else "このコンピュータで ${agent.label} を使えません。インストールとサインインを確認してください。",
                Modifier.weight(1f).padding(vertical = 6.dp), style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
            if (!loading) TextButton(onClick = { tries++ }) { Text("もう一度確認") }
        }
    }
    // All of them show without scrolling, as nobody looks for a choice past the edge.
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val wide = maxWidth >= 600.dp
        val project: @Composable RowScope.() -> Unit = {
            // A long name is cut, not the choice beside it.
            Picker(Modifier.weight(1f, fill = false).widthIn(max = 220.dp), R.drawable.ic_folder, name ?: "作業フォルダがありません",
                "作業フォルダ", !mac.busy && mac.folders.size > 1, true) { choosing = true }
            if (canWorktree) WorktreePicker(worktree, !mac.busy) {
                prefersWorktree = it
                preferences.edit().putBoolean("worktree", it).apply()
            }
        }
        Column {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (mac.supportsModelChoice || agent != WorkAgent.Pi) AgentPicker(agent, WorkAgent.entries, !mac.busy) {
                    if (it != agent) picked = null
                    agent = it
                    work.choices = work.choices.copy(agent = it)
                }
                PlacePicker(work, Place.Mac(mac.active?.id.orEmpty()), canCloud, !mac.busy)
                if (wide) project()
            }
            if (!wide) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { project() }
        }
    }
    val request = rememberOpeningFocus()
    Box(Modifier.padding(top = 4.dp, bottom = 10.dp)) {
        MessageBar(chat, if (mac.starting == null) draft else "", { mac.drafts[NEW_DRAFT] = it }, "作業を依頼する", actionLabel = "コンピュータに送信",
            request = request,
            enabled = !mac.busy && path != null && draft.isNotBlank() && mac.supportsAiReview &&
                (agent == WorkAgent.Pi || model != null),
            action = {
                focus.clearFocus()
                // A session may also start from a project in the list, without choosing one here.
                if (host != null) work.choices = work.choices.choose(host, requireNotNull(path))
                val start = { verified: Boolean ->
                    // The computer has its own default for pi-rs.
                    mac.create(requireNotNull(path), draft, if (agent == WorkAgent.Pi) wanted else model, mode, verified, worktree)
                }
                if (mode == MacMode.Auto) access.verify { start(true) } else start(false)
            },
            dictate = { text -> mac.drafts[NEW_DRAFT] = listOf(mac.drafts[NEW_DRAFT].orEmpty(), text)
                .filter(String::isNotBlank).joinToString("\n") },
            voiceEnabled = !mac.busy) {
            MacInputControls(model, mode, !mac.busy && path != null, mac.supportsAiReview,
                modelEnabled = !mac.busy && path != null && (agent == WorkAgent.Pi || model != null),
                onModel = {
                    when {
                        !mac.supportsModelChoice -> outdated = true
                        else -> known?.takeIf { it.whole }?.let { mac.models = it.rows } ?: mac.listModels(requireNotNull(path))
                    }
                }) { target ->
                when {
                    !mac.supportsModeChoice -> outdated = true
                    target == MacMode.Auto -> warning = true
                    // The first session starts with AI review, the next ones with what was chosen on this computer.
                    else -> keep(target)
                }
            }
        }
    }
    if (warning) ModeWarning(MacMode.Auto, { warning = false }) {
        access.verify(fresh = true) { keep(MacMode.Auto) }
    }
    mac.models?.let { models ->
        val offered = models.filter { WorkAgent.offers(agent, MacModel.from(it)) }
        val note = "Antigravity のモデルを取得できませんでした。エージェントで Antigravity を選ぶと、もう一度確認できます。"
            .takeIf { agent == WorkAgent.Pi && offered.none { row -> WorkAgent.of(MacModel.from(row)) == WorkAgent.Antigravity } }
        ModelDialog(offered, model, { mac.models = null }, note) {
            // A model of another agent brings its agent.
            picked = MacModel.from(it).also { model ->
                agent = WorkAgent.of(model)
                work.choices = work.choices.choose(model)
            }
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
                                if (own != path) picked = null
                                mac.draftFolder = own
                                if (host != null) work.choices = work.choices.choose(host, own)
                                choosing = false
                            }
                        }
                    }
                }
            }, confirmButton = { TextButton(onClick = { choosing = false }) { Text("閉じる") } })
    }
}

/** Whether a new session works in the folder itself or in a new worktree of its repository. */
@Composable
private fun WorktreePicker(worktree: Boolean, enabled: Boolean, choose: (Boolean) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Picker(Modifier.widthIn(max = 220.dp), R.drawable.ic_branch, if (worktree) "新しい worktree" else "このフォルダ",
            "作業する場所", enabled, true) { open = true }
        DropdownMenu(open, { open = false }, shape = RoundedCornerShape(18.dp), containerColor = MaterialTheme.colorScheme.surface) {
            for (apart in listOf(false, true)) DropdownMenuItem(
                { Text(if (apart) "新しい worktree で作業" else "このフォルダで作業") }, { open = false; choose(apart) },
                leadingIcon = { Glyph(if (apart) R.drawable.ic_branch else R.drawable.ic_folder, size = 18.dp) },
                trailingIcon = { if (apart == worktree) Icon(Icons.Default.Check, "選択中") })
        }
    }
}

@Composable
private fun ModeWarning(target: MacMode, close: () -> Unit, accept: () -> Unit) {
    AlertDialog(
        onDismissRequest = close,
        title = { Text("${target.label}に変更しますか？") },
        text = {
            Text(if (target == MacMode.AiReview)
                "コンピュータ上の AI が操作を審査します。許可された操作はそのまま実行し、判断できない場合は承認を求めます。"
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
private fun ModelDialog(models: List<JSONObject>, current: MacModel?, close: () -> Unit, note: String?,
                        select: (JSONObject) -> Unit) {
    val shelf = rememberModelShelf()
    val known = remember(models) { models.map(MacModel::from) }
    var settings by remember { mutableStateOf(false) }
    LaunchedEffect(known) { shelf.choices = shelf.choices.see(known) }
    if (settings) return ModelSettings(shelf) { settings = false }
    AlertDialog(onDismissRequest = close, title = { Text("モデルを選択") },
        text = {
            ModelList(known, current, shelf, { settings = true }, note) { model -> select(models[known.indexOf(model)]) }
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
internal fun Code(value: String, size: TextUnit = 14.sp) {
    SelectionContainer {
        Text(visible(value), fontFamily = FontFamily.Monospace, fontSize = size, lineHeight = size * 1.5f,
            style = MaterialTheme.typography.bodyMedium.copy(letterSpacing = 0.sp, textDirection = androidx.compose.ui.text.style.TextDirection.Ltr))
    }
}

/** Answers in the conversation. What is too long to read here opens in [Review]. */
@Composable
private fun ApprovalCard(mac: MacController, session: MacSession, approval: Approval, access: MacAccess, open: () -> Unit) {
    val scroll = rememberScrollState()
    var reachedEnd by remember { mutableStateOf(false) }
    // A tap meant for the request before this one must not answer it.
    var settled by remember { mutableStateOf(false) }
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    val density = LocalDensity.current
    val ime = WindowInsets.ime
    val typing by remember(density, ime) { derivedStateOf { ime.getBottom(density) > 0 } }
    LaunchedEffect(scroll) {
        snapshotFlow { scroll.maxValue != Int.MAX_VALUE && scroll.value == scroll.maxValue }
            .collect { if (it) reachedEnd = true }
    }
    LaunchedEffect(Unit) {
        delay(700)
        settled = true
        while (now < approval.expires) {
            now = System.currentTimeMillis()
            delay(500)
        }
    }
    val seen = approval.fitsCard && reachedEnd && settled
    val ready = mac.online && !mac.busy
    fun allow(decision: Decision) = access.verify { mac.answer(session, approval, decision, seen, true) }
    val others = session.approvals.size - 1
    val colors = MaterialTheme.colorScheme
    // The spacing of the Material styles is for Latin letters and tears Japanese apart.
    val plain = MaterialTheme.typography.bodyMedium.copy(letterSpacing = 0.sp)
    Surface(modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(18.dp),
        color = if (isSystemInDarkTheme()) Color(0xFF2C241C) else Color(0xFFFFF8EB),
        contentColor = attention, border = BorderStroke(1.dp, attention.copy(.26f))) {
        Column(Modifier.padding(start = 14.dp, top = 14.dp, end = 14.dp, bottom = 6.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(Modifier.fillMaxWidth().clickable(onClickLabel = "全文と、ほかの選択肢を開く", onClick = open),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Emblem(R.drawable.ic_shield, attention, 32.dp)
                Column(Modifier.weight(1f)) {
                    Text("${session.agent} が確認を待っています" + if (others > 0) "（ほか $others 件）" else "",
                        style = plain, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                    if (!approval.fitsCard) (approval.detail?.takeIf { it.isNotBlank() } ?: approval.tool)?.let {
                        Text(visible(it.take(200)), maxLines = 1, overflow = TextOverflow.Ellipsis,
                            style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
                    }
                }
                Glyph(R.drawable.ic_next, size = 16.dp)
            }
            if (approval.fitsCard) Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(10.dp),
                color = colors.surface, contentColor = colors.onSurface) {
                Column(Modifier.heightIn(max = if (typing) 100.dp else 260.dp).verticalScroll(scroll).padding(10.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    approval.reason?.let {
                        Text("${session.agent} の説明: ${visible(it)}", style = plain,
                            color = colors.onSurfaceVariant)
                    }
                    // Only what runs or changes is code: words in a fixed width are hard to read.
                    approval.detail?.let {
                        if (approval.diff == null) Code(it, 13.sp)
                        else SelectionContainer { Text(visible(it), style = plain) }
                    }
                    approval.diff?.let { Code(it, 13.sp) }
                    Text(visible("${approval.tool} · ${approval.folder}"), style = plain, fontSize = 12.sp,
                        color = colors.onSurfaceVariant)
                }
            }
            when {
                now >= approval.expires -> "確認の期限が切れました。"
                approval.fitsCard && settled && !reachedEnd -> "最後までスクロールすると許可できます。"
                else -> null
            }?.let { Text(it, style = plain, fontSize = 12.sp, color = colors.onSurfaceVariant) }
            FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)) {
                CardButton("拒否", ready && settled, colors.errorContainer, colors.onErrorContainer) {
                    mac.answer(session, approval, Decision.Deny, seen, false)
                }
                if (!approval.fitsCard) CardButton(if (approval.complete) "全文を見て許可" else "内容を見る", true,
                    colors.secondaryContainer, colors.onSecondaryContainer, action = open)
                else {
                    // One of them, so that the buttons stay in a row. The dialog has both.
                    if (approval.always) CardButton("常に許可", approval.allows(Decision.Always, ready, seen, true, now),
                        colors.secondaryContainer, colors.onSecondaryContainer, Approval.ALWAYS) { allow(Decision.Always) }
                    else if (session.canAllowSession(approval)) CardButton("セッション中許可",
                        approval.allows(Decision.Session, ready, seen, true, now),
                        colors.secondaryContainer, colors.onSecondaryContainer, approval.sessionLabel) { allow(Decision.Session) }
                    CardButton("今回だけ許可", approval.allows(Decision.Once, ready, seen, true, now),
                        colors.primary, colors.onPrimary) { allow(Decision.Once) }
                }
            }
        }
    }
}

/** Small to look at: the space to hit around it stays 48 dp. */
@Composable
private fun CardButton(title: String, enabled: Boolean, color: Color, ink: Color, description: String? = null, action: () -> Unit) {
    Button(onClick = action, enabled = enabled, shape = CircleShape, contentPadding = PaddingValues(horizontal = 14.dp),
        colors = ButtonDefaults.buttonColors(containerColor = color, contentColor = ink),
        modifier = Modifier.heightIn(min = 32.dp).semantics { description?.let { contentDescription = it } }) {
        Text(title, style = MaterialTheme.typography.labelMedium.copy(letterSpacing = 0.sp), fontSize = 13.sp)
    }
}

@Composable
private fun Review(mac: MacController, session: MacSession, approval: Approval, access: MacAccess, close: () -> Unit) {
    val scroll = rememberScrollState()
    var seen by remember { mutableStateOf(false) }
    var instruction by remember { mutableStateOf("") }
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
    // Without this, the keyboard lies over the answers.
    AlertDialog(onDismissRequest = close, modifier = Modifier.systemBarsPadding().imePadding(),
        properties = DialogProperties(decorFitsSystemWindows = false),
        title = { Text("コンピュータでの操作") }, text = {
        Column(Modifier.verticalScroll(scroll)) {
            approval.reason?.let {
                Text("${session.agent} の説明", style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                SelectionContainer { Text(visible(it), Modifier.padding(bottom = 14.dp)) }
            }
            Code(listOfNotNull(approval.folder, approval.tool, approval.detail, approval.diff).joinToString("\n\n"))
            if (!approval.complete) Text("内容が不完全です。コンピュータで確認してください。")
            if (now >= approval.expires) Text("確認の期限が切れました。")
            // The Bot gives its own work the next instruction.
            if (session.bot == null) OutlinedTextField(instruction, { instruction = it },
                Modifier.fillMaxWidth().padding(top = 14.dp), maxLines = 4,
                label = { Text("${session.agent} への指示（任意）") })
        }
    }, confirmButton = {
        Column(horizontalAlignment = Alignment.End) {
            if (!seen) Text("最後までスクロールしてください。", style = MaterialTheme.typography.labelSmall)
            if (approval.complete) {
                for (decision in listOf(Decision.Once, Decision.Session, Decision.Always)) {
                    if (decision == Decision.Session && !session.canAllowSession(approval)) continue
                    if (decision == Decision.Always && !approval.always) continue
                    TextButton(enabled = approval.allows(decision, mac.online && !mac.busy, seen, true, now),
                        onClick = {
                            access.verify {
                                mac.answer(session, approval, decision, seen, true)
                                close()
                            }
                        }) {
                            Text(when (decision) {
                                Decision.Session -> approval.sessionLabel
                                Decision.Always -> Approval.ALWAYS
                                else -> "今回だけ許可"
                            })
                        }
                }
            }
            // Below the others: beside them, a long label would lie over it.
            TextButton(enabled = mac.online && !mac.busy, onClick = {
                mac.answer(session, approval, Decision.Deny, seen, false, instruction)
                close()
            }) { Text(if (instruction.isBlank()) "拒否" else "拒否して指示を送る") }
        }
    })
}
