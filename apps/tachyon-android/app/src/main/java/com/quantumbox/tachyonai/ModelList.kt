package com.quantumbox.tachyonai

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.selection.toggleable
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
import androidx.compose.ui.unit.*
import kotlinx.coroutines.launch

@Composable
internal fun rememberModelShelf(): ModelShelf {
    val context = LocalContext.current.applicationContext
    return remember { ModelShelf.of(context) }
}

/** The models of an agent come under its own name. */
private fun providerName(provider: String) = WorkAgent.of(provider)?.label ?: visible(provider)

/**
 * The models to choose from: a strip of providers that jumps to each, and a long press that pins or hides.
 * [note] says why a model is not here.
 */
@Composable
internal fun ModelList(models: List<MacModel>, current: MacModel?, shelf: ModelShelf, settings: () -> Unit,
                       note: String? = null, select: (MacModel) -> Unit) {
    val colors = MaterialTheme.colorScheme
    val choices = shelf.choices
    var search by remember { mutableStateOf("") }
    val found = remember(models, search) { ModelChoices.found(models, search) }
    val groups = choices.groups(found, current)
    val list = rememberLazyListState()
    LaunchedEffect(search) { list.scrollToItem(0) }
    val scope = rememberCoroutineScope()
    fun actions(provider: String): List<RowAction> {
        val pinned = choices.pinned(provider)
        // Without the provider, its model in use is all that is left here.
        val shown = choices.shows(provider)
        return listOf(
            RowAction(if (pinned) "ピン留めを外す" else "ピン留め", R.drawable.ic_pin) { shelf.choices = shelf.choices.pin(provider, !pinned) },
            RowAction(if (shown) "すべて非表示" else "すべて表示", if (shown) R.drawable.ic_hide else R.drawable.ic_show) {
                shelf.choices = shelf.choices.show(provider, !shown)
            })
    }
    fun actions(model: MacModel): List<RowAction> {
        val pinned = choices.pinned(model)
        val shown = choices.shows(model)
        return listOf(
            RowAction(if (pinned) "ピン留めを外す" else "ピン留め", R.drawable.ic_pin) { shelf.choices = shelf.choices.pin(model, !pinned) },
            RowAction(if (shown) "非表示" else "表示", if (shown) R.drawable.ic_hide else R.drawable.ic_show) {
                shelf.choices = shelf.choices.show(model, !shown)
            })
    }
    Column {
        SearchField(search, "モデルを検索") { search = it }
        if (groups.size > 1) LazyRow(Modifier.fillMaxWidth().padding(vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            itemsIndexed(groups, key = { _, group -> group.provider.orEmpty() }) { index, group ->
                Pressable(group.provider?.let(::actions).orEmpty(), CircleShape, {
                    // Every group before it has a title and its models.
                    scope.launch { list.animateScrollToItem(groups.take(index).sumOf { it.models.size + 1 }) }
                }) {
                    Row(Modifier.heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
                        Row(Modifier.background(colors.surfaceContainerHighest, CircleShape).heightIn(min = 36.dp).padding(horizontal = 14.dp),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            if (group.provider?.let(choices::pinned) != false) Glyph(R.drawable.ic_pin, size = 14.dp)
                            Text(group.provider?.let(::providerName) ?: "ピン留め", maxLines = 1, fontWeight = FontWeight.Medium,
                                style = MaterialTheme.typography.bodyMedium)
                        }
                    }
                }
            }
        }
        LazyColumn(Modifier.weight(1f, fill = false), list) {
            for (group in groups) {
                item(key = "title\n" + group.provider.orEmpty()) {
                    Pressable(group.provider?.let(::actions).orEmpty(), RoundedCornerShape(8.dp), null) {
                        Text(group.provider?.let(::providerName) ?: "ピン留め",
                            Modifier.fillMaxWidth().padding(top = 16.dp, bottom = 6.dp).semantics { heading() },
                            color = colors.onSurfaceVariant, fontWeight = FontWeight.Bold, style = MaterialTheme.typography.bodyMedium)
                    }
                }
                items(group.models, key = { "model\n" + ModelChoices.key(it) }) { model ->
                    val chosen = current?.matches(model) == true
                    Pressable(actions(model), RoundedCornerShape(14.dp), { select(model) }) {
                        Row(Modifier.fillMaxWidth().background(if (chosen) colors.secondaryContainer else Color.Transparent)
                            .semantics { selected = chosen }.heightIn(min = 50.dp).padding(horizontal = 12.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Text(visible(model.name), color = colors.onSurface)
                                // Its own title does not say which provider it is.
                                if (group.provider == null) Text(providerName(model.provider), color = colors.onSurfaceVariant,
                                    style = MaterialTheme.typography.bodySmall)
                            }
                            if (chosen) Icon(Icons.Default.Check, "選択中", tint = colors.primary)
                        }
                    }
                }
            }
            item(key = "footer") {
                val hidden = choices.hiddenCount(found)
                Column(Modifier.padding(top = 16.dp)) {
                    if (groups.isEmpty()) Text(if (found.isEmpty() && models.isNotEmpty()) "一致するモデルがありません。" else "表示するモデルがありません。")
                    if (note != null) Text(note, color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                    Text(if (hidden > 0) "${hidden}件のモデルを非表示にしています。" else "長押しすると、ピン留めや非表示にできます。",
                        color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                    TextButton(onClick = settings, contentPadding = PaddingValues(0.dp)) { Text("表示するモデルを選ぶ") }
                }
            }
        }
    }
}

/** A long press opens the actions. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Pressable(actions: List<RowAction>, shape: androidx.compose.ui.graphics.Shape, click: (() -> Unit)?,
                      content: @Composable () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Box(Modifier.clip(shape).then(
        if (click == null && actions.isEmpty()) Modifier
        else Modifier.combinedClickable(onLongClickLabel = if (actions.isEmpty()) null else "ピン留めと非表示",
            onLongClick = if (actions.isEmpty()) null else ({ menu = true }), onClick = click ?: {}))) {
        content()
        RowMenu(actions, menu) { menu = false }
    }
}

/** Which models the list offers. It knows those that a computer offered before. */
@Composable
internal fun ModelSettings(shelf: ModelShelf, close: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val choices = shelf.choices
    val providers = choices.seen.groupBy { it.provider }.toSortedMap()
    var open by remember { mutableStateOf(emptySet<String>()) }
    AlertDialog(onDismissRequest = close, title = { Text("表示するモデル") }, text = {
        LazyColumn {
            if (providers.isEmpty()) item { Text("コンピュータにつないで新しいセッションを開くと、ここでモデルを選べます。") }
            for ((provider, models) in providers) {
                item(key = provider) {
                    Toggle(providerName(provider), choices.shows(provider), bold = true) { shelf.choices = shelf.choices.show(provider, it) }
                    val shown = provider in open
                    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp))
                        .clickable(onClickLabel = if (shown) "閉じる" else "開く") { open = if (shown) open - provider else open + provider }
                        .heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("${models.size}件中${models.size - choices.hiddenCount(models)}件を表示", Modifier.weight(1f),
                            color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                        Glyph(if (shown) R.drawable.ic_down else R.drawable.ic_next, size = 14.dp, tint = colors.onSurfaceVariant)
                    }
                }
                if (provider in open) items(models, key = ModelChoices::key) { model ->
                    Box(Modifier.padding(start = 12.dp)) {
                        Toggle(visible(model.name), choices.shows(model)) { shelf.choices = shelf.choices.show(model, it) }
                    }
                }
                item(key = "line\n$provider") { HorizontalDivider() }
            }
            if (providers.isNotEmpty()) item {
                Text("プロバイダをオフにすると、あとから増えたモデルも表示しません。使用中のモデルは、オフでも一覧に残ります。この設定は、この端末だけに保存します。",
                    Modifier.padding(top = 12.dp), color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
            }
        }
    }, confirmButton = { TextButton(onClick = close) { Text("完了") } })
}

@Composable
private fun Toggle(title: String, on: Boolean, bold: Boolean = false, change: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).toggleable(on, role = Role.Switch, onValueChange = change),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(title, Modifier.weight(1f), fontWeight = if (bold) FontWeight.Bold else null)
        Switch(on, null)
    }
}
