package com.quantumbox.tachyonai

import androidx.annotation.DrawableRes
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*

@Composable
internal fun MacChatHeader(mac: MacController, session: MacSession, back: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val compact = WindowInsets.ime.getBottom(LocalDensity.current) > 0
    Row(Modifier.fillMaxWidth().heightIn(min = 54.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = back, enabled = !mac.busy) {
            Icon(Icons.AutoMirrored.Filled.ArrowBack, "戻る", Modifier.size(23.dp))
        }
        Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
            Glyph(R.drawable.ic_mac, size = 19.dp, tint = colors.onSurfaceVariant)
            Text(visible(mac.active?.name ?: "Mac"), Modifier.weight(1f, fill = false).padding(horizontal = 7.dp),
                color = colors.onSurfaceVariant, fontSize = 14.sp, fontWeight = FontWeight.Medium,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            mac.power?.let { Battery(it) }
        }
        SessionState(session.state)
    }
    Row(Modifier.fillMaxWidth().padding(start = 4.dp, bottom = if (compact) 2.dp else 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(visible(session.title), Modifier.weight(1f).semantics { heading() },
            fontSize = if (compact) 18.sp else 22.sp, fontWeight = FontWeight.Bold,
            lineHeight = if (compact) 24.sp else 30.sp, maxLines = if (compact) 1 else 2,
            overflow = TextOverflow.Ellipsis)
        FilledTonalButton(onClick = mac::showDiff, enabled = !mac.busy,
            shape = RoundedCornerShape(14.dp), contentPadding = PaddingValues(horizontal = 13.dp)) {
            Glyph(R.drawable.ic_diff, size = 18.dp)
            Text("差分", Modifier.padding(start = 5.dp))
        }
    }
    HorizontalDivider(color = colors.outlineVariant)
}

@Composable
internal fun MacInputControls(mac: MacController, session: MacSession, onAuto: () -> Unit) {
    val auto = session.mode == "auto"
    val model = session.model?.name?.takeIf { it.isNotBlank() }?.let(::visible) ?: "モデル"
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val icons = maxWidth >= 238.dp && LocalDensity.current.fontScale <= 1.2f
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Picker(Modifier.weight(1f, fill = false), R.drawable.ic_layers, model, "モデルを選択",
                !mac.busy, icons, mac::listModels)
            if (auto || session.mode == "confirm") {
                var expanded by remember(session.mode) { mutableStateOf(false) }
                Box {
                    Picker(Modifier, if (auto) R.drawable.ic_bolt else R.drawable.ic_shield,
                        if (auto) "自動実行" else "承認制", "実行モード", !mac.busy, icons) { expanded = true }
                    DropdownMenu(expanded, { expanded = false }, shape = RoundedCornerShape(18.dp),
                        containerColor = MaterialTheme.colorScheme.surface) {
                        DropdownMenuItem(text = { Text("実行前に確認") },
                            leadingIcon = { Glyph(R.drawable.ic_shield) },
                            trailingIcon = { if (!auto) Icon(Icons.Default.Check, "選択中") },
                            onClick = {
                                expanded = false
                                if (auto) mac.mode(session, false, false)
                            })
                        DropdownMenuItem(text = { Text("自動実行") },
                            leadingIcon = { Glyph(R.drawable.ic_bolt) },
                            trailingIcon = { if (auto) Icon(Icons.Default.Check, "選択中") },
                            onClick = {
                                expanded = false
                                if (!auto) onAuto()
                            })
                    }
                }
            }
        }
    }
}

@Composable
internal fun AutoWarning(mac: MacController, session: MacSession) {
    val colors = MaterialTheme.colorScheme
    if (session.mode == "auto") {
        Row(Modifier.fillMaxWidth().padding(top = 8.dp)
            .background(colors.error.copy(alpha = .07f), RoundedCornerShape(14.dp))
            .padding(start = 12.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("コマンドと変更を確認なしで実行します。", Modifier.weight(1f),
                color = colors.error, style = MaterialTheme.typography.bodySmall)
            TextButton(enabled = !mac.busy, onClick = { mac.mode(session, false, false) }) {
                Text("確認に戻す")
            }
        }
    }
}

@Composable
private fun Picker(
    modifier: Modifier, @DrawableRes icon: Int, title: String, label: String,
    enabled: Boolean, showIcon: Boolean, click: () -> Unit
) {
    val colors = MaterialTheme.colorScheme
    TextButton(onClick = click, enabled = enabled,
        modifier = modifier.semantics { contentDescription = "$label、$title" },
        contentPadding = PaddingValues(horizontal = if (showIcon) 10.dp else 8.dp),
        colors = ButtonDefaults.textButtonColors(containerColor = colors.surfaceContainer,
            contentColor = colors.onSurface)) {
        if (showIcon) {
            Glyph(icon, size = 16.dp, tint = colors.primary)
            Spacer(Modifier.width(5.dp))
        }
        Text(title, Modifier.weight(1f, fill = false), fontWeight = FontWeight.Medium,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        Spacer(Modifier.width(4.dp))
        Glyph(R.drawable.ic_down, size = 14.dp, tint = colors.onSurfaceVariant)
    }
}

@Composable
private fun Battery(power: MacPower) {
    val colors = MaterialTheme.colorScheme
    val tint = when {
        power.plugged -> colors.primary
        power.percent <= 20 -> colors.error
        else -> if (isSystemInDarkTheme()) Color(0xFF64DDB4) else Color(0xFF16815E)
    }
    Row(Modifier.padding(end = 8.dp).clearAndSetSemantics { contentDescription = power.description },
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(19.dp, 11.dp).border(1.dp, tint, RoundedCornerShape(3.dp)).padding(2.dp)) {
                Box(Modifier.fillMaxHeight().fillMaxWidth(power.percent / 100f).background(tint, RoundedCornerShape(1.dp)))
            }
            Spacer(Modifier.width(1.dp))
            Box(Modifier.size(1.5.dp, 4.dp).background(tint, CircleShape))
        }
        if (power.plugged) Glyph(R.drawable.ic_bolt, size = 13.dp, tint = tint)
        Text("${power.percent}%", style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
    }
}
