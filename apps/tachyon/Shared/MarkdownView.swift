import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Renders the Markdown an agent writes: headings, lists, code blocks, quotes, tables.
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
            Group {
                if items.count == 1, let item = items.first {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker).foregroundStyle(.secondary).monospacedDigit()
                        Text(inline(item.text)).textSelection(.enabled)
                    }
                } else {
                    Text(MarkdownInline.list(items, inertLinks: inertLinks)).textSelection(.enabled)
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

enum MarkdownInline {
    /// Parse each item separately so an unmatched delimiter or link in one
    /// item cannot change the styling or destination of the following item.
    static func list(_ items: [MarkdownListItem], inertLinks: Bool) -> AttributedString {
        var result = AttributedString()
        for item in items {
            if !result.characters.isEmpty { result += AttributedString("\n") }
            var marker = AttributedString(item.marker + " ")
            marker.foregroundColor = .secondary
            result += marker
            result += parse(item.text, inertLinks: inertLinks)
        }
        return result
    }

    /// Bold, italics, inline code, links.
    static func parse(_ text: String, inertLinks: Bool = false) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var parsed = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        if inertLinks {
            parsed.link = nil
            parsed.imageURL = nil
        }
        return parsed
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

        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if let open = code {
                    blocks.append(.code(language: language, text: open.joined(separator: "\n")))
                    code = nil
                } else {
                    flush()
                    language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    code = []
                }
                continue
            }
            if code != nil {
                code?.append(line)
                continue
            }

            if trimmed.isEmpty {
                flush()
            } else if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
            } else if trimmed.count >= 3, Set(trimmed).isSubset(of: ["-", "*", "_"]), Set(trimmed).count == 1 {
                flush()
                blocks.append(.rule)
            } else if let (indent, item) = listItem(line) {
                // One selectable Text per small run keeps a long Bot reply
                // cheap to lay out and bounds reparsing while it streams.
                if !groupLists || list.isEmpty || listIndent != indent || list.count == 16 { flush() }
                listIndent = indent
                list.append(item)
            } else if trimmed.hasPrefix(">") {
                if quote.isEmpty { flush() }
                quote.append(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
            } else if trimmed.hasPrefix("|"), trimmed.hasSuffix("|"), trimmed.count > 1 {
                if table.isEmpty { flush() }
                let cells = trimmed.dropFirst().dropLast().components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                // The `|---|---|` line only separates the header from the body.
                let isSeparator = cells.allSatisfy { !$0.isEmpty && Set($0).isSubset(of: ["-", ":"]) }
                if !isSeparator { table.append(cells) }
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

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).hasPrefix(" ") else { return nil }
        return .heading(level: hashes, text: line.dropFirst(hashes).trimmingCharacters(in: .whitespaces))
    }

    private static func listItem(_ line: String) -> (Int, MarkdownListItem)? {
        let leading = line.prefix { $0 == " " || $0 == "\t" }
        let indent = leading.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
        let body = line.dropFirst(leading.count)

        for bullet in ["- ", "* ", "+ "] where body.hasPrefix(bullet) {
            return (indent, MarkdownListItem(marker: "•", text: String(body.dropFirst(2))))
        }
        let digits = body.prefix { $0.isNumber }
        let rest = body.dropFirst(digits.count)
        if !digits.isEmpty, digits.count <= 3, rest.hasPrefix(". ") || rest.hasPrefix(") ") {
            return (indent, MarkdownListItem(marker: "\(digits).", text: String(rest.dropFirst(2))))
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
