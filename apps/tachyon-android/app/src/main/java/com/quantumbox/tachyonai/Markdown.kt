package com.quantumbox.tachyonai

import androidx.compose.runtime.Immutable

internal data class MarkdownItem(val marker: String, val text: String)

/** The block structure of the Markdown an agent writes. Mirrors MarkdownView.swift of the iPhone and Mac apps. */
@Immutable
internal sealed interface MarkdownBlock {
    data class Paragraph(val text: String) : MarkdownBlock
    data class Heading(val level: Int, val text: String) : MarkdownBlock
    data class Items(val indent: Int, val items: List<MarkdownItem>) : MarkdownBlock
    data class Code(val language: String, val text: String) : MarkdownBlock
    data class Quote(val text: String) : MarkdownBlock
    data class Table(val rows: List<List<String>>) : MarkdownBlock
    data object Rule : MarkdownBlock

    companion object {
        private val fence = Regex("^(`{3,}|~{3,})([^`]*)$")
        private val heading = Regex("^(#{1,6})\\s+(.*?)(?:\\s+#+)?$")
        private val item = Regex("^([ \\t]*)(?:([-*+])|(\\d{1,3})[.)])[ \\t]+(.*)$")
        private val separator = Regex("^:?-+:?$")
        private val task = Regex("^\\[([ xX])\\] ")

        fun parse(source: String): List<MarkdownBlock> {
            val blocks = mutableListOf<MarkdownBlock>()
            val paragraph = mutableListOf<String>()
            val quote = mutableListOf<String>()
            val table = mutableListOf<List<String>>()
            val list = mutableListOf<MarkdownItem>()
            var listIndent = 0
            val code = mutableListOf<String>()
            var closing: String? = null
            var language = ""
            var codeIndent = 0

            fun flush() {
                if (list.isNotEmpty()) blocks += Items(listIndent, list.toList())
                if (paragraph.isNotEmpty()) blocks += Paragraph(paragraph.joinToString("\n"))
                if (quote.isNotEmpty()) blocks += Quote(quote.joinToString("\n"))
                if (table.isNotEmpty()) blocks += Table(table.toList())
                list.clear(); paragraph.clear(); quote.clear(); table.clear()
            }

            fun endCode() {
                blocks += Code(language, code.joinToString("\n"))
                code.clear()
                closing = null
            }

            for (line in source.replace("\r\n", "\n").split("\n")) {
                val trimmed = line.trim()
                closing?.let { mark ->
                    if (trimmed.length >= mark.length && trimmed.all { it == mark[0] }) endCode()
                    // A block inside a list is indented as a whole.
                    else code += line.drop(minOf(codeIndent, line.length - line.trimStart().length))
                } ?: run {
                    val opening = fence.find(trimmed)
                    val title = heading.find(trimmed)
                    val entry = item.find(line)
                    when {
                        trimmed.isEmpty() -> flush()
                        opening != null -> {
                            flush()
                            closing = opening.groupValues[1]
                            language = opening.groupValues[2].trim()
                            codeIndent = line.length - line.trimStart().length
                        }
                        title != null -> {
                            flush()
                            blocks += Heading(title.groupValues[1].length, title.groupValues[2])
                        }
                        isRule(trimmed) -> { flush(); blocks += Rule }
                        entry != null -> {
                            val (space, bullet, number, text) = entry.destructured
                            val indent = (space.length + space.count { it == '\t' }) / 2
                            if (list.isEmpty() || listIndent != indent) flush()
                            listIndent = indent
                            val done = if (bullet.isEmpty()) null else task.find(text)
                            list += when {
                                done != null -> MarkdownItem(if (done.groupValues[1] == " ") "☐" else "☑", text.drop(4))
                                bullet.isNotEmpty() -> MarkdownItem("•", text)
                                else -> MarkdownItem("$number.", text)
                            }
                        }
                        trimmed.startsWith(">") -> {
                            if (quote.isEmpty()) flush()
                            quote += trimmed.drop(1).trim()
                        }
                        trimmed.length > 1 && trimmed.startsWith("|") && trimmed.endsWith("|") -> {
                            if (table.isEmpty()) flush()
                            val cells = cells(trimmed.substring(1, trimmed.length - 1))
                            // The `|---|---|` line only separates the header from the body.
                            if (!cells.all(separator::matches)) table += cells
                        }
                        // An indented line goes on with the list item above it.
                        list.isNotEmpty() && line[0].isWhitespace() -> {
                            val last = list.removeAt(list.lastIndex)
                            list += last.copy(text = last.text + "\n" + trimmed)
                        }
                        else -> {
                            if (paragraph.isEmpty()) flush()
                            paragraph += trimmed
                        }
                    }
                }
            }
            // A reply still streaming may end inside an unclosed code block.
            if (closing != null) endCode()
            flush()
            return blocks
        }

        private fun isRule(line: String): Boolean {
            val marks = line.filterNot(Char::isWhitespace)
            return marks.length >= 3 && marks[0] in "-*_" && marks.all { it == marks[0] }
        }

        /** Splits a table row, except at an escaped bar or one inside inline code. */
        private fun cells(row: String): List<String> {
            val cells = mutableListOf(StringBuilder())
            var at = 0
            while (at < row.length) {
                val ticks = if (row[at] == '`') MarkdownInline.run(row, at) else 0
                val end = if (ticks > 0) MarkdownInline.closingTicks(row, at + ticks, ticks) else -1
                when {
                    ticks > 0 -> {
                        val next = if (end >= 0) end + ticks else at + ticks
                        cells.last().append(row.substring(at, next).replace("\\|", "|"))
                        at = next
                    }
                    row.startsWith("\\|", at) -> { cells.last().append('|'); at += 2 }
                    row[at] == '|' -> { cells += StringBuilder(); at++ }
                    else -> cells.last().append(row[at++])
                }
            }
            return cells.map { it.toString().trim() }
        }
    }
}

