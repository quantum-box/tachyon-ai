package com.quantumbox.tachyonai

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalUriHandler
import kotlinx.coroutines.*

@Composable
internal fun CloudStatus(job: CloudJob) {
    val colors = MaterialTheme.colorScheme
    val tint = when {
        job.active -> colors.primary
        job.status == "failed" -> colors.error
        else -> colors.onSurfaceVariant
    }
    Text(job.state, Modifier.background(tint.copy(.10f), CircleShape).padding(horizontal = 12.dp, vertical = 5.dp),
        color = tint, style = MaterialTheme.typography.labelMedium)
}

@Composable
internal fun ColumnScope.CloudScreen(chat: Chat, cloud: WorkspaceCloud, work: Workspace, back: () -> Unit,
                                      archive: (CloudSession) -> Unit, verify: (() -> Unit) -> Unit) {
    val scope = rememberCoroutineScope()
    val session = cloud.sessions.find { it.latest.key == work.cloudKey }
    val latest = session?.latest
    val drafts = chat.workDrafts
    var busy by remember { mutableStateOf(false) }
    var warning by remember { mutableStateOf<String?>(null) }
    var notice by remember { mutableStateOf<String?>(null) }
    var revision by remember { mutableIntStateOf(0) }
    val enabled = !busy && !cloud.loading

    suspend fun refresh(polling: Boolean = false) {
        try {
            cloud.refresh(polling = polling)
            revision++
        } catch (_: AuthExpired) { chat.expire() }
    }

    fun confirm(label: String, operation: suspend () -> String?) {
        if (!enabled) return
        verify {
            if (scope.isActive && !busy) {
                busy = true
                notice = null
                scope.launch {
                    try {
                        val id = operation()
                        ensureActive()
                        notice = label
                        refresh()
                        if (id != null) {
                            val result = cloud.sessions.find { thread -> thread.turns.any { it.id == id } }
                            work.newCloud = false
                            work.cloudKey = result?.latest?.key
                        }
                    } catch (_: AuthExpired) {
                        chat.expire()
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        notice = "結果を確認できません。もう一度送信する前に、一覧を更新して状態を確認してください。"
                    } finally {
                        busy = false
                    }
                }
            }
        }
    }

    LaunchedEffect(latest?.id, latest?.active) {
        if (latest?.active == true) while (isActive) {
            delay(8000)
            if (!busy) refresh(polling = true)
        }
    }
    MobileHeader(if (work.newCloud) "新しいセッション" else visible(session?.title ?: "セッション"),
        listOfNotNull("クラウド", session?.repo, session?.branch).joinToString(" · "),
        leading = { ScreenBack(back) },
        trailing = {
            MobileIcon(enabled, { scope.launch { refresh() } }) { Icon(Icons.Default.Refresh, "クラウドを更新") }
            if (session != null) SessionMenuButton(listOf(cloudArchiveAction(session, archive)), enabled)
        })
    if (!enabled) LinearProgressIndicator(Modifier.fillMaxWidth())
    (notice ?: cloud.error)?.let { Text(it, Modifier.padding(vertical = 10.dp), style = MaterialTheme.typography.bodyMedium) }
    if (work.newCloud) {
        if (cloud.permissions?.canStart == true) NewCloud(chat, cloud, work, enabled, busy) { repo, branch, agent, text ->
            confirm("クラウドで作業を開始しました。") {
                cloud.submit(text, repo, branch, agent).also { if (drafts.cloud == text) drafts.cloud = "" }
            }
        } else Text("クラウドで新しい作業を始める権限がありません。")
        return
    }
    if (session == null || latest == null) {
        Text("セッションを表示できません。一覧に戻って更新してください。", Modifier.padding(20.dp))
        return
    }
    val list = rememberLazyListState(initialFirstVisibleItemIndex = session.turns.lastIndex)
    LazyColumn(Modifier.weight(1f), state = list, contentPadding = PaddingValues(vertical = 20.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp)) {
        items(session.turns, key = { it.id }) { job ->
            var turn by remember(job.id) { mutableStateOf<CloudTurn?>(null) }
            var failed by remember { mutableStateOf(false) }
            LaunchedEffect(job.id, job.updated, revision) {
                failed = false
                try {
                    turn = cloud.turn(job)
                } catch (_: AuthExpired) {
                    chat.expire()
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) { failed = true }
            }
            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                CloudStatus(job)
                MessageText(visible(turn?.prompt ?: job.prompt), true)
                turn?.let { detail ->
                    if (detail.answer.isNotBlank()) MessageText(visible(detail.answer), false)
                    detail.error?.let { SelectionContainer { Text(visible(it), color = MaterialTheme.colorScheme.error) } }
                    if (detail.submissionFailed) Text("PR を作成できませんでした。", color = MaterialTheme.colorScheme.error)
                    detail.pullRequest?.let { link ->
                        val uri = LocalUriHandler.current
                        OutlinedButton(onClick = { uri.openUri(link) }) { Text("変更を GitHub で確認") }
                    }
                }
                if (failed) Text("詳細を読み込めません。右上から再度お試しください。", color = MaterialTheme.colorScheme.error)
            }
        }
    }
    val text = drafts.followUps[latest.key].orEmpty()
    if (cloud.permissions?.cancel == true && latest.active) {
        OutlinedButton(onClick = { warning = "stop" }, enabled = enabled) { Text("作業を停止") }
    } else if (cloud.permissions?.create == true && latest.resumable) {
        OutlinedTextField(text, { drafts.followUps[latest.key] = it }, Modifier.fillMaxWidth(), maxLines = 6,
            label = { Text("追加の指示") }, enabled = !busy)
        Button(enabled = enabled && text.isNotBlank(), modifier = Modifier.fillMaxWidth().padding(vertical = 10.dp),
            onClick = { warning = "continue" }) { Text("作業を続ける") }
    }
    val stop = warning == "stop"
    if (warning != null) AlertDialog(onDismissRequest = { warning = null },
        title = { Text(if (stop) "作業を停止しますか？" else "元の設定で続けますか？") },
        text = { Text(if (stop) "クラウドで実行中の作業を停止します。"
            else "前の実行の設定により、コードのプッシュや PR の作成が行われることがあります。利用料が発生します。") },
        confirmButton = {
            TextButton(enabled = enabled, onClick = {
                warning = null
                if (stop) confirm("停止を依頼しました。") { cloud.cancel(latest); null }
                else confirm("続きの作業を依頼しました。") {
                    cloud.submit(text, resume = latest).also { if (drafts.followUps[latest.key] == text) drafts.followUps.remove(latest.key) }
                }
            }) { Text(if (stop) "停止" else "続ける") }
        }, dismissButton = { TextButton(onClick = { warning = null }) { Text("キャンセル") } })
}

