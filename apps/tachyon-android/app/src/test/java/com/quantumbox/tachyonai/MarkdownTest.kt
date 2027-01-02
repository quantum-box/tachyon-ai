package com.quantumbox.tachyonai

import com.quantumbox.tachyonai.MarkdownBlock.*
import com.quantumbox.tachyonai.MarkdownStyle.*
import org.junit.Assert.*
import org.junit.Test

class MarkdownTest {
    private fun blocks(text: String) = MarkdownBlock.parse(text.trimIndent())

    /** Writes the spans as `bold{text}` to compare them at a glance. */
    private fun inline(text: String) = MarkdownInline.parse(text).joinToString("") { span ->
        val marks = span.styles.sorted().map { it.name.lowercase() } + listOfNotNull(span.link?.let { "<$it>" })
        if (marks.isEmpty()) span.text else marks.joinToString("+") + "{${span.text}}"
    }

    @Test fun whatAPersonTypedOnlyGetsItsAddressesLinked() {
        assertEquals(listOf(MarkdownSpan("**見て** "), MarkdownSpan("https://a.jp/1", link = "https://a.jp/1"),
            MarkdownSpan("。xhttps://a.jp と "), MarkdownSpan("http://b.jp", link = "http://b.jp")),
            MarkdownInline.addresses("**見て** https://a.jp/1。xhttps://a.jp と http://b.jp"))
        assertEquals(listOf(MarkdownSpan("hi")), MarkdownInline.addresses("hi"))
    }

    @Test fun readsEveryBlock() {
        assertEquals(listOf(
            Heading(2, "手順"), Paragraph("最初の行\n次の行"),
            Items(0, listOf(MarkdownItem("•", "一つ目\n続き"), MarkdownItem("•", "二つ目"))),
            Items(1, listOf(MarkdownItem("•", "入れ子"))),
            Items(0, listOf(MarkdownItem("1.", "番号"), MarkdownItem("☑", "済み"), MarkdownItem("☐", "まだ"))),
            Quote("引用\n二行目"), Rule, Table(listOf(listOf("名前", "値"), listOf("a|b", "`x|y`"))),
            Code("kotlin", "val a = 1\n\n  # not a heading"), Paragraph("終わり"),
        ), blocks("""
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
        """))
    }

    @Test fun codeKeepsOnlyItsOwnIndentAndSurvivesAnUnfinishedReply() {
        assertEquals(listOf(Items(0, listOf(MarkdownItem("1.", "実行"))), Code("sh", "if a\n  b")),
            blocks("1. 実行\n   ```sh\n   if a\n     b\n   ```"))
        assertEquals(listOf(Code("", "a\n```\nb")), blocks("````\na\n```\nb\n````"))
        assertEquals(listOf(Code("rust", "fn main() {")), blocks("```rust\nfn main() {"))
    }

    @Test fun aBarInsideCodeDoesNotSplitTheCell() {
        assertEquals(listOf(Table(listOf(listOf("``a|b``", "c"), listOf("`a|b`", "d"), listOf("`a", "e")))),
            blocks("| ``a|b`` | c |\n| `a\\|b` | d |\n| `a | e |"))
    }

    @Test fun ordinaryTextIsNotABlock() {
        for (text in listOf("#タグ", "-5度", "1.5倍", "| だけ", "2026年", "")) {
            assertEquals(if (text.isEmpty()) emptyList() else listOf(Paragraph(text)), blocks(text))
        }
    }

    @Test fun readsInlineMarks() {
        assertEquals("これは bold{重要} です", inline("これは **重要** です"))
        assertEquals("bold{「A」}とbold{「B」}を", inline("**「A」**と**「B」**を"))
        assertEquals("bold+code{main}は", inline("**`main`**は"))
        assertEquals("italic{a }bold+italic{b}italic{ c}", inline("*a **b** c*"))
        assertEquals("bold+italic{x}", inline("***x***"))
        assertEquals("strike{古い}", inline("~~古い~~"))
        assertEquals("code{a**b**}", inline("`a**b**`"))
        assertEquals("code{a`b}", inline("``a`b``"))
    }

    @Test fun marksWithoutAPartnerStayAsWritten() {
        for (text in listOf("**途中", "`途中", "2 * 3 * 4", "2*3*4", "2 ** 3", "snake_case_name", "[リンク](/a", "a ~ b", "[x] y", "_foo my_var")) {
            assertEquals(text, inline(text))
        }
        assertEquals("*x*", inline("\\*x\\*"))
    }

    @Test fun readsLinksAndBareAddresses() {
        assertEquals("<https://a.jp/b_(c)>{資料}を見る", inline("[資料](https://a.jp/b_(c))を見る"))
        assertEquals("bold+<https://a.jp>{資料}", inline("**[資料](https://a.jp)**"))
        assertEquals("<https://a.jp/x_y?b=1>{https://a.jp/x_y?b=1}。次", inline("https://a.jp/x_y?b=1。次"))
        assertEquals("(<https://a.jp/>{https://a.jp/}).", inline("(https://a.jp/)."))
        assertEquals("<https://a.jp/2>{https://a.jp/2}へ", inline("<https://a.jp/2>へ"))
        assertEquals("<https://a.jp/i.png>{図}", inline("![図](https://a.jp/i.png)"))
        assertEquals("code+<https://a.jp/3>{https://a.jp/3} code{curl https://a.jp}", inline("`https://a.jp/3` `curl https://a.jp`"))
        assertEquals("</a>{題}", inline("[題](/a \"説明\")"))
    }

    @Test fun readsNestedAndEscapedLinks() {
        assertEquals("<https://a.jp/a(b)_c>{x}", inline("[x](https://a.jp/a\\(b\\)\\_c)"))
        assertEquals("<https://a.jp>{[1]}", inline("[[1]](https://a.jp)"))
        assertEquals("<https://a.jp/b>{x}", inline("[x](<https://a.jp/b> 'y')"))
        assertEquals("<https://a.jp>{図}", inline("[![図](https://a.jp/i.png)](https://a.jp)"))
    }

    @Test fun readsCharacterReferencesOutsideCode() {
        assertEquals("<https://a.jp/?a=1&b=2>{A&B}", inline("[A&amp;B](https://a.jp/?a=1&amp;b=2)"))
        assertEquals("<b> &lt; R&D &#x202e; code{&amp;}", inline("&lt;b&gt; &amp;lt; R&D &#x202e; `&amp;`"))
    }

    @Test fun onlyWebAndMailLinksOpen() {
        assertTrue(listOf("https://a.jp", "HTTP://a.jp", "mailto:a@a.jp").all(MarkdownInline::openable))
        assertFalse(listOf("intent://x", "tel:110", "javascript:1", "file:///x", "/docs/a.md").any(MarkdownInline::openable))
    }

    @Test fun aLongReplyIsReadQuickly() {
        val start = System.nanoTime()
        for (piece in listOf("**太字** と `code` と [a](https://a.jp)\n", "[", "*a ", "`a ", "**a ", "(https://a.jp/", "a", "*", "_", "`", "()", "- ", "[x](", "[x](<", ")")) {
            blocks("[a](https://a" + piece.repeat(40_000 / piece.length)).forEach { if (it is Paragraph) MarkdownInline.parse(it.text) }
        }
        assertEquals(listOf(Rule), blocks("- ".repeat(20_000)))
        assertTrue((System.nanoTime() - start) / 1e9 < 5)
    }
}
