package com.quantumbox.tachyonai

import android.content.Context
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import kotlinx.coroutines.delay
import org.json.JSONObject

@Composable
internal fun ColumnScope.WorkspaceHome(chat: Chat, work: Workspace, cloud: WorkspaceCloud?,
                                       refresh: () -> Unit, more: () -> Unit, archiveCloud: (CloudSession) -> Unit) {
    val directory = work.directory
    val colors = MaterialTheme.colorScheme
    val filter = work.filter
    val includeCloud = filter == null || filter == Place.Cloud
    val hosts = directory.hosts.orEmpty().filter { it.paired && directory.enabled }
    val visibleHosts = hosts.filter { filter == null || filter == Place.Mac(it.id) }
    val computers = visibleHosts.mapNotNull { work.computers[it.id] }
    val available = computers.filter { it.online && it.supportsAiReview && it.folders.isNotEmpty() }
    val canCloud = includeCloud && cloud?.permissions?.canStart == true
    val busy = directory.busy || work.computers.values.any { it.busy }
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
    /** Projects that show every session, and whether the temporary folders do. */
    var expanded by remember { mutableStateOf(emptySet<String>()) }
    var showTemporary by remember { mutableStateOf(false) }
    val context = LocalContext.current
    /** Projects whose sessions are folded away. */
    var closed by remember { mutableStateOf(closedProjects(context)) }
    val list = rememberLazyListState()
    LaunchedEffect(filter, query) { list.scrollToItem(0) }
    LazyColumn(Modifier.weight(1f).fillMaxWidth(), state = list, contentPadding = PaddingValues(vertical = 16.dp)) {
        item {
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("プロジェクト", Modifier.weight(1f).semantics { heading() }, color = colors.onSurfaceVariant,
                    fontWeight = FontWeight.Medium, style = MaterialTheme.typography.bodyMedium)
                if (cloud?.permissions != null || work.computers.values.any { it.supportsArchive }) {
                    IconButton(onClick = { work.archive = true }) {
                        Glyph(R.drawable.ic_archive, "アーカイブ済み", 20.dp, colors.onSurfaceVariant)
                    }
                }
                if (work.computers.values.any { it.supportsAllowAlways }) IconButton(onClick = { work.allowed = true }) {
                    Glyph(R.drawable.ic_shield, "常に許可したコマンド", 20.dp, colors.onSurfaceVariant)
                }
                if (work.computers.values.any { it.supportsUsage }) IconButton(onClick = { work.usage = true }) {
                    Glyph(R.drawable.ic_usage, "AI の利用枠", 20.dp, colors.onSurfaceVariant)
                }
            }
        }
        var count = 0
        if (filter != Place.Cloud) directory.problem?.let { item { Text(it, color = colors.error) } }
        for (mac in computers) {
            val host = mac.active ?: continue
            if (!mac.online) item {
                Text(visible(host.name), fontWeight = FontWeight.SemiBold)
                if (mac.problem == null) Text("コンピュータに接続中…", color = colors.onSurfaceVariant)
                else {
                    Text(mac.problem.orEmpty(), color = colors.error)
                    OutlinedButton(onClick = { mac.connect(host) }) { Text("再接続") }
                }
            } else if (mac.problem != null || !mac.supportsAiReview || (filter != null && mac.power != null)) item {
                mac.problem?.let { Text(it, color = colors.error) }
                if (!mac.supportsAiReview) Text("新規作成にはコンピュータの pi-remote を更新してください。",
                    style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
                if (filter != null) mac.power?.let {
                    Text(it.description, color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                }
            }
        }
        fun show(project: WorkProject, note: String?) {
            val all = query.isNotEmpty() || project.key in expanded
            // A search looks into the folded ones too.
            val open = query.isNotEmpty() || project.key !in closed
            // A session that is working is never behind "もっと見る".
            val rows = if (!open) emptyList() else project.rows.filterIndexed { index, row -> all || index < FEW || row.active }
            item(key = project.key) {
                ProjectHeader(project.name, note, open, project.rows.takeIf { !open }?.let { rows ->
                    rows.find { it.mark == Mark.Waiting }?.mark ?: rows.find { it.active }?.mark
                }, toggle = {
                    closed = if (open) closed + project.key else closed - project.key
                    closedProjects(context, closed)
                }.takeIf { query.isEmpty() }, start = project.start?.takeIf { !busy })
            }
            items(rows, key = { project.key + "\n" + it.id }) { SessionRow(it, !busy, project.several) }
            if (open && query.isEmpty() && (rows.size < project.rows.size || (all && project.rows.size > FEW))) {
                item(key = project.key + "\nmore") {
                    TextButton(onClick = { expanded = if (all) expanded - project.key else expanded + project.key },
                        modifier = Modifier.padding(start = 24.dp)) {
                        Text(if (all) "少なく表示" else "もっと見る", color = colors.onSurfaceVariant)
                    }
                }
            }
        }
        val places = buildList {
            for (mac in computers.filter { it.online }) {
                val host = mac.active ?: continue
                mac.sessions.groupBy { it.optString("folder") }.forEach { (path, sessions) ->
                    val name = sessions.first().optString("folder_name").ifBlank { path.substringAfterLast('/').ifBlank { "その他" } }
                    val canStart = mac.supportsAiReview && mac.folders.any { it.optString("path") == path }
                    add(WorkPlace(host.id, visible(name), visible(host.name), path,
                        // Left out by older computers, and when the folder is gone.
                        sessions.firstNotNullOfOrNull { row -> row.opt("repository") as? String },
                        sessions.sortedByDescending { it.optLong("updated_at") }.map { row ->
                            val id = row.getString("id")
                            WorkRow("${host.id}\n$id", visible(row.optString("title").ifBlank { "名前のないセッション" }).oneLine(),
                                when (row.optString("state")) { "waiting" -> Mark.Waiting; "running" -> Mark.Running; else -> null },
                                MacBotWork.from(row) != null, row.optBoolean("worktree"), WorkAgent.of(row), row.optLong("updated_at"), visible(host.name),
                                macActions(work, mac, row, archived = false)) { work.selected = mac; mac.open(id) }
                        }, if (canStart) ({ work.begin(Place.Mac(host.id), folder = path) }) else null,
                        sessions.any { it.optBoolean("worktree") }))
                }
            }
            if (includeCloud) cloud?.sessions.orEmpty().groupBy { it.repo }.forEach { (repo, sessions) ->
                add(WorkPlace("cloud", repo?.substringAfterLast('/') ?: "クラウド", "クラウド", repo.orEmpty(),
                    repo.orEmpty().removeSuffix(".git"),
                    sessions.map { session ->
                        WorkRow(session.latest.key, visible(session.title).oneLine(),
                            if (session.latest.active) Mark.Running else if (session.latest.status == "failed") Mark.Failed else null,
                            false, false, WorkAgent.of(session.latest.agent), runCatching { java.time.Instant.parse(session.latest.updated).toEpochMilli() }.getOrDefault(0),
                            "クラウド", listOf(cloudArchiveAction(session, archiveCloud))) {
                            work.cloudKey = session.latest.key
                        }
                    }, if (canCloud && repo != null) ({
                        // It has run there before, and the server checks the access again.
                        work.begin(Place.Cloud, repo = CloudRepo("https://github.com/$repo",
                            sessions.firstNotNullOfOrNull { it.branch }.orEmpty(), privateRepo = false))
                    }) else null))
            }
        }
        // Left by scripts and checks. One that is working stays with the others.
        val (cleared, lasting) = places.partition { temporaryFolder(it.path) && it.rows.none(WorkRow::active) }
        fun found(projects: List<WorkProject>) = projects.mapNotNull { project ->
            if (project.name.contains(query, true)) project
            else project.rows.filter { it.title.contains(query, true) }.takeIf { it.isNotEmpty() }?.let { project.copy(rows = it) }
        }.sortedByDescending { it.updated }
        val kept = found(groupKeys(lasting).zip(lasting).groupBy({ it.first }, { it.second }).map { (key, same) -> project(key, same) })
        // A folder of its own each, as they say nothing about a project.
        val temporary = found(cleared.map { project("temporary\n${it.id}\n${it.path}", listOf(it)) })
        count = (kept + temporary).sumOf { it.rows.size }
        for (project in kept) {
            val same = kept.filter { it.name == project.name }
            show(project, when {
                same.size < 2 -> null
                project.owner != null -> project.owner
                same.count { it.place.computer == project.place.computer } < 2 -> project.place.computer
                else -> visible(project.place.path.substringBeforeLast('/', "").substringAfterLast('/'))
            })
        }
        if (temporary.isNotEmpty()) {
            val open = showTemporary || query.isNotEmpty()
            item(key = "temporary") { TemporaryHeader(temporary.size, open) { showTemporary = !showTemporary } }
            if (open) temporary.forEach { show(it, null) }
        }
        if (includeCloud && cloud != null) {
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
                    OutlinedButton(onClick = { work.management = true }) { Text("コンピュータを登録") }
                }
            }
        }
    }
    if (available.isNotEmpty() || canCloud) {
        Surface(onClick = {
            // The one chosen last, or else the one used last. The next screen can switch to another.
            val kept = work.choices.place
            val mac = available.maxByOrNull { mac -> mac.sessions.maxOfOrNull { it.optLong("updated_at") } ?: 0 }
            work.begin(when {
                kept == Place.Cloud && canCloud && filter !is Place.Mac -> kept
                kept is Place.Mac && available.any { it.active?.id == kept.id } -> kept
                else -> mac?.active?.let { Place.Mac(it.id) } ?: Place.Cloud
            })
        }, enabled = !busy, modifier = Modifier.fillMaxWidth().semantics { role = Role.Button }, shape = RoundedCornerShape(26.dp),
            color = colors.surface, shadowElevation = 1.dp, border = BorderStroke(1.dp, colors.outlineVariant)) {
            Row(Modifier.heightIn(min = 52.dp).padding(horizontal = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.Add, null)
                Text("作業を依頼する", Modifier.padding(start = 12.dp), fontSize = 17.sp, color = colors.onSurfaceVariant)
            }
        }
    }
}

