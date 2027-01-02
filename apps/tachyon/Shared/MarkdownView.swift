import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Renders the Markdown an agent writes: headings, lists, code blocks, quotes, tables.
///
/// The Android app draws the same Markdown in Markdown.kt and MarkdownText.kt: change both together.
///
/// SwiftUI's own Markdown support only covers inline styles, so the block structure
/// is parsed here and each block is laid out as its own view.
struct MarkdownView: View, Equatable {
    let source: String
    let inertLinks: Bool
    let groupLists: Bool

    /// `inertLinks` shows only the text of a link, with nothing to open.
    init(_ source: String, inertLinks: Bool = false, groupLists: Bool = false) {
        self.source = source
        self.inertLinks = inertLinks
        self.groupLists = groupLists
    }

    var body: some View {
        let blocks = MarkdownBlock.parse(source, groupLists: groupLists)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block, inertLinks: inertLinks).equatable()
            }
        }
    }
}

/// A stream normally changes only the last block. Do not reparse every link,
/// list item and heading in a long answer on each new chunk.
private struct MarkdownBlockView: View, Equatable {
    let block: MarkdownBlock
    let inertLinks: Bool

    @ViewBuilder var body: some View {
        switch block {
        case .paragraph(let text):
            Text(inline(text)).textSelection(.enabled)
        case .heading(let level, let text):
            Text(inline(text))
                .zoomedFont(Self.headingSize(level), weight: level == 1 ? .bold : .semibold)
                .textSelection(.enabled)
                #if os(iOS)
                .accessibilityAddTraits(.isHeader)
                #endif
                .padding(.top, level <= 2 ? 4 : 0)
        case .list(let indent, let items):
            // Each item is its own row, so that its further lines start
            // under its text and not under the marker.
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker).foregroundStyle(.secondary).monospacedDigit()
                        Text(inline(item.text)).textSelection(.enabled)
                    }
                }
            }
            .padding(.leading, CGFloat(min(indent, 5)) * 16)
            // List items sit closer together than paragraphs.
            .padding(.top, -6)
        case .code(let language, let code):
            VStack(spacing: 0) {
                HStack {
                    Text(language.isEmpty ? "コード" : language)
                        .lineLimit(1)
                        .zoomedFont(.callout, weight: .semibold)
                    Spacer()
                    CopyTextButton(text: code, label: "コードをコピー")
                        .buttonStyle(.plain)
                        .zoomedFont(.callout)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                Divider()
                ScrollView(.horizontal) {
                    Text(code)
                        .zoomedFont(.callout, design: .monospaced)
                        .textSelection(.enabled)
                        .padding(12)
                }
            }
            .background(.quaternary.opacity(0.65), in: .rect(cornerRadius: 12))
        case .quote(let text):
            Text(inline(text))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1).fill(.secondary).frame(width: 3)
                }
        case .rule:
            Divider()
        case .table(let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 8) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(inline(cell))
                                    .fontWeight(index == 0 ? .semibold : .regular)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: 260, alignment: .leading)
                            }
                        }
                        if index == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
                .padding(12)
            }
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
        }
    }

    private static func headingSize(_ level: Int) -> TextSize {
        switch level {
        case 1: return .title2
        case 2: return .title3
        default: return .body
        }
    }

    private func inline(_ text: String) -> AttributedString {
        MarkdownInline.parse(text, inertLinks: inertLinks)
    }
}

/// Bold, italics, strikethrough, inline code and links inside one block.
///
/// Mirrors MarkdownInline in Markdown.kt of the Android app. Foundation's own parser follows
/// CommonMark, which leaves the marks in **「重要」**です because a letter follows them.
enum MarkdownInline {
    static func parse(_ text: String, inertLinks: Bool = false) -> AttributedString {
        var parsed = AttributedString()
        for span in spans(Array(text), [], nil) {
            var run = AttributedString(span.text)
            if !span.styles.isEmpty { run.inlinePresentationIntent = span.styles }
            if !inertLinks, let link = span.link { open(link, from: &run) }
            parsed += run
        }
        return parsed
    }

