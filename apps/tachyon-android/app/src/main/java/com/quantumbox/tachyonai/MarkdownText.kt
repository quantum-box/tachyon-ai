package com.quantumbox.tachyonai

import android.content.ClipData
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.DisableSelection
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.UriHandler
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.*
import androidx.compose.ui.text.font.*
import androidx.compose.ui.text.style.*
import androidx.compose.ui.unit.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private val scheme @Composable get() = MaterialTheme.colorScheme

/** [inertLinks] shows only the text of a link, with nothing to open. */
@Composable
internal fun MarkdownText(source: String, inertLinks: Boolean = false) {
    val blocks = remember(source) { MarkdownBlock.parse(source) }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        // A stream changes only the last block, and the others are not drawn again.
        blocks.forEach { Block(it, inertLinks) }
    }
}

@Composable
private fun Block(block: MarkdownBlock, inertLinks: Boolean) {
    when (block) {
        is MarkdownBlock.Paragraph -> Inline(block.text, inertLinks)
        is MarkdownBlock.Heading -> Inline(block.text, inertLinks,
            Modifier.padding(top = if (block.level <= 2) 6.dp else 2.dp).semantics { heading() },
            size = when (block.level) { 1 -> 22.sp; 2 -> 19.sp; 3 -> 17.sp; else -> 16.sp }, weight = FontWeight.Bold)
        // Each item is its own row, so that its further lines start under its text and not under the marker.
        is MarkdownBlock.Items -> Column(Modifier.padding(start = 16.dp * block.indent.coerceAtMost(5)),
            verticalArrangement = Arrangement.spacedBy(4.dp)) {
            block.items.forEach { item ->
                Row {
                    Text(item.marker, Modifier.widthIn(min = 18.dp).padding(end = 6.dp), lineHeight = 26.sp,
                        color = scheme.onSurfaceVariant)
                    Inline(item.text, inertLinks)
                }
            }
        }
        is MarkdownBlock.Code -> CodeBlock(block)
        is MarkdownBlock.Quote -> {
            val bar = scheme.outlineVariant
            Inline(block.text, inertLinks, Modifier.drawBehind { drawRect(bar, size = Size(3.dp.toPx(), size.height)) }
                .padding(start = 13.dp), color = scheme.onSurfaceVariant)
        }
        is MarkdownBlock.Table -> Table(block.rows, inertLinks)
        MarkdownBlock.Rule -> HorizontalDivider(Modifier.padding(vertical = 4.dp), color = scheme.outlineVariant)
    }
}

private fun opening(url: String, color: Color, links: UriHandler) =
    LinkAnnotation.Url(url, TextLinkStyles(SpanStyle(color = color, textDecoration = TextDecoration.Underline))) {
        // No app on the device may be able to open it.
        runCatching { links.openUri(url) }
    }

/** Text that is not Markdown, with its addresses to open. */
@Composable
internal fun linkedText(text: String, color: Color): AnnotatedString {
    val links = LocalUriHandler.current
    return remember(text, color, links) {
        buildAnnotatedString {
            for (span in MarkdownInline.addresses(text)) {
                if (span.link == null) append(span.text)
                else withLink(opening(span.link, color, links)) { append(span.text) }
            }
        }
    }
}

@Composable
private fun Inline(text: String, inertLinks: Boolean, modifier: Modifier = Modifier, color: Color = scheme.onSurface,
                   size: TextUnit = 16.sp, weight: FontWeight? = null) {
    val links = LocalUriHandler.current
    val linkColor = scheme.primary
    val codeColor = scheme.surfaceContainerHighest
    val shown = remember(text, inertLinks, links, linkColor, codeColor) {
        buildAnnotatedString {
            for (span in MarkdownInline.parse(text)) {
                val strike = MarkdownStyle.Strike in span.styles
                val style = SpanStyle(
                    fontWeight = FontWeight.Bold.takeIf { MarkdownStyle.Bold in span.styles },
                    fontStyle = FontStyle.Italic.takeIf { MarkdownStyle.Italic in span.styles },
                    fontFamily = FontFamily.Monospace.takeIf { MarkdownStyle.Code in span.styles },
                    background = if (MarkdownStyle.Code in span.styles) codeColor else Color.Unspecified,
                    textDecoration = TextDecoration.LineThrough.takeIf { strike })
                val url = span.link?.takeIf { !inertLinks && MarkdownInline.openable(it) }
                if (url == null) withStyle(style) { append(span.text) }
                else withLink(opening(url, linkColor, links)) { withStyle(style) { append(span.text) } }
            }
        }
    }
    Text(shown, modifier, color = color, fontSize = size, fontWeight = weight, lineHeight = size * 1.625f)
}

@Composable
private fun CodeBlock(block: MarkdownBlock.Code) {
    Column(Modifier.fillMaxWidth().background(scheme.surfaceContainer, RoundedCornerShape(14.dp))) {
        DisableSelection {
            Row(Modifier.padding(start = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(block.language.ifEmpty { "コード" }, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.labelMedium, color = scheme.onSurfaceVariant)
                CopyCode(block.text)
            }
        }
        HorizontalDivider(color = scheme.outlineVariant)
        Text(block.text, Modifier.horizontalScroll(rememberScrollState()).padding(14.dp), color = scheme.onSurface,
            fontFamily = FontFamily.Monospace, fontSize = 14.sp, lineHeight = 21.sp, softWrap = false)
    }
}

@Composable
private fun CopyCode(text: String) {
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) {
        if (copied) { delay(2_000); copied = false }
    }
    TextButton(onClick = {
        scope.launch {
            clipboard.setClipEntry(ClipEntry(ClipData.newPlainText("コード", text)))
            copied = true
        }
    }, modifier = Modifier.semantics { contentDescription = if (copied) "コピー済み" else "コードをコピー" }) {
        Text(if (copied) "コピー済み" else "コピー", style = MaterialTheme.typography.labelMedium)
    }
}

/** Every column is as wide as its widest cell. A table wider than the screen scrolls sideways. */
@Composable
private fun Table(rows: List<List<String>>, inertLinks: Boolean) {
    val columns = rows.maxOf { it.size }
    Box(Modifier.background(scheme.surfaceContainer, RoundedCornerShape(14.dp)).horizontalScroll(rememberScrollState())) {
        Layout({
            rows.forEachIndexed { index, row ->
                repeat(columns) { column ->
                    Box(Modifier.padding(horizontal = 12.dp, vertical = 8.dp)) {
                        Inline(row.getOrElse(column) { "" }, inertLinks, size = 15.sp,
                            weight = FontWeight.Bold.takeIf { index == 0 })
                    }
                }
            }
            repeat(rows.size - 1) { HorizontalDivider(color = scheme.outlineVariant) }
        }) { measurables, _ ->
            val cells = measurables.take(rows.size * columns).map { it.measure(Constraints(maxWidth = 260.dp.roundToPx())) }
                .chunked(columns)
            val widths = List(columns) { column -> cells.maxOf { it[column].width } }
            val heights = cells.map { row -> row.maxOf { it.height } }
            val lines = measurables.drop(rows.size * columns).map { it.measure(Constraints.fixedWidth(widths.sum())) }
            layout(widths.sum(), heights.sum()) {
                var y = 0
                cells.forEachIndexed { index, row ->
                    var x = 0
                    row.forEachIndexed { column, cell -> cell.place(x, y); x += widths[column] }
                    y += heights[index]
                    lines.getOrNull(index)?.place(0, y)
                }
            }
        }
    }
}
