package com.quantumbox.tachyonai

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ApprovalTest {
    private fun row() = JSONObject("""{"id":"a","tool":"edit","folder":"p","detail":"x","expires_at":100,"complete":true}""")

    @Test fun everyRuleCombination() {
        val rows = requireNotNull(javaClass.getResourceAsStream("/approval.csv")).bufferedReader()
            .use { it.readLines().drop(1) }
        assertEquals(128, rows.distinct().size)
        rows.forEach { line ->
            val values = line.split(",").map { it == "1" }
            val decision = if (values[0]) Decision.Session else Decision.Deny
            val approval = Approval(row().put("complete", values[2]).put("can_allow_session", values[5]))
            val now = if (values[4]) 99L else 100L
            assertEquals(line, values[7], approval.allows(decision, values[1], values[3], values[6], now))
            if (values[0] && values[5]) {
                assertEquals(line, values[7], Approval(row().put("complete", values[2]))
                    .allows(Decision.Once, values[1], values[3], values[6], now))
            }
        }
    }

    @Test fun aCommandIsAllowedForGoodOnlyWhenTheMacOffersIt() {
        fun allows(approval: Approval, current: Boolean = true, seen: Boolean = true, verified: Boolean = true, now: Long = 99) =
            approval.allows(Decision.Always, current, seen, verified, now)
        assertFalse(allows(Approval(row().put("can_allow_session", true))))
        assertFalse(allows(Approval(row().put("can_allow_always", "true"))))
        val offered = row().put("can_allow_always", true)
        assertTrue(allows(Approval(offered)))
        assertFalse(Approval(offered).allows(Decision.Session, true, true, true, 99))
        assertFalse(allows(Approval(offered), current = false))
        assertFalse(allows(Approval(offered), seen = false))
        assertFalse(allows(Approval(offered), verified = false))
        assertFalse(allows(Approval(offered), now = 100))
        assertFalse(allows(Approval(offered.put("complete", false))))
    }

    @Test fun aReasonIsOnlyShownWhenThereIsOne() {
        assertNull(Approval(row()).reason)
        assertNull(Approval(row().put("reason", JSONObject.NULL)).reason)
        assertNull(Approval(row().put("reason", " ")).reason)
        assertEquals("実行しますか？", Approval(row().put("reason", "実行しますか？")).reason)
        assertTrue(Approval(row()).changesFile)
        assertFalse(Approval(row().put("tool", "bash")).changesFile)
    }

    @Test fun onlyAShortRequestIsAnsweredInTheCard() {
        assertTrue(Approval(row()).fitsCard)
        assertFalse(Approval(row().put("complete", false)).fitsCard)
        assertFalse(Approval(row().put("detail", "x".repeat(4001))).fitsCard)
        assertFalse(Approval(row().put("detail", "x\n".repeat(60))).fitsCard)
        assertFalse(Approval(row().put("diff", "+x\n".repeat(60))).fitsCard)
    }

    @Test fun incompleteRequestsCannotBeApproved() {
        for (invalid in listOf(row().put("diff", 7), row().put("complete", "true"), row().put("detail", JSONObject.NULL))) {
            assertFalse(Approval(invalid).allows(Decision.Once, true, true, true, 99))
        }
        assertEquals("ls⟨U+202E⟩x", visible("ls\u202ex"))
    }
}
