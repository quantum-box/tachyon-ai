package com.quantumbox.tachyonai

import android.animation.ValueAnimator
import androidx.annotation.DrawableRes
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*

private const val PREVIEW = 24

/** Consecutive tools as one quiet line, which opens into the tools and then into each output. */
@Composable
internal fun ToolRows(group: MacRow.Tools, folder: String, online: Boolean = true) {
    var open by rememberSaveable(group.id) { mutableStateOf(false) }
    val rule = MaterialTheme.colorScheme.outlineVariant
    Column(Modifier.fillMaxWidth()) {
        ToolLine(group.icon, group.compactTitle, group.problems, group.running || group.live, open,
            shine = group.live && online) { open = !open }
        if (open) Column(Modifier.fillMaxWidth().padding(start = 10.dp)
            .drawBehind { drawLine(rule, Offset.Zero, Offset(0f, size.height), 1.dp.toPx()) }
            .padding(start = 14.dp)) {
            group.steps.forEach { step -> key(step.id) { ToolRow(step, folder) } }
        }
    }
}

/** The line that opens and closes a tool or a group of tools. */
@Composable
private fun ToolLine(
    @DrawableRes icon: Int, title: String, problem: String?, running: Boolean, open: Boolean,
    monospaced: Boolean = false, shine: Boolean = false, toggle: () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val turn by animateFloatAsState(if (open) 90f else 0f, label = "開閉")
    val state = (if (running) "実行中、" else "") + if (open) "開いています" else "閉じています"
    Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = toggle)
        .semantics { stateDescription = state }.heightIn(min = 48.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.weight(1f, fill = false).shine(shine), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Glyph(icon, size = 17.dp, tint = if (running && monospaced) colors.primary else colors.onSurfaceVariant)
            if (title.isNotEmpty()) Text(title, Modifier.weight(1f, fill = false), color = colors.onSurfaceVariant,
                style = if (monospaced) MaterialTheme.typography.bodySmall else MaterialTheme.typography.bodyMedium,
                fontFamily = if (monospaced) FontFamily.Monospace else null,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        problem?.let { Text(it, color = colors.error, style = MaterialTheme.typography.bodySmall, maxLines = 1) }
        Glyph(R.drawable.ic_next, size = 14.dp, tint = colors.onSurfaceVariant, modifier = Modifier.rotate(turn))
    }
}

private const val SHINE_BAND = .7f

/** Light that runs through gray text again and again, to say that something is being worked on. */
@Composable
internal fun Modifier.shine(active: Boolean): Modifier {
    // The device may have animations turned off.
    if (!active || !ValueAnimator.areAnimatorsEnabled()) return this
    val ink = MaterialTheme.colorScheme.onSurface
    // Darker than it stands, so that the light is easy to see.
    val dim = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = .55f)
    val phase by rememberInfiniteTransition(label = "作業中").animateFloat(0f, 1f,
        infiniteRepeatable(tween(2_000, easing = LinearEasing)), label = "光")
    return graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }.drawWithContent {
        drawContent()
        val start = (phase * (1 + SHINE_BAND) - SHINE_BAND) * size.width
        // Only over what is drawn already.
        drawRect(Brush.horizontalGradient(listOf(dim, ink, dim),
            start, start + SHINE_BAND * size.width), blendMode = BlendMode.SrcIn)
    }
}

@Composable
private fun ToolRow(tool: MacItem, folder: String) {
    var open by rememberSaveable(tool.id) { mutableStateOf(false) }
    var all by remember { mutableStateOf<Pair<String, String>?>(null) }
    val problem = when (tool.status) {
        "failed" -> "失敗"
        "denied" -> "拒否"
        else -> null
    }
    val running = tool.status == "running"
    Column(Modifier.fillMaxWidth()) {
        ToolLine(ToolKind.of(tool.name).icon, toolTitle(tool, folder), problem, running, open,
            monospaced = true) { open = !open }
        if (open) Surface(Modifier.fillMaxWidth().padding(vertical = 4.dp), shape = RoundedCornerShape(12.dp),
            color = MaterialTheme.colorScheme.surfaceContainer) {
            Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                // The line above is shortened; this is what really ran.
                Column {
                    if (tool.name.isNotEmpty()) Text(visible(tool.name), style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (tool.title.isNotEmpty()) Code(tool.title)
                }
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                for ((label, text) in listOf("変更" to tool.diff, "出力" to tool.output)) {
                    if (text.isEmpty()) continue
                    val lines = text.lines()
                    Code(lines.take(PREVIEW).joinToString("\n") { if (it.length > 400) it.take(400) + "…" else it })
                    if (lines.size > PREVIEW || lines.any { it.length > 400 }) {
                        TextButton(onClick = { all = label to text }) { Text("${label}をすべて見る（${lines.size} 行）") }
                    }
                }
                if (tool.diff.isEmpty() && tool.output.isEmpty()) {
                    Text(if (running) "実行中です。" else "出力はありません。",
                        color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }
    all?.let { (label, text) ->
        AlertDialog(onDismissRequest = { all = null }, title = { Text(label) },
            text = { Column(Modifier.verticalScroll(rememberScrollState())) { Code(text) } },
            confirmButton = { TextButton(onClick = { all = null }) { Text("閉じる") } })
    }
}