/** The chat before its first message, like the one of a Mac. */
@Composable
private fun ColumnScope.NewCloud(chat: Chat, cloud: WorkspaceCloud, work: Workspace, enabled: Boolean, starting: Boolean,
                                 start: (CloudRepo, String, String, String) -> Unit) {
    val colors = MaterialTheme.colorScheme
    val focus = LocalFocusManager.current
    val selected = work.cloudRepo
    var branch by remember(selected) { mutableStateOf(selected?.branch.orEmpty()) }
    var naming by remember { mutableStateOf(false) }
    var agent by remember { mutableStateOf("pi") }
    var choosing by remember { mutableStateOf(false) }
    val drafts = chat.workDrafts
    Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(vertical = 22.dp),
        verticalArrangement = if (starting) Arrangement.Top else Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally) {
        if (starting) {
            MessageText(visible(drafts.cloud), true)
            Text("クラウドで始めています…", Modifier.align(Alignment.End).padding(top = 6.dp),
                style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
        } else Text("何を頼みますか？", fontSize = 20.sp, fontWeight = FontWeight.Bold)
    }
    Text("自動でプッシュや PR 作成は行いません。上限は20ターン、予算は10米ドルです。利用料が発生します。",
        Modifier.padding(vertical = 6.dp), style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        PlacePicker(work, Place.Cloud, canCloud = true, enabled)
        Picker(Modifier.weight(1f, fill = false), R.drawable.ic_folder, selected?.name?.substringAfterLast('/') ?: "リポジトリを選択",
            "リポジトリ", enabled, false) { choosing = true }
        if (selected != null) Picker(Modifier.weight(1f, fill = false), R.drawable.ic_diff, branch.ifBlank { "既定のブランチ" },
            "ブランチ", enabled, false) { naming = true }
    }
    val request = rememberOpeningFocus()
    Box(Modifier.padding(top = 4.dp, bottom = 10.dp)) {
        MessageBar(chat, if (starting) "" else drafts.cloud, { drafts.cloud = it }, "作業を依頼する", actionLabel = "クラウドで開始",
            enabled = enabled && selected != null && drafts.cloud.isNotBlank(),
            action = {
                focus.clearFocus()
                selected?.let { start(it, branch, agent, drafts.cloud) }
            },
            dictate = { text -> drafts.cloud = listOf(drafts.cloud, text).filter(String::isNotBlank).joinToString("\n") },
            voiceEnabled = enabled, request = request) {
            var open by remember { mutableStateOf(false) }
            Box {
                Picker(Modifier, R.drawable.ic_sparkles, if (agent == "pi") "Pi" else "Codex", "エージェント", enabled, true) { open = true }
                DropdownMenu(open, { open = false }, shape = RoundedCornerShape(18.dp), containerColor = colors.surface) {
                    for (name in listOf("pi", "codex")) DropdownMenuItem({ Text(if (name == "pi") "Pi" else "Codex") },
                        { agent = name; open = false }, trailingIcon = { if (name == agent) Icon(Icons.Default.Check, "選択中") })
                }
            }
        }
    }
    if (naming) AlertDialog(onDismissRequest = { naming = false }, title = { Text("ブランチ") },
        text = { OutlinedTextField(branch, { branch = it }, singleLine = true, label = { Text("既定のブランチ") }) },
        confirmButton = { TextButton(onClick = { naming = false }) { Text("完了") } })
    if (choosing) RepositoryDialog(cloud, chat::expire, { choosing = false }) {
        work.cloudRepo = it
        choosing = false
    }
}