/** The computer of a new session, above the message bar. */
@Composable
internal fun PlacePicker(work: Workspace, current: Place, canCloud: Boolean, enabled: Boolean) {
    var open by remember { mutableStateOf(false) }
    val macs = work.computers.values.filter { it.online && it.supportsAiReview && it.folders.isNotEmpty() }.mapNotNull { it.active }
    val name = (current as? Place.Mac)?.let { place -> macs.find { it.id == place.id }?.name ?: "コンピュータ" } ?: "クラウド"
    Box {
        Picker(Modifier.widthIn(max = 220.dp), if (current == Place.Cloud) R.drawable.ic_layers else R.drawable.ic_mac, visible(name), "コンピュータ", enabled, true) { open = true }
        DropdownMenu(open, { open = false }, shape = RoundedCornerShape(18.dp), containerColor = MaterialTheme.colorScheme.surface) {
            fun choose(place: Place) {
                open = false
                if (place == current) return
                work.choices = work.choices.copy(place = place)
                work.begin(place)
            }
            for (mac in macs) {
                val place = Place.Mac(mac.id)
                DropdownMenuItem({ Text(visible(mac.name)) }, { choose(place) }, leadingIcon = { Glyph(R.drawable.ic_mac) },
                    trailingIcon = { if (place == current) Icon(Icons.Default.Check, "選択中") })
            }
            if (canCloud) DropdownMenuItem({ Text("クラウド") }, { choose(Place.Cloud) }, leadingIcon = { Glyph(R.drawable.ic_layers) },
                trailingIcon = { if (current == Place.Cloud) Icon(Icons.Default.Check, "選択中") })
        }
    }
}