    /// Text that is not Markdown, as a person typed it, with only its addresses made into links.
    static func linked(_ source: String) -> AttributedString {
        let text = Array(source)
        var parsed = AttributedString()
        var plain = 0
        var at = 0
        while at < text.count {
            guard text[at] == "h", at == 0 || !ascii(text[at - 1]), let url = address(text, at) else { at += 1; continue }
            parsed += AttributedString(String(text[plain..<at]))
            var run = AttributedString(url)
            open(url, from: &run)
            parsed += run
            at += url.count
            plain = at
        }
        return parsed + AttributedString(String(text[plain...]))
    }

    /// The tint of the iPhone app is the color of its text, so a link has to bring its own.
    private static func open(_ link: String, from run: inout AttributedString) {
        guard openable(link), let url = URL(string: link) else { return }
        run.link = url
        run.swiftUI.foregroundColor = HomeStyle.link
        run.swiftUI.underlineStyle = .single
    }

    /// Only these schemes may leave the app.
    static func openable(_ url: String) -> Bool {
        let url = url.lowercased()
        return ["https://", "http://", "mailto:"].contains { url.hasPrefix($0) }
    }

    /// Only these: a number could bring in a character that was made visible before. The ampersand is last,
    /// so that `&amp;lt;` is not read twice.
    private static let references = [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"),
                                     ("&nbsp;", "\u{a0}"), ("&amp;", "&")]

    /// Beyond any real label or address: what is not a link is read again for each bracket.
    private static let longest = 2_000
    private static let punctuation = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")

    private struct Span {
        let text: String
        let styles: InlinePresentationIntent
        let link: String?
    }

    private struct Mark {
        let token: String
        let style: InlinePresentationIntent
    }

    private static func spans(_ text: [Character], _ base: InlinePresentationIntent, _ target: String?) -> [Span] {
        var out: [Span] = []
        var plain = ""
        // The marks that are open, outermost first.
        var open: [Mark] = []
        // Marks with no partner further on, which need not be looked for again.
        var alone: Set<String> = []
        var styles: InlinePresentationIntent { open.reduce(base) { $0.union($1.style) } }
        func flush() {
            if !plain.isEmpty { out.append(Span(text: plain, styles: styles, link: target)) }
            plain = ""
        }
        var at = 0
        while at < text.count {
            let c = text[at]
            if escaped(text, at) {
                plain.append(text[at + 1])
                at += 2
                continue
            }
            if c == "&", let (name, value) = references.first(where: { text[at...].starts(with: $0.0) }) {
                plain += value
                at += name.count
                continue
            }
            if c == "`" {
                let ticks = run(text, at)
                if let end = closingTicks(text, at + ticks, ticks) {
                    flush()
                    var code = text[(at + ticks)..<end].map { $0.isNewline ? " " : $0 }
                    if code.count > 2, code.first == " ", code.last == " ", code.contains(where: { $0 != " " }) {
                        code = Array(code.dropFirst().dropLast())
                    }
                    // An address is often written as code.
                    let url = address(code, 0).flatMap { $0.count == code.count ? $0 : nil }
                    out.append(Span(text: String(code), styles: styles.union(.code), link: target ?? url))
                    at = end + ticks
                } else {
                    plain.append(contentsOf: text[at..<(at + ticks)])
                    at += ticks
                }
                continue
            }
            if c == "[" || (c == "!" && at + 1 < text.count && text[at + 1] == "["),
               let found = link(text, c == "!" ? at + 1 : at) {
                flush()
                out += spans(found.label.isEmpty ? Array(found.url) : found.label, styles, target ?? found.url)
                at = found.end
                continue
            }
            if target == nil, c == "<", let url = address(text, at + 1),
               at + 1 + url.count < text.count, text[at + 1 + url.count] == ">" {
                flush()
                out.append(Span(text: url, styles: styles, link: url))
                at += url.count + 2
                continue
            }
            if target == nil, c == "h", at == 0 || !ascii(text[at - 1]), let url = address(text, at) {
                flush()
                out.append(Span(text: url, styles: styles, link: url))
                at += url.count
                continue
            }
            let tripled = open.last?.token == String(c) && run(text, at) % 2 == 1
            if let mark = tripled ? Mark(token: String(c), style: .emphasized) : mark(text, at) {
                let opened = open.lastIndex { $0.token == mark.token }
                if let opened, canClose(text, at, mark.token) {
                    flush()
                    open.removeSubrange(opened...)
                } else if opened == nil, canOpen(text, at, mark.token), !alone.contains(mark.token) {
                    if closes(text, at + mark.token.count, mark.token) {
                        flush()
                        open.append(mark)
                    } else {
                        alone.insert(mark.token)
                        plain += mark.token
                    }
                } else {
                    plain += mark.token
                }
                at += mark.token.count
                continue
            }
            plain.append(c)
            at += 1
        }
        flush()
        return out
    }

