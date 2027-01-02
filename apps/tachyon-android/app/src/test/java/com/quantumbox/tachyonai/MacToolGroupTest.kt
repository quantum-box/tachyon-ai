package com.quantumbox.tachyonai

import org.junit.Assert.*
import org.junit.Test

class MacToolGroupTest {
    private fun tool(id: String, name: String, title: String = "x", status: String = "done") =
        MacItem(id, "tool", "", title, status = status, name = name)

    private fun group(vararg tools: MacItem) = MacRow.of(tools.toList()).single() as MacRow.Tools

    @Test fun onlyWhatIsVisibleSeparatesTools() {
        val rows = MacRow.of(listOf(
            MacItem("u", "user", "hi"), tool("1", "bash"), MacItem("e", "assistant", ""), MacItem("n", "newer", "?"),
            tool("2", "bash"), MacItem("a", "assistant", "text"), tool("3", "read"),
            MacItem("w", "notice", "oops"), tool("4", "bash"),
        ))
        assertEquals(listOf("u", "1+2", "a", "3", "w", "4"), rows.map { row ->
            when (row) {
                is MacRow.Item -> row.item.id
                is MacRow.Tools -> row.steps.joinToString("+") { it.id }
            }
        })
    }

    @Test fun summaryCountsWhatWasDone() {
        val mixed = group(tool("1", "grep"), tool("2", "bash"), tool("3", "edit", "a.rs"), tool("4", "edit", "a.rs"),
            tool("5", "find"), tool("6", "mcp_call"))
        assertEquals("検索2件 · コマンド1件 · 変更1件 · その他1件", mixed.summary)
        assertNull(mixed.problems)
        assertFalse(mixed.running)

        val troubled = group(tool("1", "bash", "a", "failed"), tool("2", "bash", "b", "denied"),
            tool("3", "edit", "a.rs", "failed"), tool("4", "bash", "c", "running"))
        assertEquals("2件のコマンドを実行", troubled.summary)
        assertEquals("2件失敗 · 1件拒否", troubled.problems)
        assertTrue(troubled.running)

        assertEquals("", group(tool("1", "bash", "a", "denied"), tool("2", "bash", "b", "denied")).summary)
    }

    @Test fun theLastToolsStayLiveWhileTheSessionWorks() {
        fun live(rows: List<MacRow>) = rows.map { it is MacRow.Tools && it.live }
        val items = listOf(tool("1", "bash"), MacItem("a", "assistant", "text"), tool("2", "bash"), tool("3", "bash"),
            MacItem("e", "assistant", ""))
        val rows = MacRow.of(items, working = true)
        assertEquals(listOf(false, false, true), live(rows))
        val last = rows.last() as MacRow.Tools
        assertFalse(last.running)
        assertEquals("2件のコマンドを実行中", last.compactTitle)
        assertFalse(live(MacRow.of(items)).any { it })
        val asked = MacItem("u", "user", "hi")
        assertFalse(live(MacRow.of(items + asked, working = true)).any { it })
        assertEquals(listOf(true, false), live(MacRow.of(listOf(tool("1", "bash", "x", "running"), asked), working = true)))
    }

    @Test fun onlyAReaderFarFromTheEndIsLedBack() {
        assertFalse(isFar(400, 800))
        assertTrue(isFar(401, 800))
    }

    @Test fun compactTitleTracksProgressWithoutShowingArguments() {
        assertEquals("コマンドを実行中", group(tool("1", "bash", "private", "running")).compactTitle)
        assertEquals("15件のコマンドを実行", group(*(1..15).map { tool(it.toString(), "bash") }.toTypedArray()).compactTitle)
        val mixed = group(tool("1", "read"), tool("2", "bash", "x", "failed"), tool("3", "bash", "y", "running"))
        assertEquals("3件の操作を実行中", mixed.compactTitle)
        assertEquals("1件失敗", mixed.problems)
        assertEquals("1件の操作", group(tool("1", "edit", "private", "denied")).compactTitle)
    }

    @Test fun titleLeavesOutOnlyTheSessionsFolder() {
        fun title(text: String, name: String = "bash") = toolTitle(tool("1", name, text), "/Users/me/git/pi-rs")
        assertEquals("grep -n x", title("cd /Users/me/git/pi-rs && grep -n x"))
        assertEquals("grep -n x", title("cd '/Users/me/git/pi-rs'\n&& grep -n x"))
        for (kept in listOf("cd /Users/me/git/pi-rs-old && rm x", "cd /Users/me/git/pi-rs/a && rm x",
            "cd /Users/me/git/pi-rs; ls", "cd /Users/me/git/pi-rs")) assertEquals(kept, title(kept))
        assertEquals("cd /Users/me/git/pi-rs && x", title("cd /Users/me/git/pi-rs && x", "other"))
        assertEquals("read", title("", "read"))
    }
}