/** Sessions of a project before "もっと見る". */
private const val FEW = 5

private enum class Mark(val label: String) { Running("実行中"), Waiting("確認待ち"), Failed("失敗") }

/** The program that does the work of a session. */
internal enum class WorkAgent(val word: String, val label: String, val icon: Int, val colored: Boolean = true) {
    Pi("pi", "pi-rs", R.drawable.ic_agent_pi, colored = false),
    ClaudeCode("claude-code", "Claude Code", R.drawable.ic_agent_claude),
    Codex("codex", "Codex", R.drawable.ic_agent_codex),
    Antigravity("antigravity", "Antigravity", R.drawable.ic_agent_antigravity);

    companion object {
        /** Null for one that this version does not know. */
        fun of(word: String?) = entries.find { it.word == word }
        /** A computer leaves it out for pi-rs. */
        fun of(session: JSONObject) = of(session.stringOrNull("agent") ?: Pi.word)
        /** An agent offers its models under its own name. pi-rs has those of every other provider. */
        fun of(model: MacModel) = of(model.provider) ?: Pi
        val cloud = listOf(Pi, Codex)
        /**
         * Whether the list of a new session with [agent] has this model. Antigravity's sign-in only works in its
         * own program, so pi-rs has none of its models. They come in the list of pi-rs too, and choosing one
         * changes the agent.
         */
        fun offers(agent: WorkAgent, model: MacModel) = of(model).let { it == agent || agent == Pi && it == Antigravity }
    }
}

