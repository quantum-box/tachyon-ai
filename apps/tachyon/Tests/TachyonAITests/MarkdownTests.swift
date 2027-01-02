import XCTest
@testable import TachyonAI

/// The same cases as MarkdownTest.kt of the Android app, so that both show a reply alike.
final class MarkdownTests: XCTestCase {
    /// Writes the runs as `bold{text}` to compare them at a glance.
    private func inline(_ text: String) -> String {
        let parsed = MarkdownInline.parse(text)
        return parsed.runs.map { run in
            let intent = run.inlinePresentationIntent ?? []
            var marks: [String] = []
            if intent.contains(.stronglyEmphasized) { marks.append("bold") }
            if intent.contains(.emphasized) { marks.append("italic") }
            if intent.contains(.strikethrough) { marks.append("strike") }
            if intent.contains(.code) { marks.append("code") }
            if let link = run.link { marks.append("<\(link.absoluteString)>") }
            let text = String(parsed[run.range].characters)
            return marks.isEmpty ? text : marks.joined(separator: "+") + "{\(text)}"
        }.joined()
    }

    func testWhatAPersonTypedOnlyGetsItsAddressesLinked() {
        let parsed = MarkdownInline.linked("**見て** https://a.jp/1。xhttps://a.jp と http://b.jp")
        XCTAssertEqual(String(parsed.characters), "**見て** https://a.jp/1。xhttps://a.jp と http://b.jp")
        XCTAssertEqual(parsed.runs.compactMap { $0.link?.absoluteString }, ["https://a.jp/1", "http://b.jp"])
    }

