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
import kotlinx.coroutines.delay

@Composable
internal fun ColumnScope.WorkspaceHome(chat: Chat, work: Workspace, cloud: WorkspaceCloud?,
                                       refresh: () -> Unit, more: () -> Unit) {
    val directory = work.directory
    val colors = MaterialTheme.colorScheme
    val filter = work.filter
    val includeCloud = filter == null || filter == Place.Cloud
    val hosts = directory.hosts.orEmpty().filter { it.paired && directory.enabled }
    val visibleHosts = hosts.filter { filter == null || filter == Place.Mac(it.id) }
    val computers = visibleHosts.mapNotNull { work.computers[it.id] }
    val available = computers.filter { it.online && it.supportsAiReview && it.folders.isNotEmpty() }
    val canCloud = includeCloud && cloud?.permissions?.canStart == true
    var choose by remember { mutableStateOf(false) }
    val busy = directory.busy || work.computers.values.any { it.busy }
    fun start(mac: MacController, folder: String? = null) {
        choose = false
        if (folder != null) mac.draftFolder = folder
        work.selected = mac
        mac.creating = true
    }
    val polling = includeCloud && cloud?.sessions?.any { it.latest.active } == true
    LaunchedEffect(polling) {
        while (polling) {
            delay(8000)
            try { cloud.refresh(polling = true) } catch (_: AuthExpired) { chat.expire(); break }
        }
    }
    MobileHeader("Workspace", if (chat.isDemo) "オフラインデモ" else chat.login.selected.name,
        leading = {
            MobileIcon(action = { work.management = true }) { Glyph(R.drawable.ic_mac, "コンピュータを管理", 24.dp) }
        }, trailing = {
            MobileIcon(!busy && cloud?.loading != true, refresh) { Icon(Icons.Default.Refresh, "作業を更新") }
        })
    LazyRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp),
        contentPadding = PaddingValues(vertical = 8.dp)) {
        item { FilterChip(selected = filter == null, onClick = { work.filter = null }, label = { Text("すべて") }) }
        item { FilterChip(selected = filter == Place.Cloud, onClick = { work.filter = Place.Cloud },
            label = { Text("クラウド") }, leadingIcon = { Glyph(R.drawable.ic_layers, size = 17.dp) }) }
        items(hosts, key = { it.id }) { host ->
            FilterChip(selected = filter == Place.Mac(host.id), onClick = { work.filter = Place.Mac(host.id) },
                label = { Text(visible(host.name), maxLines = 1) }, leadingIcon = { Glyph(R.drawable.ic_mac, size = 17.dp) })
        }
    }
    SearchField(work.search, "セッションを検索") { work.search = it }
    if (includeCloud && cloud?.loading == true) LinearProgressIndicator(Modifier.fillMaxWidth())
    val query = work.search.trim()
    val list = rememberLazyListState()
    LaunchedEffect(filter, query) { list.scrollToItem(0) }
    LazyColumn(Modifier.weight(1f).fillMaxWidth(), state = list, contentPadding = PaddingValues(vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp)) {
        item {
            Text("プロジェクト", Modifier.padding(vertical = 8.dp), fontWeight = FontWeight.Bold, fontSize = 16.sp)
        }
        var count = 0
        if (filter != Place.Cloud) directory.problem?.let { item { Text(it, color = colors.error) } }
        for (mac in computers) {
            val host = mac.active ?: continue
            if (!mac.online) {
                item {
                    Text(visible(host.name), fontWeight = FontWeight.SemiBold)
                    if (mac.problem == null) Text("Mac に接続中…", color = colors.onSurfaceVariant)
                    else {
                        Text(mac.problem.orEmpty(), color = colors.error)
                        OutlinedButton(onClick = { mac.connect(host) }) { Text("再接続") }
                    }
                }
                continue
            }
            item {
                Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Glyph(R.drawable.ic_mac, size = 18.dp, tint = colors.onSurfaceVariant)
                    Text(visible(host.name), Modifier.weight(1f).padding(horizontal = 8.dp), maxLines = 1,
                        overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
                    mac.power?.let { Text(it.description, color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodySmall) }
                }
                mac.problem?.let { Text(it, color = colors.error) }
                if (!mac.supportsAiReview) Text("新規作成には Mac の pi-remote を更新してください。",
                    style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
            }
            val groups = mac.sessions.filter {
                it.optString("title").contains(query, true) || it.optString("folder_name").contains(query, true)
            }.groupBy { it.optString("folder") }
            for ((path, sessions) in groups) {
                count += sessions.size
                val name = sessions.first().optString("folder_name").ifBlank { path.substringAfterLast('/').ifBlank { "その他" } }
                val ambiguous = groups.values.count { it.first().optString("folder_name") == name } > 1
                val canStart = mac.supportsAiReview && mac.folders.any { it.optString("path") == path }
                item {
                    ProjectHeader(visible(name), if (ambiguous) visible(path) else null,
                        if (!busy && canStart) ({ start(mac, path) }) else null)
                }
                items(sessions.sortedByDescending { it.optLong("updated_at") }) { row ->
                    SessionRow(visible(row.optString("title").ifBlank { "名前のないセッション" }),
                        MacBotWork.from(row) != null, !busy, { SessionState(row.optString("state")) }) {
                        work.selected = mac
                        mac.open(row.getString("id"))
                    }
                }
            }
        }
        if (includeCloud && cloud != null) {
            val groups = cloud.sessions.filter { it.title.contains(query, true) || it.repo.orEmpty().contains(query, true) }
                .groupBy { it.repo }
            for ((repo, sessions) in groups) {
                count += sessions.size
                item { ProjectHeader(repo?.substringAfterLast('/') ?: "クラウド", listOfNotNull("クラウド", repo).joinToString(" · ")) }
                items(sessions) { session ->
                    SessionRow(visible(session.title), false, !busy, { CloudStatus(session.latest) }) {
                        work.cloudKey = session.latest.key
                    }
                }
            }
            if (cloud.cursor != null) item { TextButton(onClick = more, enabled = !cloud.loading) { Text("さらに読み込む") } }
            cloud.error?.let { item { Text(it, color = colors.onSurfaceVariant) } }
        }
        if (count == 0 && !directory.busy && cloud?.loading != true && computers.none { !it.online && it.problem == null }) item {
            Column(Modifier.fillMaxWidth().padding(vertical = 34.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Emblem(R.drawable.ic_layers, size = 54.dp)
                Text(when {
                    query.isNotEmpty() -> "一致するセッションはありません"
                    chat.isDemo && filter == Place.Cloud -> "クラウドの作業にはログインが必要です。"
                    else -> "まだセッションがありません"
                }, Modifier.padding(vertical = 14.dp), color = colors.onSurfaceVariant)
                if (query.isEmpty() && filter != Place.Cloud && directory.enabled && hosts.isEmpty()) {
                    OutlinedButton(onClick = { work.management = true }) { Text("Mac を登録") }
                }
            }
        }
    }
    if (available.isNotEmpty() || canCloud) {
        Button(enabled = !busy, modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp), onClick = {
            when {
                available.size == 1 && !canCloud -> start(available.single())
                available.isEmpty() && canCloud -> work.newCloud = true
                else -> choose = true
            }
        }) {
            Icon(Icons.Default.Add, null)
            Text("新規作成", Modifier.padding(start = 8.dp), fontWeight = FontWeight.SemiBold)
        }
    }
    if (choose) AlertDialog(onDismissRequest = { choose = false }, title = { Text("作業先を選択") },
        text = {
            LazyColumn {
                if (canCloud) item { TextButton(onClick = { choose = false; work.newCloud = true }) { Text("クラウド") } }
                items(available) { mac ->
                    TextButton(onClick = { start(mac) }) { Text(visible(mac.active?.name ?: "Mac")) }
                }
            }
        }, confirmButton = { TextButton(onClick = { choose = false }) { Text("閉じる") } })
}

@Composable
private fun ProjectHeader(name: String, path: String?, start: (() -> Unit)? = null) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
        Glyph(R.drawable.ic_layers, size = 21.dp, tint = MaterialTheme.colorScheme.primary)
        Column(Modifier.weight(1f).padding(horizontal = 10.dp)) {
            Text(name, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (path != null) Text(path, color = MaterialTheme.colorScheme.onSurfaceVariant,
                style = MaterialTheme.typography.bodySmall, maxLines = 2, overflow = TextOverflow.MiddleEllipsis)
        }
        if (start != null) IconButton(onClick = start) { Glyph(R.drawable.ic_chat, "$name で新しいセッション", 20.dp) }
    }
}

@Composable
private fun SessionRow(title: String, bot: Boolean, enabled: Boolean, state: @Composable () -> Unit, open: () -> Unit) {
    Surface(onClick = open, enabled = enabled, shape = RoundedCornerShape(17.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Column(Modifier.weight(1f)) {
                Text(title, maxLines = 2, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Medium)
                if (bot) BotLabel()
            }
            state()
            Glyph(R.drawable.ic_next, size = 14.dp, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