@Composable
private fun RepositoryDialog(cloud: WorkspaceCloud, expire: () -> Unit, close: () -> Unit, choose: (CloudRepo) -> Unit) {
    var query by remember { mutableStateOf("") }
    var page by remember(query) { mutableIntStateOf(1) }
    var rows by remember(query) { mutableStateOf(emptyList<CloudRepo>()) }
    var more by remember(query) { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf(false) }
    LaunchedEffect(page, query) {
        busy = true
        error = false
        try {
            delay(300)
            val result = cloud.repositories(query, page)
            ensureActive()
            rows = (rows + result.first).distinctBy { it.url }
            more = result.second
        } catch (_: AuthExpired) {
            expire()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            error = true
        } finally { if (isActive) busy = false }
    }
    AlertDialog(onDismissRequest = close, title = { Text("リポジトリを選択") }, text = {
        Column {
            SearchField(query, "リポジトリを検索") { query = it }
            if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            if (error) Text("リポジトリを取得できませんでした。", color = MaterialTheme.colorScheme.error)
            else if (!busy && rows.isEmpty()) Text("利用できるリポジトリがありません。", Modifier.padding(14.dp))
            LazyColumn {
                items(rows, key = { it.url }) { repo ->
                    Text(repo.name, Modifier.fillMaxWidth().clickable { choose(repo) }.padding(vertical = 16.dp))
                }
                if (more && !error) item { TextButton(onClick = { page++ }, enabled = !busy) { Text("さらに読み込む") } }
            }
        }
    }, confirmButton = { TextButton(onClick = close) { Text("閉じる") } })
}
