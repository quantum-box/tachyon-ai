package com.quantumbox.tachyonai

import androidx.annotation.DrawableRes
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import org.json.JSONObject

internal class RowAction(val label: String, @param:DrawableRes val icon: Int?, val enabled: Boolean = true,
                         val destructive: Boolean = false, val run: () -> Unit)

internal fun macActions(work: Workspace, mac: MacController, row: JSONObject, archived: Boolean): List<RowAction> {
    if (!mac.supportsArchive) return listOf(
        RowAction("コンピュータの pi-remote を更新すると、削除とアーカイブができます", null, enabled = false) {})
    val id = row.getString("id")
    val idle = row.optString("state") !in listOf("running", "waiting")
    val failed = { text: String -> work.failure = text }
    return buildList {
        add(RowAction(if (archived) "一覧に戻す" else "アーカイブ", if (archived) R.drawable.ic_unarchive else R.drawable.ic_archive,
            archived || idle) { mac.setArchived(id, !archived, failed) })
        // The worker on the Mac goes on using the conversation of a Bot.
        if (MacBotWork.from(row) == null) add(RowAction("削除", null, idle && !row.optBoolean("in_terminal"), destructive = true) {
            work.deleting = Workspace.Deletion(macTitle(row)) { mac.delete(id, failed) }
        })
    }
}

private fun macTitle(row: JSONObject) =
    visible(row.optString("title").ifBlank { "名前のないセッション" }).replace(Regex("\\s+"), " ").trim()

@Composable
internal fun RowMenu(actions: List<RowAction>, open: Boolean, close: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    DropdownMenu(open, close) {
        for (action in actions) DropdownMenuItem(
            text = { Text(action.label) }, enabled = action.enabled, onClick = { close(); action.run() },
            leadingIcon = {
                if (action.destructive) Icon(Icons.Default.Delete, null, Modifier.size(20.dp))
                else action.icon?.let { Glyph(it, size = 20.dp) }
            },
            colors = if (action.destructive) MenuDefaults.itemColors(textColor = colors.error, leadingIconColor = colors.error)
                else MenuDefaults.itemColors())
    }
}

/** The same actions as a long press in the list, in the header of a conversation. */
@Composable
internal fun SessionMenuButton(actions: List<RowAction>, enabled: Boolean) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { open = true }, enabled = enabled && actions.isNotEmpty()) {
            Icon(Icons.Default.MoreVert, "会話の操作")
        }
        RowMenu(actions, open) { open = false }
    }
}

/** What the open conversation allows now. Empty until the lists of the computer have it. */
internal fun macActions(work: Workspace, mac: MacController, session: MacSession): List<RowAction> {
    fun List<JSONObject>.own() = find { it.optString("id") == session.id }
    val listed = mac.sessions.own()
    val row = listed ?: mac.archived.orEmpty().own() ?: return emptyList()
    // The conversation hears first of its own state.
    return macActions(work, mac, JSONObject(row.toString()).put("state", session.state), archived = listed == null)
}

internal fun cloudArchiveAction(session: CloudSession, archive: (CloudSession) -> Unit) =
    RowAction("アーカイブ", R.drawable.ic_archive, !session.latest.active) { archive(session) }

@Composable
internal fun RemovalDialogs(work: Workspace) {
    work.deleting?.let { deletion ->
        AlertDialog(onDismissRequest = { work.deleting = null },
            title = { Text("「${deletion.title}」を削除しますか？", maxLines = 4, overflow = TextOverflow.Ellipsis) },
            text = { Text("コンピュータに保存された会話の記録を消します。元に戻せません。作業フォルダやコードは消えません。") },
            confirmButton = {
                TextButton(onClick = { work.deleting = null; deletion.run() },
                    colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)) { Text("削除する") }
            },
            dismissButton = { TextButton(onClick = { work.deleting = null }) { Text("キャンセル") } })
    }
    work.failure?.let { text ->
        AlertDialog(onDismissRequest = { work.failure = null }, title = { Text("操作できませんでした") }, text = { Text(text) },
            confirmButton = { TextButton(onClick = { work.failure = null }) { Text("閉じる") } })
    }
}

