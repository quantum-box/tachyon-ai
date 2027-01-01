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
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.ui.platform.LocalContext
import kotlinx.coroutines.*

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ChatModels(chat: Chat, close: () -> Unit) {
    var search by remember { mutableStateOf("") }
    val models = chat.models.filter { it.name.contains(search.trim(), true) || it.id.contains(search.trim(), true) }
    ModalBottomSheet(onDismissRequest = close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.padding(horizontal = 20.dp).imePadding()) {
            Text("モデルを選択", fontWeight = FontWeight.Bold, fontSize = 21.sp)
            Spacer(Modifier.height(16.dp))
            SearchField(search, "モデルを検索") { search = it }
            LazyColumn(Modifier.heightIn(max = 510.dp), contentPadding = PaddingValues(vertical = 12.dp)) {
                if (models.isEmpty()) item { Text("該当するモデルはありません。", Modifier.padding(16.dp)) }
                items(models) { model ->
                    val selected = chat.model?.id == model.id
                    Row(Modifier.fillMaxWidth().clickable { chat.choose(model); close() }.padding(vertical = 14.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Emblem(R.drawable.ic_sparkles, size = 38.dp)
                        Column(Modifier.weight(1f)) {
                            Text(model.name, fontWeight = FontWeight.SemiBold)
                            if (model.id != model.name) Text(model.id, style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (selected) Icon(Icons.Default.Check, "選択中", tint = MaterialTheme.colorScheme.primary)
                    }
                }
            }
        }
    }
}

@Composable
internal fun ProjectMenu(chat: Chat, search: String, close: () -> Unit) {
    var create by remember { mutableStateOf(false) }
    val book = chat.book
    val available = book.ready && !book.saving && chat.turn !is Turn.Streaming
    val projects = book.projects.filter { it.name.contains(search.trim(), ignoreCase = true) }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text("プロジェクト", Modifier.weight(1f), style = MaterialTheme.typography.titleSmall)
        IconButton(enabled = available, onClick = { create = true }) { Icon(Icons.Default.Add, "プロジェクトを作成") }
    }
    if (projects.isNotEmpty()) LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        items(projects, key = { it.id }) { project ->
            AssistChip(enabled = available, onClick = { chat.open(null, project.id); close() },
                leadingIcon = { Glyph(R.drawable.ic_layers, size = 18.dp) },
                label = { Text(project.name, Modifier.widthIn(max = 175.dp), maxLines = 1, overflow = TextOverflow.Ellipsis) })
        }
    }
    if (!book.ready) book.error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
    if (create) ProjectEditor(book, null, { create = false }) { project ->
        create = false
        chat.open(null, project?.id)
        close()
    }
}

