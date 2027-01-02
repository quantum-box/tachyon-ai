package com.quantumbox.tachyonai

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MacUsageTest {
    @Test
    fun parsesProvidersAndFormatsWindows() {
        val raw = JSONObject(
            """
            {
              "checked_at": 1799000000,
              "providers": [
                {
                  "agent": "antigravity",
                  "name": "Antigravity (Google AI)",
                  "groups": [
                    {
                      "name": "Gemini Models",
                      "detail": "Gemini Neon, Gemini Helium",
                      "windows": [
                        {"id": "gemini-5h", "window": "5h", "window_minutes": 300, "remaining_percent": 92.4, "used_percent": 7.6, "resets_at": 1799014400},
                        {"id": "gemini-weekly", "window": "weekly", "window_minutes": 10080, "remaining_percent": 71.0, "used_percent": 29.0, "resets_at": 1799400000}
                      ]
                    }
                  ]
                },
                {
                  "agent": "codex",
                  "name": "Codex",
                  "plan": "Pro",
                  "groups": [
                    {
                      "name": "Codex",
                      "windows": [
                        {"id": "codex-primary", "window": "weekly", "window_minutes": 10080, "remaining_percent": 0.0, "used_percent": 100.0, "resets_at": 1799371675}
                      ]
                    }
                  ],
                  "credits": {"has_credits": false, "unlimited": false, "balance": "0"}
                }
              ]
            }
            """.trimIndent(),
        )
        val usage = MacUsage.from(raw)
        assertEquals(1799000000L, usage.checkedAt)
        assertEquals(2, usage.providers.size)

        val agy = usage.providers[0]
        assertEquals(WorkAgent.Antigravity, agy.workAgent)
        assertEquals("5時間枠", agy.groups[0].windows[0].label)
        assertEquals("残り 92%", agy.groups[0].windows[0].remainingText)
        assertEquals("週間枠", agy.groups[0].windows[1].label)

        val codex = usage.providers[1]
        assertEquals("Pro", codex.plan)
        assertEquals("残り 0%", codex.groups[0].windows[0].remainingText)

        val reset = formatResetTime(1799000000L + 3 * 3600 + 15 * 60, nowEpochSeconds = 1799000000L)
        assertTrue(reset.startsWith("あと3時間15分"))
    }
}