@Composable
internal fun AgentPicker(current: WorkAgent, agents: List<WorkAgent>, enabled: Boolean, choose: (WorkAgent) -> Unit) {
    val colors = MaterialTheme.colorScheme
    val tint = { agent: WorkAgent -> if (agent.colored) Color.Unspecified else colors.onSurfaceVariant }
    var open by remember { mutableStateOf(false) }
    Box {
        Picker(Modifier.widthIn(max = 220.dp), current.icon, current.label, "エージェント", enabled, true, tint(current)) { open = true }
        DropdownMenu(open, { open = false }, shape = RoundedCornerShape(18.dp), containerColor = colors.surface) {
            for (agent in agents) DropdownMenuItem({ Text(agent.label) }, { open = false; choose(agent) },
                leadingIcon = { Glyph(agent.icon, size = 18.dp, tint = tint(agent)) },
                trailingIcon = { if (agent == current) Icon(Icons.Default.Check, "選択中") })
        }
    }
}

private class WorkRow(val id: String, val title: String, val mark: Mark?, val bot: Boolean, val worktree: Boolean, val agent: WorkAgent?,
                      val updated: Long, val computer: String, val actions: List<RowAction>, val open: () -> Unit) {
    val active get() = mark == Mark.Running || mark == Mark.Waiting
}

/**
 * Where sessions of a project run: a folder on a computer, or a repository in the cloud.
 * [repository] is `owner/name`, empty without one, and null when an older computer does not say.
 */
internal open class ProjectPlace(val id: String, val name: String, val path: String, val repository: String?)

private class WorkPlace(id: String, name: String, val computer: String, path: String, repository: String?,
                        val rows: List<WorkRow>, val start: (() -> Unit)?, val worktree: Boolean = false) : ProjectPlace(id, name, path, repository) {
    val updated get() = rows.maxOf { it.updated }
}

/** One repository, whichever folders and computers work on it. [start] is in the one used last, and in a worktree only without another. */
private data class WorkProject(val key: String, val name: String, val owner: String?, val place: WorkPlace,
                               val several: Boolean, val updated: Long, val rows: List<WorkRow>, val start: (() -> Unit)?)

private fun project(key: String, places: List<WorkPlace>): WorkProject {
    val latest = places.sortedByDescending { it.updated }
    val repository = latest.firstNotNullOfOrNull { place -> place.repository?.takeIf { it.isNotEmpty() } }
    return WorkProject(key, visible(repository?.substringAfterLast('/') ?: latest.first().name),
        repository?.substringBeforeLast('/', "")?.let(::visible), latest.first(), places.distinctBy { it.id }.size > 1,
        latest.first().updated, places.flatMap { it.rows }.sortedByDescending { it.updated }, latest.sortedBy { it.worktree }.firstNotNullOfOrNull { it.start })
}

/**
 * A key for each place. Places of one repository share it on every computer.
 * One that does not say its repository goes by the name of its folder.
 */
internal fun groupKeys(places: List<ProjectPlace>): List<String> {
    val known = places.mapNotNull { it.repository?.lowercase() }.filter { it.isNotEmpty() }.toSet()
    return places.map { place ->
        val repository = place.repository?.lowercase()
        val name = place.name.lowercase()
        when {
            repository == null -> known.filter { it.substringAfterLast('/') == name }.singleOrNull()
                ?.let { "repository\n$it" } ?: "name\n$name"
            repository.isEmpty() -> "folder\n${place.id}\n${place.path}"
            else -> "repository\n$repository"
        }
    }
}

private fun String.oneLine() = replace(Regex("\\s+"), " ").trim()

/** Folders that the system clears by itself. Scripts and checks leave sessions there. */
internal fun temporaryFolder(path: String): Boolean {
    val plain = if (path.startsWith("/private/")) path.removePrefix("/private") else path
    return listOf("/tmp", "/var/tmp", "/var/folders").any { plain == it || plain.startsWith("$it/") }
}

private fun folds(context: Context) = context.getSharedPreferences("workspace-home", Context.MODE_PRIVATE)
private fun closedProjects(context: Context) = folds(context).getStringSet("closed", null).orEmpty().toSet()
private fun closedProjects(context: Context, keys: Set<String>) = folds(context).edit().putStringSet("closed", keys).apply()