    static func run(_ text: [Character], _ from: Int) -> Int {
        var end = from
        while end < text.count, text[end] == text[from] { end += 1 }
        return end - from
    }

    static func closingTicks(_ text: [Character], _ from: Int, _ ticks: Int) -> Int? {
        var at = from
        while at < text.count {
            guard text[at] == "`" else { at += 1; continue }
            let length = run(text, at)
            if length == ticks { return at }
            at += length
        }
        return nil
    }

    private static func mark(_ text: [Character], _ at: Int) -> Mark? {
        let c = text[at]
        let doubled = at + 1 < text.count && text[at + 1] == c
        switch c {
        case "*", "_": return doubled ? Mark(token: "\(c)\(c)", style: .stronglyEmphasized) : Mark(token: String(c), style: .emphasized)
        case "~": return doubled ? Mark(token: "~~", style: .strikethrough) : nil
        default: return nil
        }
    }

    private static func inWord(_ text: [Character], _ at: Int, _ token: String) -> Bool {
        guard at > 0, at + token.count < text.count else { return false }
        let before = text[at - 1], after = text[at + token.count]
        if token.hasPrefix("_") {
            return (before.isLetter || before.isNumber) && (after.isLetter || after.isNumber)
        }
        return token == "*" && ascii(before) && ascii(after)
    }

    private static func canClose(_ text: [Character], _ at: Int, _ token: String) -> Bool {
        at > 0 && !text[at - 1].isWhitespace && !inWord(text, at, token)
    }

    private static func canOpen(_ text: [Character], _ at: Int, _ token: String) -> Bool {
        let next = at + token.count
        return next < text.count && !text[next].isWhitespace && !inWord(text, at, token)
    }

    /// A mark without its partner, as in a reply still streaming, stays as it was written.
    private static func closes(_ text: [Character], _ start: Int, _ token: String) -> Bool {
        var at = start
        while at < text.count {
            if text[at] == "\\" { at += 2; continue }
            if text[at] == "`" {
                let ticks = run(text, at)
                at = closingTicks(text, at + ticks, ticks).map { $0 + ticks } ?? at + ticks
                continue
            }
            let found = mark(text, at)?.token
            if found == token, at > start, canClose(text, at, token) { return true }
            at += found?.count ?? 1
        }
        return false
    }

    /// `[label](url "title")`. Brackets in both parts may be nested or escaped.
    private static func link(_ text: [Character], _ from: Int) -> (label: [Character], url: String, end: Int)? {
        guard let close = closingBracket(text, from), close + 1 < text.count, text[close + 1] == "(" else { return nil }
        var at = close + 2
        let angled = at < text.count && text[at] == "<"
        if angled { at += 1 }
        var url = ""
        var depth = 0
        let start = at
        while at < text.count {
            if at - start > longest || depth > 8 { return nil }
            let c = text[at]
            if escaped(text, at) {
                url.append(text[at + 1])
                at += 2
                continue
            }
            if angled {
                if c == ">" { break }
                if c == "<" || c.isNewline { return nil }
            } else {
                if c.isWhitespace || (c == ")" && depth == 0) { break }
                if c == "(" { depth += 1 } else if c == ")" { depth -= 1 }
            }
            url.append(c)
            at += 1
        }
        guard at < text.count, depth == 0 else { return nil }
        if angled { at += 1 }
        let space = at
        while at < text.count, text[at].isWhitespace { at += 1 }
        if at > space, at < text.count, text[at] == "\"" || text[at] == "'" {
            guard let quote = text[(at + 1)...].firstIndex(of: text[at]) else { return nil }
            at = quote + 1
            while at < text.count, text[at].isWhitespace { at += 1 }
        }
        guard at < text.count, text[at] == ")" else { return nil }
        url = references.reduce(url) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        return (Array(text[(from + 1)..<close]), url, at + 1)
    }