    func testReadsEveryBlock() {
        let source = #"""
            ## 手順
            最初の行
            次の行
            - 一つ目
              続き
            - 二つ目
              - 入れ子
            1. 番号
            - [x] 済み
            - [ ] まだ

            > 引用
            > 二行目
            ---
            | 名前 | 値 |
            |:---|---:|
            | a\|b | `x|y` |
            ```kotlin
            val a = 1

              # not a heading
            ```
            終わり
            """#
        XCTAssertEqual(MarkdownBlock.parse(source, groupLists: true), [
            .heading(level: 2, text: "手順"), .paragraph("最初の行\n次の行"),
            .list(indent: 0, items: [.init(marker: "•", text: "一つ目\n続き"), .init(marker: "•", text: "二つ目")]),
            .list(indent: 1, items: [.init(marker: "•", text: "入れ子")]),
            .list(indent: 0, items: [.init(marker: "1.", text: "番号"), .init(marker: "☑", text: "済み"),
                                     .init(marker: "☐", text: "まだ")]),
            .quote("引用\n二行目"), .rule, .table([["名前", "値"], ["a|b", "`x|y`"]]),
            .code(language: "kotlin", text: "val a = 1\n\n  # not a heading"), .paragraph("終わり"),
        ])
    }

    func testCodeKeepsOnlyItsOwnIndentAndSurvivesAnUnfinishedReply() {
        XCTAssertEqual(MarkdownBlock.parse("1. 実行\n   ```sh\n   if a\n     b\n   ```"),
                       [.list(indent: 0, items: [.init(marker: "1.", text: "実行")]), .code(language: "sh", text: "if a\n  b")])
        XCTAssertEqual(MarkdownBlock.parse("````\na\n```\nb\n````"), [.code(language: "", text: "a\n```\nb")])
        XCTAssertEqual(MarkdownBlock.parse("```rust\nfn main() {"), [.code(language: "rust", text: "fn main() {")])
    }

    func testABarInsideCodeDoesNotSplitTheCell() {
        XCTAssertEqual(MarkdownBlock.parse("| ``a|b`` | c |\n| `a\\|b` | d |\n| `a | e |"),
                       [.table([["``a|b``", "c"], ["`a|b`", "d"], ["`a", "e"]])])
    }

    func testOrdinaryTextIsNotABlock() {
        for text in ["#タグ", "-5度", "1.5倍", "| だけ", "2026年"] {
            XCTAssertEqual(MarkdownBlock.parse(text), [.paragraph(text)])
        }
        XCTAssertEqual(MarkdownBlock.parse(""), [])
    }

    func testReadsInlineMarks() {
        XCTAssertEqual(inline("これは **重要** です"), "これは bold{重要} です")
        XCTAssertEqual(inline("**「A」**と**「B」**を"), "bold{「A」}とbold{「B」}を")
        XCTAssertEqual(inline("**`main`**は"), "bold+code{main}は")
        XCTAssertEqual(inline("*a **b** c*"), "italic{a }bold+italic{b}italic{ c}")
        XCTAssertEqual(inline("***x***"), "bold+italic{x}")
        XCTAssertEqual(inline("~~古い~~"), "strike{古い}")
        XCTAssertEqual(inline("`a**b**`"), "code{a**b**}")
        XCTAssertEqual(inline("``a`b``"), "code{a`b}")
    }

    func testMarksWithoutAPartnerStayAsWritten() {
        for text in ["**途中", "`途中", "2 * 3 * 4", "2*3*4", "2 ** 3", "snake_case_name", "[リンク](/a", "a ~ b", "[x] y", "_foo my_var"] {
            XCTAssertEqual(inline(text), text)
        }
        XCTAssertEqual(inline(#"\*x\*"#), "*x*")
    }

    func testReadsLinksAndBareAddresses() {
        XCTAssertEqual(inline("[資料](https://a.jp/b_(c))を見る"), "<https://a.jp/b_(c)>{資料}を見る")
        XCTAssertEqual(inline("**[資料](https://a.jp)**"), "bold+<https://a.jp>{資料}")
        XCTAssertEqual(inline("https://a.jp/x_y?b=1。次"), "<https://a.jp/x_y?b=1>{https://a.jp/x_y?b=1}。次")
        XCTAssertEqual(inline("(https://a.jp/)."), "(<https://a.jp/>{https://a.jp/}).")
        XCTAssertEqual(inline("<https://a.jp/2>へ"), "<https://a.jp/2>{https://a.jp/2}へ")
        XCTAssertEqual(inline("![図](https://a.jp/i.png)"), "<https://a.jp/i.png>{図}")
        XCTAssertEqual(inline("`https://a.jp/3` `curl https://a.jp`"), "code+<https://a.jp/3>{https://a.jp/3} code{curl https://a.jp}")
    }

    func testReadsNestedAndEscapedLinks() {
        XCTAssertEqual(inline("[x](https://a.jp/a\\(b\\)\\_c)"), "<https://a.jp/a(b)_c>{x}")
        XCTAssertEqual(inline("[[1]](https://a.jp)"), "<https://a.jp>{[1]}")
        XCTAssertEqual(inline("[x](<https://a.jp/b> 'y')"), "<https://a.jp/b>{x}")
        XCTAssertEqual(inline("[![図](https://a.jp/i.png)](https://a.jp)"), "<https://a.jp>{図}")
    }

    func testReadsCharacterReferencesOutsideCode() {
        XCTAssertEqual(inline("[A&amp;B](https://a.jp/?a=1&amp;b=2)"), "<https://a.jp/?a=1&b=2>{A&B}")
        XCTAssertEqual(inline("&lt;b&gt; &amp;lt; R&D &#x202e; `&amp;`"), "<b> &lt; R&D &#x202e; code{&amp;}")
    }

    func testOnlyWebAndMailLinksOpen() {
        XCTAssertTrue(["https://a.jp", "HTTP://a.jp", "mailto:a@a.jp"].allSatisfy(MarkdownInline.openable))
        XCTAssertFalse(["intent://x", "tel:110", "javascript:1", "file:///x", "/docs/a.md"].contains(where: MarkdownInline.openable))
    }

    func testALongReplyIsReadQuickly() {
        let start = Date()
        for piece in ["**太字** と `code` と [a](https://a.jp)\n", "[", "*a ", "`a ", "**a ", "(https://a.jp/", "a", "*", "_", "`", "()", "- ", "[x](", "[x](<", ")"] {
            for case .paragraph(let text) in MarkdownBlock.parse("[a](https://a" + String(repeating: piece, count: 10_000 / piece.count)) {
                _ = MarkdownInline.parse(text)
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }
}