internal enum class MarkdownStyle { Bold, Italic, Strike, Code }

internal data class MarkdownSpan(val text: String, val styles: Set<MarkdownStyle> = emptySet(), val link: String? = null)

/** Bold, italics, strikethrough, inline code and links inside one block. */
internal object MarkdownInline {
    /** Beyond any real label or address: what is not a link is read again for each bracket. */
    private const val LONGEST = 2_000
    private const val PUNCTUATION = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"
    private val scheme = Regex("https?://")
    // Only these: a number could bring in a character that [visible] has made visible. The ampersand is last,
    // so that `&amp;lt;` is not read twice.
    private val references = linkedMapOf("&lt;" to "<", "&gt;" to ">", "&quot;" to "\"", "&apos;" to "'", "&#39;" to "'",
        "&nbsp;" to "\u00a0", "&amp;" to "&")

    fun parse(text: String): List<MarkdownSpan> = spans(text, emptySet(), null)

    /** Text that is not Markdown, as a person typed it, with only its addresses made into links. */
    fun addresses(text: String): List<MarkdownSpan> = buildList {
        var plain = 0
        var at = text.indexOf('h')
        while (at >= 0) {
            val url = if (text.getOrNull(at - 1)?.let(::ascii) == true) null else address(text, at)
            if (url != null) {
                if (at > plain) add(MarkdownSpan(text.substring(plain, at)))
                add(MarkdownSpan(url, link = url))
                plain = at + url.length
            }
            at = text.indexOf('h', if (url != null) plain else at + 1)
        }
        if (plain < text.length) add(MarkdownSpan(text.substring(plain)))
    }

    /** Only these schemes may leave the app. */
    fun openable(url: String) = listOf("https://", "http://", "mailto:").any { url.startsWith(it, ignoreCase = true) }

