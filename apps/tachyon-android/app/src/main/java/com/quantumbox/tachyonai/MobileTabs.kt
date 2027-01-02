package com.quantumbox.tachyonai

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role

internal enum class MobileTab(val icon: Int) {
    Bot(R.drawable.ic_bot), Chat(R.drawable.ic_new_message), Workspace(R.drawable.ic_terminal)
}

/** The selected tab belongs to this account, never to a saved activity from a different tenant. */
@Composable
internal fun MobileTabs(chat: Chat) {
    if (WindowInsets.ime.getBottom(LocalDensity.current) != 0) return
    val colors = MaterialTheme.colorScheme
    Box(Modifier.fillMaxWidth().padding(start = 8.dp, end = 8.dp, top = 6.dp, bottom = 8.dp),
        contentAlignment = Alignment.Center) {
        Surface(shape = CircleShape, color = colors.surface.copy(alpha = .96f),
            border = BorderStroke(1.dp, colors.outlineVariant.copy(alpha = .8f)), shadowElevation = 5.dp) {
            Row(Modifier.widthIn(max = 288.dp).fillMaxWidth().padding(5.dp).selectableGroup(),
                verticalAlignment = Alignment.CenterVertically) {
                MobileTab.entries.forEach { tab ->
                    val selected = tab == chat.tab
                    val tint = if (selected) colors.onSecondaryContainer else colors.onSurfaceVariant
                    Surface(modifier = Modifier.weight(1f), shape = CircleShape,
                        color = if (selected) colors.secondaryContainer else Color.Transparent) {
                        Box(Modifier.selectable(selected, role = Role.Tab, onClick = {
                            if (!selected) chat.tab = tab
                        }).heightIn(min = 48.dp), contentAlignment = Alignment.Center) {
                            Glyph(tab.icon, tab.name, 25.dp, tint)
                        }
                    }
                }
            }
        }
    }
}

@Composable
internal fun MobileHeader(
    title: String, subtitle: String? = null,
    leading: @Composable () -> Unit, trailing: @Composable () -> Unit = {},
) {
    Row(Modifier.widthIn(max = 760.dp).fillMaxWidth().padding(vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) { leading() }
        Column(Modifier.weight(1f).padding(horizontal = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Text(title, fontWeight = FontWeight.Bold, fontSize = 19.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (!subtitle.isNullOrEmpty()) Text(subtitle, color = MaterialTheme.colorScheme.onSurfaceVariant,
                fontSize = 13.sp, lineHeight = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Row(Modifier.widthIn(min = 48.dp).height(48.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally)) { trailing() }
    }
}

@Composable
internal fun MobileIcon(enabled: Boolean = true, action: () -> Unit, icon: @Composable () -> Unit) {
    Surface(modifier = Modifier.size(48.dp), shape = CircleShape, color = MaterialTheme.colorScheme.surface,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant.copy(.75f)), shadowElevation = 1.dp) {
        IconButton(onClick = action, enabled = enabled) { icon() }
    }
}

@Composable
internal fun ScreenBack(action: () -> Unit) {
    MobileIcon(action = action) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "戻る") }
}
