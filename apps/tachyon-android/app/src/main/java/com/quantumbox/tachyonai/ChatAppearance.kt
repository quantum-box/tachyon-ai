package com.quantumbox.tachyonai

import android.os.SystemClock
import androidx.annotation.DrawableRes
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.focus.*
import androidx.compose.ui.graphics.*
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*

private val palette @Composable get() = MaterialTheme.colorScheme

@Composable
internal fun Glyph(@DrawableRes id: Int, label: String? = null, size: Dp = 22.dp, tint: Color = LocalContentColor.current,
    modifier: Modifier = Modifier) {
    Icon(painterResource(id), label, modifier.size(size), tint)
}

@Composable
internal fun Emblem(@DrawableRes icon: Int, color: Color = palette.primary, size: Dp = 40.dp) {
    Box(Modifier.size(size).background(color.copy(alpha = .12f), RoundedCornerShape(32)),
        contentAlignment = Alignment.Center) { Glyph(icon, size = size * .56f, tint = color) }
}

@Composable
internal fun SearchField(value: String, hint: String, change: (String) -> Unit) {
    BasicTextField(value, change, singleLine = true, textStyle = MaterialTheme.typography.bodyLarge.copy(color = palette.onSurface),
        cursorBrush = SolidColor(palette.primary), modifier = Modifier.fillMaxWidth(),
        decorationBox = { editor ->
            Row(Modifier.background(palette.surfaceContainer, RoundedCornerShape(16.dp))
                .heightIn(min = 50.dp).padding(start = 14.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.Search, null, Modifier.size(21.dp), tint = palette.onSurfaceVariant)
                Box(Modifier.padding(start = 10.dp).weight(1f)) {
                    if (value.isEmpty()) Text(hint, color = palette.onSurfaceVariant, maxLines = 1)
                    editor()
                }
                if (value.isNotEmpty()) IconButton(onClick = { change("") }) {
                    Icon(Icons.Default.Close, "検索をクリア", Modifier.size(18.dp))
                }
            }
        })
}

@Composable
internal fun Message(text: String, user: Boolean, author: String, failed: Boolean = false, bot: Boolean = false,
    markdown: Boolean = true, inertLinks: Boolean = false) {
    Column(Modifier.fillMaxWidth(), horizontalAlignment = if (user) Alignment.End else Alignment.Start) {
        if (user) {
            Surface(Modifier.widthIn(max = 540.dp).fillMaxWidth(.88f).wrapContentWidth(Alignment.End),
                color = palette.primary, contentColor = palette.onPrimary,
                shape = RoundedCornerShape(21.dp, 21.dp, 6.dp, 21.dp)) {
                SelectionContainer { Text(text, Modifier.padding(horizontal = 16.dp, vertical = 12.dp), lineHeight = 25.sp) }
            }
        } else {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (bot) Emblem(R.drawable.ic_bot, size = 28.dp) else Brand(25.dp)
                Text(author, Modifier.padding(start = 9.dp), style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            SelectionContainer(Modifier.padding(top = 9.dp)) {
                if (markdown && !failed) MarkdownText(text, inertLinks)
                else Text(text, color = if (failed) palette.error else palette.onSurface, lineHeight = 26.sp)
            }
        }
    }
}

/** Opens the keyboard once the screen has arrived. */
@Composable
internal fun rememberOpeningFocus(): FocusRequester {
    val request = remember { FocusRequester() }
    LaunchedEffect(Unit) {
        kotlinx.coroutines.delay(300)
        request.requestFocus()
    }
    return request
}

@Composable
internal fun MessageBar(
    chat: Chat, value: String, change: (String) -> Unit, hint: String,
    actionLabel: String, enabled: Boolean, action: () -> Unit, dictate: (String) -> Unit,
    stop: Boolean = false, voiceEnabled: Boolean = true, request: FocusRequester = remember { FocusRequester() },
    controlsOnFocus: Boolean = false, controls: (@Composable RowScope.() -> Unit)? = null
) {
    var focused by remember { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    val expanded = controls != null && (!controlsOnFocus || focused)
    if (controlsOnFocus && focused) {
        val window = LocalWindowInfo.current
        val keyboardVisible = WindowInsets.ime.getBottom(LocalDensity.current) > 0
        var keyboardShownAt by remember { mutableStateOf<Long?>(null) }
        LaunchedEffect(keyboardVisible, window.isWindowFocused) {
            val now = SystemClock.uptimeMillis()
            val shownAt = keyboardShownAt
            keyboardShownAt = if (keyboardVisible && window.isWindowFocused) now else null
            // Closing a menu or a dialog can flash the keyboard for a moment. Only a keyboard that stayed was closed by the user.
            if (!keyboardVisible && window.isWindowFocused && shownAt != null && now - shownAt >= 300) focus.clearFocus()
        }
        BackHandler { focus.clearFocus() }
    }
    val border = if (focused) palette.primary.copy(.7f) else palette.outlineVariant
    Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(26.dp), color = palette.surface,
        shadowElevation = 1.dp, border = BorderStroke(1.dp, border)) {
        val showAction = expanded || enabled || value.isNotBlank() || stop
        Box(Modifier.padding(if (expanded) 8.dp else 4.dp)) {
            Column(Modifier.fillMaxWidth()) {
                BasicTextField(value, change,
                    Modifier.fillMaxWidth().padding(end = if (expanded) 0.dp else if (showAction) 96.dp else 48.dp)
                        .focusRequester(request).onFocusChanged { focused = it.isFocused }
                        .heightIn(min = 48.dp).padding(horizontal = 12.dp, vertical = 12.dp),
                    maxLines = if (focused) 5 else 1, textStyle = MaterialTheme.typography.bodyLarge.copy(
                        color = palette.onSurface, fontSize = 17.sp),
                    cursorBrush = SolidColor(palette.primary), decorationBox = { editor ->
                        Box {
                            if (value.isEmpty()) Text(hint, fontSize = 17.sp, color = palette.onSurfaceVariant)
                            editor()
                        }
                    })
                if (expanded) {
                    Row(Modifier.fillMaxWidth().padding(end = 96.dp).heightIn(min = 48.dp),
                        verticalAlignment = Alignment.CenterVertically) { controls?.invoke(this) }
                }
            }
            Row(Modifier.align(Alignment.BottomEnd), verticalAlignment = Alignment.CenterVertically) {
                VoiceButton(chat, voiceEnabled, dictate)
                if (showAction) FilledIconButton(onClick = action, enabled = enabled,
                    colors = IconButtonDefaults.filledIconButtonColors(
                        containerColor = if (stop) palette.error else palette.primary,
                        contentColor = if (stop) palette.onError else palette.onPrimary,
                        disabledContainerColor = palette.primary.copy(.14f),
                        disabledContentColor = palette.primary.copy(.66f))) {
                    if (stop) Box(Modifier.size(15.dp).background(palette.onError, RoundedCornerShape(3.dp))
                        .semantics { contentDescription = actionLabel })
                    else Glyph(R.drawable.ic_arrow_up, actionLabel)
                }
            }
        }
    }
}