/** [note] tells projects with the same name apart. [mark] is what goes on in a folded one. */
@Composable
private fun ProjectHeader(name: String, note: String?, open: Boolean, mark: Mark?, toggle: (() -> Unit)?, start: (() -> Unit)?) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    Row(Modifier.fillMaxWidth().padding(top = 10.dp).heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.weight(1f).heightIn(min = 48.dp).clip(RoundedCornerShape(12.dp))
            .clickable(enabled = toggle != null, onClickLabel = if (open) "閉じる" else "開く") { toggle?.invoke() }
            .semantics(mergeDescendants = true) {
                heading()
                stateDescription = listOfNotNull(if (open) "表示中" else "非表示", mark?.label).joinToString("、")
            }.padding(end = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Glyph(R.drawable.ic_folder, size = 22.dp, modifier = Modifier.padding(end = 4.dp))
            Text(name, Modifier.weight(1f, fill = false), fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (note != null) Text(note, color = muted, style = MaterialTheme.typography.bodySmall, maxLines = 1,
                overflow = TextOverflow.Ellipsis)
            Glyph(if (open) R.drawable.ic_down else R.drawable.ic_next, size = 12.dp, tint = muted)
            mark?.let { MarkIcon(it) }
        }
        if (start != null) IconButton(onClick = start) { Glyph(R.drawable.ic_pencil, "$name で新しいセッション", 20.dp, muted) }
    }
}

/** Says that a session works in a worktree, whose own name would say nothing. */
@Composable
internal fun WorktreeMark(description: String? = "worktree") =
    Glyph(R.drawable.ic_branch, description, 14.dp, MaterialTheme.colorScheme.onSurfaceVariant)

@Composable
private fun MarkIcon(mark: Mark) {
    val colors = MaterialTheme.colorScheme
    when (mark) {
        Mark.Running -> CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = colors.onSurfaceVariant)
        Mark.Waiting -> Glyph(R.drawable.ic_hand, size = 19.dp, tint = attention)
        Mark.Failed -> Icon(Icons.Default.Warning, null, Modifier.size(18.dp), colors.error)
    }
}

@Composable
private fun TemporaryHeader(count: Int, open: Boolean, toggle: () -> Unit) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    Row(Modifier.fillMaxWidth().padding(top = 10.dp).heightIn(min = 48.dp)
        .clickable(onClickLabel = if (open) "閉じる" else "開く", onClick = toggle), verticalAlignment = Alignment.CenterVertically) {
        Glyph(R.drawable.ic_folder, size = 22.dp, tint = muted)
        Text("一時フォルダ", Modifier.padding(horizontal = 12.dp), color = muted)
        Text("$count", color = muted, style = MaterialTheme.typography.bodySmall)
        Spacer(Modifier.weight(1f))
        Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
            Glyph(if (open) R.drawable.ic_down else R.drawable.ic_next, size = 14.dp, tint = muted)
        }
    }
}

/**
 * One line for each session. Its state is only a mark at the end of the line, its agent a small one under
 * the folder, where it takes no room from the title, and its actions open with a long press.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SessionRow(row: WorkRow, enabled: Boolean, showComputer: Boolean) {
    val colors = MaterialTheme.colorScheme
    val state = listOfNotNull(row.mark?.label, if (row.bot) "Botの依頼" else null, if (row.worktree) "worktree" else null, row.agent?.label,
        row.computer.takeIf { showComputer }).joinToString("、")
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clip(RoundedCornerShape(12.dp))
        .combinedClickable(enabled = enabled, onLongClickLabel = "アーカイブと削除", onLongClick = { menu = true }, onClick = row.open)
        .semantics { if (state.isNotEmpty()) stateDescription = state }, verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.width(34.dp)) {
            row.agent?.let { Glyph(it.icon, size = 13.dp,
                tint = if (it.colored) Color.Unspecified else colors.onSurfaceVariant,
                modifier = Modifier.padding(start = 4.5.dp)) }
        }
        RowMenu(row.actions, menu) { menu = false }
        Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Text(row.title, Modifier.weight(1f, fill = false), maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (row.worktree) WorktreeMark(null)
        }
        if (showComputer) Text(row.computer, Modifier.padding(start = 8.dp).widthIn(max = 92.dp).clearAndSetSemantics {},
            color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
            when {
                row.mark != null -> MarkIcon(row.mark)
                row.bot -> Glyph(R.drawable.ic_bot, size = 18.dp, tint = colors.onSurfaceVariant)
            }
        }
    }
}