@Composable
internal fun ColumnScope.WorkspaceArchive(chat: Chat, work: Workspace, cloud: WorkspaceCloud?, back: () -> Unit,
                                          restoreCloud: (CloudSession) -> Unit) {
    val colors = MaterialTheme.colorScheme
    val macs = work.computers.values.filter { it.online && it.supportsArchive }.sortedBy { it.active?.name }
    val busy = macs.any { it.busy }
    var round by remember { mutableIntStateOf(0) }
    val problems = remember { mutableStateMapOf<String, String>() }
    var loading by remember { mutableStateOf(true) }
    LaunchedEffect(round, macs.map { it.active?.id }) {
        loading = true
        for (mac in macs) {
            val id = mac.active?.id ?: continue
            val problem = mac.loadArchived()
            if (problem == null) problems.remove(id) else problems[id] = problem
        }
        loading = false
    }
    LaunchedEffect(round) { cloudRefresh(chat, cloud) }
    var more by remember { mutableStateOf(false) }
    LaunchedEffect(more) { if (more) { cloudRefresh(chat, cloud, true); more = false } }
    MobileHeader("アーカイブ済み", leading = { ScreenBack(back) }, trailing = {
        MobileIcon(!loading && cloud?.loading != true, { round++ }) { Icon(Icons.Default.Refresh, "アーカイブ済みを更新") }
    })
    if (loading || cloud?.loading == true) LinearProgressIndicator(Modifier.fillMaxWidth())
    LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = PaddingValues(vertical = 16.dp)) {
        for (mac in macs) {
            val host = mac.active ?: continue
            val rows = mac.archived.orEmpty()
            if (rows.isNotEmpty()) item { PlaceHeading(R.drawable.ic_mac, visible(host.name)) }
            items(rows, key = { host.id + "\n" + it.optString("id") }) { row ->
                ArchivedRow(macTitle(row), visible(row.optString("folder_name")), !busy,
                    macActions(work, mac, row, archived = true)) { work.selected = mac; mac.open(row.getString("id")) }
            }
            problems[host.id]?.let { item { Text(it, color = colors.onSurfaceVariant) } }
        }
        if (cloud != null) {
            if (cloud.sessions.isNotEmpty()) item { PlaceHeading(R.drawable.ic_layers, "クラウド") }
            // A cloud session has to be restored before it can be opened.
            items(cloud.sessions, key = { "cloud\n" + it.latest.key }) { session ->
                ArchivedRow(visible(session.title), session.repo.orEmpty(), !busy,
                    listOf(RowAction("一覧に戻す", R.drawable.ic_unarchive) { restoreCloud(session) }), null)
            }
            if (cloud.cursor != null) item { TextButton(onClick = { more = true }, enabled = !cloud.loading) { Text("さらに読み込む") } }
            cloud.error?.let { item { Text(it, color = colors.onSurfaceVariant) } }
        }
        if (!loading && cloud?.loading != true && cloud?.sessions.isNullOrEmpty() && macs.all { it.archived.isNullOrEmpty() }) item {
            Column(Modifier.fillMaxWidth().padding(vertical = 34.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Emblem(R.drawable.ic_archive, size = 54.dp)
                Text("アーカイブした会話はありません", Modifier.padding(top = 14.dp), fontWeight = FontWeight.SemiBold)
                Text("Workspace の一覧で会話を長押しするか、会話の右上の「︙」から、アーカイブや削除ができます。", Modifier.padding(top = 6.dp),
                    color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
            }
        }
    }
}

private suspend fun cloudRefresh(chat: Chat, cloud: WorkspaceCloud?, more: Boolean = false) {
    try { cloud?.refresh(more) } catch (_: AuthExpired) { chat.expire() }
}

@Composable
internal fun PlaceHeading(@DrawableRes icon: Int, text: String) {
    Row(Modifier.fillMaxWidth().padding(top = 10.dp).heightIn(min = 48.dp).semantics(mergeDescendants = true) { heading() },
        verticalAlignment = Alignment.CenterVertically) {
        Glyph(icon, size = 22.dp)
        Text(text, Modifier.padding(start = 12.dp), fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** The first action restores the session and has its own button. A long press opens all of them. */
@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
private fun ArchivedRow(title: String, detail: String, enabled: Boolean, actions: List<RowAction>, open: (() -> Unit)?) {
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp), verticalAlignment = Alignment.CenterVertically) {
        val press = Modifier.combinedClickable(enabled = enabled, onLongClickLabel = "一覧に戻す、削除",
            onLongClick = { menu = true }, onClick = open ?: { menu = true })
        Column(Modifier.weight(1f).then(press).padding(start = 34.dp, end = 8.dp, top = 6.dp, bottom = 6.dp)) {
            RowMenu(actions, menu) { menu = false }
            Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (detail.isNotEmpty()) Text(detail, maxLines = 1, overflow = TextOverflow.Ellipsis,
                color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
        }
        TextButton(enabled = enabled, onClick = actions.first().run,
            modifier = Modifier.semantics { contentDescription = "$title を一覧に戻す" }) { Text("戻す") }
    }
}