@Composable
internal fun ProjectIntro(chat: Chat) {
    val project = chat.currentProject ?: return
    val colors = MaterialTheme.colorScheme
    var edit by remember(project.id) { mutableStateOf(false) }
    val threads = chat.visibleSessions.filter { it.projectId == project.id }
    LazyColumn(Modifier.fillMaxSize().padding(horizontal = 20.dp), contentPadding = PaddingValues(vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Surface(shape = RoundedCornerShape(24.dp), color = colors.surfaceContainerLow) {
                Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Emblem(R.drawable.ic_layers)
                        Text(project.name, Modifier.weight(1f).padding(horizontal = 12.dp), fontWeight = FontWeight.Bold, fontSize = 20.sp)
                        IconButton(onClick = { edit = true }) { Icon(Icons.Default.Settings, "プロジェクト設定") }
                    }
                    Text(project.instructions.ifBlank { "このプロジェクトの共通の指示やファイルを設定できます。" },
                        color = colors.onSurfaceVariant, maxLines = 4, overflow = TextOverflow.Ellipsis)
                    if (project.files.isNotEmpty()) {
                        Text("最初のメッセージに添付", style = MaterialTheme.typography.labelLarge)
                        project.files.forEach { file ->
                            val included = file in chat.activeFiles
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Glyph(R.drawable.ic_file, size = 18.dp)
                                Text(file.name, Modifier.weight(1f).padding(horizontal = 8.dp), maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                                TextButton(onClick = { chat.includeFile(file, !included) }) { Text(if (included) "外す" else "添付する") }
                            }
                        }
                    }
                }
            }
        }
        item { Text("チャット", Modifier.padding(top = 12.dp), fontWeight = FontWeight.Bold) }
        chat.archive.error?.let { item { Text(it, color = colors.error) } }
        if (threads.isEmpty()) item {
            Text("下の入力欄から最初の会話を始められます。", color = colors.onSurfaceVariant)
        }
        items(threads, key = { it.id }) { session ->
            ListItem(modifier = Modifier.clickable { chat.open(session) }, leadingContent = { Glyph(R.drawable.ic_new_message) },
                headlineContent = { Text(session.name, maxLines = 2, overflow = TextOverflow.Ellipsis) },
                trailingContent = { ArchiveAction(chat, session, archived = false) })
        }
        if (chat.hasOlderSessions) item {
            TextButton(onClick = chat::loadOlderSessions, enabled = !chat.loadingSessions) { Text("さらに前のチャットを読み込む") }
        }
    }
    if (edit) ProjectEditor(chat.book, project, { edit = false }) { saved ->
        edit = false
        if (saved == null) chat.open(null)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ProjectEditor(book: ProjectBook, original: ChatProject?, close: () -> Unit, done: (ChatProject?) -> Unit) {
    var project by remember { mutableStateOf(original ?: ChatProject()) }
    var removing by remember { mutableStateOf(false) }
    var reading by remember { mutableStateOf(false) }
    var fileError by remember { mutableStateOf<String?>(null) }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) scope.launch {
            reading = true
            fileError = null
            try {
                val file = withContext(Dispatchers.IO) { ProjectText.read(context, uri) }
                require(project.files.none { it.name == file.name })
                project = project.copy(files = project.files + file)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                fileError = "別の名前の UTF-8 テキストファイルを選んでください（256 KB 以内）。"
            } finally {
                reading = false
            }
        }
    }
    val enabled = !book.saving && !reading
    fun save(delete: Boolean) {
        scope.launch {
            val value = if (delete) original ?: return@launch else project.copy(name = project.name.trim())
            if (book.save(value, delete)) done(value.takeUnless { delete })
        }
    }
    ModalBottomSheet(onDismissRequest = { if (enabled) close() },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.fillMaxWidth().imePadding().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text(if (original == null) "新しいプロジェクト" else "プロジェクト設定", fontWeight = FontWeight.Bold, fontSize = 22.sp)
            OutlinedTextField(project.name, { if (it.length <= 100) project = project.copy(name = it) },
                Modifier.fillMaxWidth(), enabled = enabled, label = { Text("プロジェクト名") }, singleLine = true)
            OutlinedTextField(project.instructions, { if (it.length <= 8000) project = project.copy(instructions = it) },
                Modifier.fillMaxWidth(), enabled = enabled, label = { Text("共通の指示") }, minLines = 3, maxLines = 7)
            Text("指示とファイルはこの端末に保存します。指示は毎回、ファイルは新しい会話の最初に送信します。",
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            project.files.forEach { file ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(file.name, Modifier.weight(1f))
                    IconButton(enabled = enabled, onClick = { project = project.copy(files = project.files - file) }) {
                        Icon(Icons.Default.Close, file.name + "を削除")
                    }
                }
            }
            OutlinedButton(enabled = enabled && project.files.size < 4,
                onClick = { picker.launch(arrayOf("text/*", "application/json")) }) {
                Icon(Icons.Default.Add, null)
                Text("テキストファイルを追加（${project.files.size}/4）")
            }
            (fileError ?: book.error)?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            Button(onClick = { save(false) }, enabled = enabled && project.name.isNotBlank(), modifier = Modifier.fillMaxWidth()) {
                Text(if (original == null) "作成" else "保存")
            }
            if (original != null) TextButton(enabled = enabled, onClick = { removing = true }) {
                Text("プロジェクトを削除", color = MaterialTheme.colorScheme.error)
            }
            Spacer(Modifier.height(8.dp))
        }
    }
    if (removing) AlertDialog(onDismissRequest = { removing = false }, title = { Text("プロジェクトを削除しますか？") },
        text = { Text("この端末の共通の指示とファイルを削除します。チャットは履歴に残ります。") },
        confirmButton = { TextButton(onClick = { removing = false; save(true) }) { Text("削除") } },
        dismissButton = { TextButton(onClick = { removing = false }) { Text("キャンセル") } })
}