    private static func closingBracket(_ text: [Character], _ from: Int) -> Int? {
        var at = from
        var depth = 0
        while at < text.count {
            if escaped(text, at) { at += 2; continue }
            if text[at] == "[" { depth += 1 } else if text[at] == "]" { depth -= 1 }
            if depth == 0 { return at }
            if at - from > longest || depth > 8 { return nil }
            at += 1
        }
        return nil
    }

    private static func escaped(_ text: [Character], _ at: Int) -> Bool {
        text[at] == "\\" && at + 1 < text.count && punctuation.contains(text[at + 1])
    }

    private static func address(_ text: [Character], _ at: Int) -> String? {
        guard ["https://", "http://"].contains(where: { text[at...].starts(with: $0) }) else { return nil }
        // Ends where Japanese text goes on without a space.
        var url = Array(text[at...].prefix { $0 >= "!" && $0 <= "~" && $0.isASCII && !"<>\"`|\\*".contains($0) })
        // A sentence's own punctuation is not part of the address.
        var unopened = url.reduce(0) { $0 + ($1 == ")" ? 1 : $1 == "(" ? -1 : 0) }
        while let last = url.last {
            if last == ")", unopened > 0 { unopened -= 1 } else if !".,;:!?'_~]".contains(last) { break }
            url.removeLast()
        }
        return String(url).components(separatedBy: "://").last?.isEmpty == false && url.count > 7 ? String(url) : nil
    }

    private static func ascii(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber)
    }
}

struct MarkdownListItem: Equatable {
    let marker: String
    let text: String
}

enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case list(indent: Int, items: [MarkdownListItem])
    case code(language: String, text: String)
    case quote(String)
    case rule
    case table([[String]])

    static func parse(_ source: String, groupLists: Bool = false) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var table: [[String]] = []
        var code: [String]?
        var fence = ""
        var codeIndent = 0
        var language = ""
        var list: [MarkdownListItem] = []
        var listIndent = 0

        func flush() {
            if !list.isEmpty {
                blocks.append(.list(indent: listIndent, items: list))
                list = []
            }
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph = []
            }
            if !quote.isEmpty {
                blocks.append(.quote(quote.joined(separator: "\n")))
                quote = []
            }
            if !table.isEmpty {
                blocks.append(.table(table))
                table = []
            }
        }

        for line in source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let open = code {
                if trimmed.count >= fence.count, trimmed.allSatisfy({ $0 == fence.first }) {
                    blocks.append(.code(language: language, text: open.joined(separator: "\n")))
                    code = nil
                } else {
                    // A block inside a list is indented as a whole.
                    code?.append(String(line.dropFirst(min(codeIndent, indent(of: line)))))
                }
                continue
            }
            if let opening = Self.fence(trimmed) {
                flush()
                (fence, language) = opening
                codeIndent = indent(of: line)
                code = []
                continue
            }

            if trimmed.isEmpty {
                flush()
            } else if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
            } else if isRule(trimmed) {
                flush()
                blocks.append(.rule)
            } else if let (indent, item) = listItem(line) {
                // A small run is one block, which bounds reparsing while a
                // long Bot reply streams.
                if !groupLists || list.isEmpty || listIndent != indent || list.count == 16 { flush() }
                listIndent = indent
                list.append(item)
            } else if trimmed.hasPrefix(">") {
                if quote.isEmpty { flush() }
                quote.append(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
            } else if trimmed.hasPrefix("|"), trimmed.hasSuffix("|"), trimmed.count > 1 {
                if table.isEmpty { flush() }
                let cells = Self.cells(Array(trimmed.dropFirst().dropLast()))
                // The `|---|---|` line only separates the header from the body.
                let isSeparator = cells.allSatisfy { !$0.isEmpty && Set($0).isSubset(of: ["-", ":"]) }
                if !isSeparator { table.append(cells) }
            } else if let last = list.last, indent(of: line) > 0 {
                // An indented line goes on with the list item above it.
                list[list.count - 1] = MarkdownListItem(marker: last.marker, text: last.text + "\n" + trimmed)
            } else {
                if !quote.isEmpty || !table.isEmpty || !list.isEmpty { flush() }
                paragraph.append(trimmed)
            }
        }
        // A reply still streaming may end inside an unclosed code block.
        if let open = code {
            blocks.append(.code(language: language, text: open.joined(separator: "\n")))
        }
        flush()
        return blocks
    }

    private static func indent(of line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.count
    }

    private static func fence(_ line: String) -> (String, String)? {
        guard let mark = line.first, mark == "`" || mark == "~" else { return nil }
        let fence = line.prefix { $0 == mark }
        let language = line.dropFirst(fence.count)
        guard fence.count >= 3, !language.contains("`") else { return nil }
        return (String(fence), language.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard let mark = marks.first, "-*_".contains(mark) else { return false }
        return marks.count >= 3 && marks.allSatisfy { $0 == mark }
    }

    /// Splits a table row, except at an escaped bar or one inside inline code.
    private static func cells(_ row: [Character]) -> [String] {
        var cells = [""]
        var at = 0
        while at < row.count {
            if row[at] == "`" {
                let ticks = MarkdownInline.run(row, at)
                let next = MarkdownInline.closingTicks(row, at + ticks, ticks).map { $0 + ticks } ?? at + ticks
                cells[cells.count - 1] += String(row[at..<next]).replacingOccurrences(of: "\\|", with: "|")
                at = next
            } else if row[at] == "\\", at + 1 < row.count, row[at + 1] == "|" {
                cells[cells.count - 1].append("|")
                at += 2
            } else {
                if row[at] == "|" { cells.append("") } else { cells[cells.count - 1].append(row[at]) }
                at += 1
            }
        }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).hasPrefix(" ") else { return nil }
        var text = line.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
        // `## Title ##` may also be closed.
        let closed = text.reversed().drop { $0 == "#" }
        if closed.count < text.count, closed.first == " " {
            text = String(closed.reversed()).trimmingCharacters(in: .whitespaces)
        }
        return .heading(level: hashes, text: text)
    }

    private static func listItem(_ line: String) -> (Int, MarkdownListItem)? {
        let leading = line.prefix { $0 == " " || $0 == "\t" }
        let indent = leading.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
        let body = line.dropFirst(leading.count)

        for bullet in ["- ", "* ", "+ "] where body.hasPrefix(bullet) {
            let text = body.dropFirst(2).drop { $0 == " " }
            for (box, marker) in ["[ ] ": "☐", "[x] ": "☑", "[X] ": "☑"] where text.hasPrefix(box) {
                return (indent, MarkdownListItem(marker: marker, text: String(text.dropFirst(4))))
            }
            return (indent, MarkdownListItem(marker: "•", text: String(text)))
        }
        let digits = body.prefix { $0.isNumber }
        let rest = body.dropFirst(digits.count)
        if !digits.isEmpty, digits.count <= 3, rest.hasPrefix(". ") || rest.hasPrefix(") ") {
            return (indent, MarkdownListItem(marker: "\(digits).", text: String(rest.dropFirst(2).drop { $0 == " " })))
        }
        return nil
    }
}

/// Copy precisely what was displayed, without selecting individual Markdown blocks.
struct CopyTextButton: View {
    let text: String
    var label = "返答をコピー"
    @State private var copied = false

    var body: some View {
        Button {
            Self.copy(text)
            copied = true
        } label: {
            Label(copied ? "コピー済み" : "コピー", systemImage: copied ? "checkmark" : "doc.on.doc")
                #if os(macOS)
                .frame(minHeight: 32)
                #else
                .frame(minHeight: 44)
                #endif
                .contentShape(Rectangle())
        }
        .accessibilityLabel(copied ? "コピー済み" : label)
        .help(copied ? "コピー済み" : label)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
