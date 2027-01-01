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
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.focus.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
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

// Keep the waves out of the text area and cache the paths across recompositions.
@Composable
internal fun ChatMark(spacious: Boolean) {
    val dark = isSystemInDarkTheme()
    Box(Modifier.fillMaxWidth().height(if (spacious) 192.dp else 148.dp).drawWithCache {
        val w = size.width
        val h = size.height
        val glow = Brush.radialGradient(listOf(Color(0xFF6D9DFF).copy(if (dark) .24f else .19f),
            Color.Transparent), Offset(w / 2, h / 2), h * .51f)
        val ribbons = listOf(Color(0xFF5182FF), Color(0xFF03B9D1), Color(0xFF9473FE)).mapIndexed { band, color ->
            val path = Path()
            repeat(17) { i ->
                val step = i / 16f
                val direction = if (band == 1) -1 else 1
                val rise = direction * (.18f + step * .17f) - band * .055f
                path.moveTo(0f, h * (.5f - rise))
                path.cubicTo(w * .19f, h * (.5f - rise + .3f * step),
                    w * .27f, h * (.5f + rise * .8f), w * .50f, h * (.50f + (step - .5f) * .06f))
                path.cubicTo(w * .7f, h * (.5f - rise), w * .82f, h * (.5f + rise - .24f * step),
                    w, h * (.5f + rise))
            }
            path to color.copy(if (dark) .32f else .24f)
        }
        val stroke = Stroke(.72.dp.toPx())
        onDrawBehind {
            drawRect(glow)
            ribbons.forEach { (path, color) -> drawPath(path, color, style = stroke) }
        }
    }, contentAlignment = Alignment.Center) { Brand(if (spacious) 94.dp else 76.dp) }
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
internal fun Message(text: String, user: Boolean, author: String, failed: Boolean = false, bot: Boolean = false) {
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
            SelectionContainer {
                Text(text, Modifier.padding(top = 9.dp), color = if (failed) palette.error else palette.onSurface,
                    lineHeight = 26.sp)
            }
        }
    }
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
        Box(Modifier.padding(8.dp)) {
            Column(Modifier.fillMaxWidth()) {
                BasicTextField(value, change,
                    Modifier.fillMaxWidth().padding(end = if (expanded) 0.dp else 96.dp)
                        .focusRequester(request).onFocusChanged { focused = it.isFocused }
                        .heightIn(min = 48.dp).padding(horizontal = 12.dp, vertical = 12.dp),
                    maxLines = 5, textStyle = MaterialTheme.typography.bodyLarge.copy(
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
                FilledIconButton(onClick = action, enabled = enabled,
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
