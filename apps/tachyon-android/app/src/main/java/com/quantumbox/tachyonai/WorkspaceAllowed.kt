package com.quantumbox.tachyonai

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.*
import androidx.compose.ui.unit.*

/** The commands that run without asking, on every connected computer. */
@Composable
internal fun ColumnScope.WorkspaceAllowed(work: Workspace, back: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val macs = work.computers.values.filter { it.online && it.supportsAllowAlways }.sortedBy { it.active?.name }
    var round by remember { mutableIntStateOf(0) }
    val problems = remember { mutableStateMapOf<String, String>() }
    var loading by remember { mutableStateOf(true) }
    LaunchedEffect(round, macs.map { it.active?.id }) {
        loading = true
        for (mac in macs) {
            val id = mac.active?.id ?: continue
            val problem = mac.loadAllowed()
            if (problem == null) problems.remove(id) else problems[id] = problem
        }
        loading = false
    }
    MobileHeader("常に許可したコマンド", leading = { ScreenBack(back) }, trailing = {
        MobileIcon(!loading, { round++ }) { Icon(Icons.Default.Refresh, "常に許可したコマンドを更新") }
    })
    if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())
    LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = PaddingValues(vertical = 16.dp)) {
        item {
            Text("同じフォルダの一字一句同じコマンドだけを、確認なしで実行します。取り消すと、次からまた確認します。",
                color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
        }
        for (mac in macs) {
            val host = mac.active ?: continue
            val rules = mac.allowed.orEmpty()
            if (rules.isNotEmpty()) item { PlaceHeading(R.drawable.ic_mac, visible(host.name)) }
            items(rules, key = { host.id + "\n" + it.id }) { rule ->
                val command = visible(rule.command)
                Row(Modifier.fillMaxWidth().heightIn(min = 56.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f).padding(end = 8.dp, top = 6.dp, bottom = 6.dp)) {
                        SelectionContainer { Text(command, fontFamily = FontFamily.Monospace, fontSize = 13.sp) }
                        Text(visible(rule.folder), color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                    }
                    TextButton(enabled = !mac.busy, onClick = { mac.forget(rule) { work.failure = it } },
                        modifier = Modifier.semantics { contentDescription = "$command の常に許可を取り消す" }) { Text("取り消す") }
                }
            }
            problems[host.id]?.let { item { Text(it, color = colors.onSurfaceVariant) } }
        }
        if (!loading && problems.isEmpty() && macs.all { it.allowed.isNullOrEmpty() }) item {
            Column(Modifier.fillMaxWidth().padding(vertical = 34.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Emblem(R.drawable.ic_shield, size = 54.dp)
                Text("常に許可したコマンドはありません", Modifier.padding(top = 14.dp), fontWeight = FontWeight.SemiBold)
                Text("コマンドの確認で「常に許可」を選ぶと、ここに並びます。", Modifier.padding(top = 6.dp),
                    color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
            }
        }
    }
}
