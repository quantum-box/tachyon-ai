package com.quantumbox.tachyonai

import android.os.SystemClock
import androidx.annotation.DrawableRes
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyListLayoutInfo
import androidx.compose.foundation.lazy.LazyListState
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
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.*
import kotlinx.coroutines.launch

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
internal fun MessageText(text: String, user: Boolean, notice: Boolean = false, failed: Boolean = false,
    markdown: Boolean = true, inertLinks: Boolean = false) {
    Column(Modifier.fillMaxWidth(), horizontalAlignment = if (user) Alignment.End else Alignment.Start) {
        if (user) {
            Surface(Modifier.widthIn(max = 540.dp).fillMaxWidth(.88f).wrapContentWidth(Alignment.End),
                color = palette.primary, contentColor = palette.onPrimary,
                shape = RoundedCornerShape(21.dp, 21.dp, 6.dp, 21.dp)) {
                SelectionContainer {
                    Text(if (inertLinks) AnnotatedString(text) else linkedText(text, palette.onPrimary),
                        Modifier.padding(horizontal = 16.dp, vertical = 12.dp), lineHeight = 25.sp)
                }
            }
        } else {
            if (notice) Text("お知らせ", Modifier.padding(bottom = 6.dp), color = palette.onSurfaceVariant,
                style = MaterialTheme.typography.labelMedium)
            SelectionContainer {
                if (markdown && !failed) MarkdownText(text, inertLinks)
                else Text(if (inertLinks) AnnotatedString(text) else linkedText(text, palette.primary),
                    color = if (failed) palette.error else palette.onSurface, lineHeight = 26.sp)
            }
        }
    }
}

/** How far up the latest message has to be before a button leads back to it. */
internal fun isFar(distance: Int, viewport: Int) = distance > viewport / 2

/** The height of what is below the screen. What was not measured yet counts as an average row. */
private fun LazyListLayoutInfo.below(): Int {
    val last = visibleItemsInfo.lastOrNull() ?: return 0
    val hidden = totalItemsCount - 1 - last.index
    val average = visibleItemsInfo.sumOf { it.size } / visibleItemsInfo.size + mainAxisItemSpacing
    return last.offset + last.size + afterContentPadding - viewportEndOffset + hidden * average
}

/** The end of the last row, also where that row is taller than the screen. */
internal suspend fun LazyListState.scrollToEnd(last: Int = layoutInfo.totalItemsCount - 1) {
    if (last >= 0) scrollToItem(last, Int.MAX_VALUE / 2)
}

/** Only the reader's own finger leaves the end. A row that arrives also moves it out of sight for a moment. */
@Composable
internal fun LazyListState.following(): State<Boolean> {
    val dragged by interactionSource.collectIsDraggedAsState()
    val following = remember(this) { mutableStateOf(true) }
    LaunchedEffect(this) {
        snapshotFlow { dragged to canScrollForward }.collect { (dragged, below) ->
            if (dragged || !below) following.value = !below
        }
    }
    return following
}

@Composable
internal fun LatestButton(modifier: Modifier = Modifier, action: () -> Unit) {
    FilledTonalButton(onClick = action, modifier = modifier) { Text("最新へ") }
}

/** A conversation in a list, with a way back to its latest message for a reader who is far from it. */
@Composable
internal fun LatestBox(list: LazyListState, following: Boolean, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    val scope = rememberCoroutineScope()
    val far by remember(list) { derivedStateOf {
        list.canScrollForward && list.layoutInfo.let { isFar(it.below(), it.viewportSize.height) }
    } }
    Box(modifier) {
        content()
        if (!following && far) LatestButton(Modifier.align(Alignment.BottomCenter)) { scope.launch { list.scrollToEnd() } }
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
    controlsOnFocus: Boolean = false, leading: (@Composable () -> Unit)? = null,
    controls: (@Composable RowScope.() -> Unit)? = null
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
                leading?.invoke()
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
