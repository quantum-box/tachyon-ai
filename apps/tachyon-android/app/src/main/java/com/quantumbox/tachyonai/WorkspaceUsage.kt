package com.quantumbox.tachyonai

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** Account quota usage across every connected computer (Antigravity / Google AI, Codex, Claude Code). */
@Composable
internal fun ColumnScope.WorkspaceUsage(work: Workspace, back: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val onlineMacs = work.computers.values.filter { it.online }.sortedBy { it.active?.name }
    val supportedMacs = onlineMacs.filter { it.supportsUsage }
    var round by remember { mutableIntStateOf(0) }
    val problems = remember { mutableStateMapOf<String, String>() }
    var loading by remember { mutableStateOf(false) }

    LaunchedEffect(round, supportedMacs.map { it.active?.id }) {
        if (supportedMacs.isEmpty()) return@LaunchedEffect
        loading = true
        for (mac in supportedMacs) {
            val id = mac.active?.id ?: continue
            val problem = mac.loadUsage()
            if (problem == null) problems.remove(id) else problems[id] = problem
        }
        loading = false
    }

    MobileHeader("AI の利用枠", leading = { ScreenBack(back) }, trailing = {
        MobileIcon(!loading && supportedMacs.isNotEmpty(), { round++ }) {
            Icon(Icons.Default.Refresh, "AI の利用枠を更新")
        }
    })
    if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())

    LazyColumn(
        Modifier.weight(1f).fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(12.dp),
        contentPadding = PaddingValues(vertical = 16.dp),
    ) {
        item {
            Text(
                "接続中のコンピュータでサインイン済みの AI プランの利用枠を表示します。",
                color = colors.onSurfaceVariant,
                style = MaterialTheme.typography.bodyMedium,
            )
        }
        if (onlineMacs.isEmpty()) {
            item {
                Column(
                    Modifier.fillMaxWidth().padding(vertical = 34.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Emblem(R.drawable.ic_usage, size = 54.dp)
                    Text("接続中のコンピュータがありません", Modifier.padding(top = 14.dp), fontWeight = FontWeight.SemiBold)
                    Text(
                        "コンピュータがつながると、各 AI プランの利用枠を確認できます。",
                        Modifier.padding(top = 6.dp),
                        color = colors.onSurfaceVariant,
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
            }
        }
        for (mac in onlineMacs) {
            val host = mac.active ?: continue
            item(key = "head-${host.id}") {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.weight(1f)) { PlaceHeading(R.drawable.ic_mac, visible(host.name)) }
                    mac.usage?.checkedAt?.let { checked ->
                        Text(
                            "更新 ${formatClock(checked)}",
                            color = colors.onSurfaceVariant,
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            }
            if (!mac.supportsUsage) {
                item(key = "old-${host.id}") {
                    Text(
                        "このコンピュータの利用枠を見るには、pi-remote を更新して再接続してください。",
                        color = colors.onSurfaceVariant,
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
                continue
            }
            val problem = problems[host.id]
            val usage = mac.usage
            when {
                problem != null -> item(key = "err-${host.id}") {
                    Text(problem, color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                }
                usage == null -> item(key = "wait-${host.id}") {
                    Text("利用枠を取得しています…", color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                }
                usage.providers.isEmpty() -> item(key = "empty-${host.id}") {
                    Text(
                        "利用枠を取得できるサインイン済みの AI エージェントが見つかりませんでした。",
                        color = colors.onSurfaceVariant,
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
                else -> items(usage.providers, key = { "${host.id}\n${it.agent}" }) { provider ->
                    ProviderUsageCard(provider)
                }
            }
        }
    }
}

@Composable
private fun ProviderUsageCard(provider: MacProviderUsage) {
    val colors = MaterialTheme.colorScheme
    Surface(
        shape = RoundedCornerShape(18.dp),
        border = BorderStroke(1.dp, colors.outlineVariant),
        color = colors.surfaceContainerLow,
    ) {
        Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                provider.workAgent?.let { agent ->
                    Glyph(
                        agent.icon,
                        size = 18.dp,
                        tint = if (agent.colored) Color.Unspecified else colors.onSurfaceVariant,
                    )
                }
                Text(visible(provider.name), fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.titleMedium)
                provider.plan?.let { plan ->
                    Surface(shape = RoundedCornerShape(999.dp), color = colors.secondaryContainer) {
                        Text(
                            visible(plan),
                            Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                            style = MaterialTheme.typography.labelSmall,
                            color = colors.onSecondaryContainer,
                        )
                    }
                }
            }
            for (group in provider.groups) {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (provider.groups.size > 1 || group.name != provider.name) {
                        Text(visible(group.name), fontWeight = FontWeight.Medium, style = MaterialTheme.typography.bodyMedium)
                    }
                    group.detail?.let { detail ->
                        Text(
                            visible(detail),
                            color = colors.onSurfaceVariant,
                            style = MaterialTheme.typography.bodySmall,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    for (window in group.windows) {
                        UsageWindowItem(window)
                    }
                }
            }
            provider.credits?.summary?.let { summary ->
                Text(summary, color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
            }
            provider.note?.let { note ->
                Text(visible(note), color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}

@Composable
private fun UsageWindowItem(window: MacUsageWindow) {
    val colors = MaterialTheme.colorScheme
    val fraction = (window.remainingPercent / 100.0).toFloat().coerceIn(0f, 1f)
    val barColor = when {
        window.remainingPercent <= 0.5 -> colors.error
        window.remainingPercent <= 20.0 -> Color(0xFFE67E22)
        else -> Color(0xFF2E7D32)
    }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(window.label, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
            Text(
                window.remainingText,
                fontWeight = FontWeight.Medium,
                color = if (window.remainingPercent <= 20.0) barColor else colors.onSurface,
                style = MaterialTheme.typography.bodyMedium,
            )
        }
        LinearProgressIndicator(
            progress = { fraction },
            modifier = Modifier.fillMaxWidth().height(6.dp),
            color = barColor,
            trackColor = colors.surfaceContainerHighest,
        )
        window.resetsAt?.let { resetsAt ->
            Text(
                "リセット: ${formatResetTime(resetsAt)}",
                color = colors.onSurfaceVariant,
                style = MaterialTheme.typography.bodySmall,
            )
        }
    }
}

internal fun formatResetTime(resetsAtEpochSeconds: Long, nowEpochSeconds: Long = Instant.now().epochSecond): String {
    val stamp = Instant.ofEpochSecond(resetsAtEpochSeconds)
        .atZone(ZoneId.systemDefault())
        .format(DateTimeFormatter.ofPattern("M/d HH:mm", Locale.JAPAN))
    val diff = resetsAtEpochSeconds - nowEpochSeconds
    if (diff <= 60) return stamp
    val minutes = diff / 60
    val days = minutes / 1440
    val hours = (minutes % 1440) / 60
    val mins = minutes % 60
    val relative = when {
        days > 0 -> if (hours > 0) "あと${days}日${hours}時間" else "あと${days}日"
        hours > 0 -> if (mins > 0) "あと${hours}時間${mins}分" else "あと${hours}時間"
        else -> "あと${mins}分"
    }
    return "$relative ($stamp)"
}

private fun formatClock(epochSeconds: Long): String =
    Instant.ofEpochSecond(epochSeconds)
        .atZone(ZoneId.systemDefault())
        .format(DateTimeFormatter.ofPattern("HH:mm", Locale.JAPAN))