    private fun spans(text: String, base: Set<MarkdownStyle>, target: String?): List<MarkdownSpan> {
        val out = mutableListOf<MarkdownSpan>()
        val plain = StringBuilder()
        // The marks that are open, outermost first.
        val open = mutableListOf<Pair<String, MarkdownStyle>>()
        // Marks with no partner further on, which need not be looked for again.
        val alone = mutableSetOf<String>()
        fun styles() = base + open.map { it.second }
        fun flush() {
            if (plain.isNotEmpty()) out += MarkdownSpan(plain.toString(), styles(), target)
            plain.clear()
        }
        var at = 0
        while (at < text.length) {
            val c = text[at]
            if (escaped(text, at)) {
                plain.append(text[at + 1])
                at += 2
                continue
            }
            val reference = if (c == '&') references.entries.firstOrNull { text.startsWith(it.key, at) } else null
            if (reference != null) {
                plain.append(reference.value)
                at += reference.key.length
                continue
            }
            if (c == '`') {
                val ticks = run(text, at)
                val end = closingTicks(text, at + ticks, ticks)
                if (end >= 0) {
                    flush()
                    val code = text.substring(at + ticks, end).replace('\n', ' ')
                    val padded = code.length > 2 && code.first() == ' ' && code.last() == ' ' && code.isNotBlank()
                    val shown = if (padded) code.substring(1, code.length - 1) else code
                    // An address is often written as code.
                    out += MarkdownSpan(shown, styles() + MarkdownStyle.Code,
                        target ?: address(shown, 0)?.takeIf { it == shown })
                    at = end + ticks
                } else {
                    plain.append(text, at, at + ticks)
                    at += ticks
                }
                continue
            }
            if (c == '[' || c == '!' && text.getOrNull(at + 1) == '[') {
                val found = link(text, if (c == '!') at + 1 else at)
                if (found != null) {
                    flush()
                    out += spans(found.label.ifEmpty { found.url }, styles(), target ?: found.url)
                    at = found.end
                    continue
                }
            }
            if (target == null && c == '<') {
                val url = address(text, at + 1)
                if (url != null && text.getOrNull(at + 1 + url.length) == '>') {
                    flush()
                    out += MarkdownSpan(url, styles(), url)
                    at += url.length + 2
                    continue
                }
            }
            if (target == null && c == 'h' && text.getOrNull(at - 1)?.let(::ascii) != true) {
                val url = address(text, at)
                if (url != null) {
                    flush()
                    out += MarkdownSpan(url, styles(), url)
                    at += url.length
                    continue
                }
            }
            val tripled = open.lastOrNull()?.first == c.toString() && run(text, at) % 2 == 1
            val mark = if (tripled) c.toString() to MarkdownStyle.Italic else mark(text, at)
            if (mark != null) {
                val (token, style) = mark
                val opened = open.indexOfLast { it.first == token }
                if (opened >= 0 && canClose(text, at, token)) {
                    flush()
                    while (open.size > opened) open.removeAt(open.lastIndex)
                } else if (opened < 0 && canOpen(text, at, token) && token !in alone) {
                    if (closes(text, at + token.length, token)) {
                        flush()
                        open += mark
                    } else {
                        alone += token
                        plain.append(token)
                    }
                } else plain.append(token)
                at += token.length
                continue
            }
            plain.append(c)
            at++
        }
        flush()
        return out
    }

    fun run(text: String, from: Int): Int {
        var end = from
        while (end < text.length && text[end] == text[from]) end++
        return end - from
    }

    fun closingTicks(text: String, from: Int, ticks: Int): Int {
        var at = text.indexOf('`', from)
        while (at >= 0) {
            val length = run(text, at)
            if (length == ticks) return at
            at = text.indexOf('`', at + length)
        }
        return -1
    }

    private fun mark(text: String, at: Int): Pair<String, MarkdownStyle>? = when {
        text.startsWith("**", at) -> "**" to MarkdownStyle.Bold
        text.startsWith("__", at) -> "__" to MarkdownStyle.Bold
        text.startsWith("~~", at) -> "~~" to MarkdownStyle.Strike
        text[at] == '*' -> "*" to MarkdownStyle.Italic
        text[at] == '_' -> "_" to MarkdownStyle.Italic
        else -> null
    }

    /** Unlike CommonMark, **「重要」**です is bold although a letter follows the mark. */
    private fun inWord(text: String, at: Int, token: String): Boolean {
        val before = text.getOrNull(at - 1) ?: return false
        val after = text.getOrNull(at + token.length) ?: return false
        return if (token[0] == '_') before.isLetterOrDigit() && after.isLetterOrDigit()
        else token == "*" && ascii(before) && ascii(after)
    }

    private fun canClose(text: String, at: Int, token: String) =
        at > 0 && !text[at - 1].isWhitespace() && !inWord(text, at, token)

    private fun canOpen(text: String, at: Int, token: String) =
        text.getOrNull(at + token.length)?.isWhitespace() == false && !inWord(text, at, token)

    /** A mark without its partner, as in a reply still streaming, stays as it was written. */
    private fun closes(text: String, start: Int, token: String): Boolean {
        var at = start
        while (at < text.length) {
            if (text[at] == '\\') { at += 2; continue }
            if (text[at] == '`') {
                val ticks = run(text, at)
                val end = closingTicks(text, at + ticks, ticks)
                at = if (end >= 0) end + ticks else at + ticks
                continue
            }
            val found = mark(text, at)?.first
            if (found == token && at > start && canClose(text, at, token)) return true
            at += found?.length ?: 1
        }
        return false
    }

    /** A sentence's own punctuation is not part of the address. */
    private class Link(val label: String, val url: String, val end: Int)

    /** `[label](url "title")`. Brackets in both parts may be nested or escaped. */
    private fun link(text: String, from: Int): Link? {
        val close = closingBracket(text, from) ?: return null
        if (text.getOrNull(close + 1) != '(') return null
        var at = close + 2
        val angled = text.getOrNull(at) == '<'
        val start = if (angled) at + 1 else at
        at = start
        var depth = 0
        while (at < text.length) {
            if (at - start > LONGEST || depth > 8) return null
            val c = text[at]
            if (escaped(text, at)) { at += 2; continue }
            if (angled) {
                if (c == '>') break
                if (c == '<' || c == '\n') return null
            } else {
                if (c.isWhitespace() || c == ')' && depth == 0) break
                if (c == '(') depth++ else if (c == ')') depth--
            }
            at++
        }
        if (at >= text.length || depth != 0) return null
        val url = StringBuilder()
        var read = start
        while (read < at) {
            if (escaped(text, read)) read++
            url.append(text[read++])
        }
        if (angled) at++
        val space = at
        while (text.getOrNull(at)?.isWhitespace() == true) at++
        if (at > space && (text.getOrNull(at) == '"' || text.getOrNull(at) == '\'')) {
            at = text.indexOf(text[at], at + 1) + 1
            if (at == 0) return null
            while (text.getOrNull(at)?.isWhitespace() == true) at++
        }
        if (text.getOrNull(at) != ')') return null
        return Link(text.substring(from + 1, close),
            references.entries.fold(url.toString()) { part, (name, value) -> part.replace(name, value) }, at + 1)
    }

    private fun closingBracket(text: String, from: Int): Int? {
        var at = from
        var depth = 0
        while (at < text.length) {
            if (escaped(text, at)) { at += 2; continue }
            if (text[at] == '[') depth++ else if (text[at] == ']') depth--
            if (depth == 0) return at
            if (at - from > LONGEST || depth > 8) return null
            at++
        }
        return null
    }

    private fun escaped(text: String, at: Int) =
        text[at] == '\\' && text.getOrNull(at + 1)?.let { it in PUNCTUATION } == true

    private fun address(text: String, at: Int): String? {
        if (scheme.matchAt(text, at) == null) return null
        // Ends where Japanese text goes on without a space.
        val url = text.substring(at).takeWhile { it in '!'..'~' && it !in "<>\"`|\\*" }
        var end = url.length
        var unopened = url.count { it == ')' } - url.count { it == '(' }
        while (end > 0) {
            val last = url[end - 1]
            if (last == ')' && unopened > 0) unopened-- else if (last !in ".,;:!?'_~]") break
            end--
        }
        return url.substring(0, end).takeIf { it.substringAfter("://", "").isNotEmpty() }
    }

    private fun ascii(c: Char) = c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9'
}
