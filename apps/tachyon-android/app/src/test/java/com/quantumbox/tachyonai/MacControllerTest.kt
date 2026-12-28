package com.quantumbox.tachyonai

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.runCurrent
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class MacControllerTest {
    private class Host : Macs, MacPeer {
        private val inbox = Channel<JSONObject>(Channel.UNLIMITED)
        private val host = MacHost("mac", "Mac", true)
        val calls = mutableListOf<String>()
        var failOnPrompt = false

        override suspend fun hosts() = listOf(host)
        override suspend fun pair(link: RemoteLink, confirm: (String) -> Unit) = error("Already paired")
        override suspend fun remove(host: String) = error("Not requested")
        override suspend fun connect(host: String) = this
        override fun close() { inbox.close() }
        override suspend fun receive() = inbox.receive()

        fun append(seq: Int, text: String) {
            val event = JSONObject().put("type", "append").put("id", "1").put("text", text)
            inbox.trySend(JSONObject().put("session", "s").put("epoch", "e").put("seq", seq).put("event", event))
        }

        override suspend fun send(message: JSONObject) {
            val method = message.getString("method")
            calls.add(method)
            val result = when (method) {
                "hello" -> JSONObject("""{"protocol":1,"folders":[]}""")
                "sessions.list" -> JSONObject("""{"sessions":[{"id":"s"}]}""")
                "session.open" -> {
                    val first = calls.count { it == method } == 1
                    if (first) append(1, "です")
                    JSONObject("""
                        {
                          "session":{"id":"s","title":"作業","state":"waiting"},
                          "reset":true,"seq":${if (first) 0 else 4},"epoch":"e","mode":"confirm",
                          "items":[{"kind":"assistant","id":"1","text":"${if (first) "確認中" else "再取得"}"}],
                          "approvals":[{"id":"a","tool":"edit","folder":"project","detail":"README",
                            "complete":true,"can_allow_session":true,"expires_at":4102444800000}]
                        }
                    """)
                }
                "session.prompt" -> {
                    if (failOnPrompt) return close()
                    JSONObject()
                }
                else -> JSONObject()
            }
            inbox.send(JSONObject().put("id", message.getString("id")).put("result", result))
        }
    }

    @Test fun buffersWhileOpeningAndReplacesTheSessionAfterAGap() = runTest {
        val host = Host()
        val mac = MacController(host, backgroundScope) { fail() }
        mac.refresh()
        runCurrent()
        mac.connect(mac.hosts!!.single())
        runCurrent()
        assertTrue(mac.online)
        mac.open("s")
        runCurrent()
        val before = mac.session!!
        assertEquals("確認中です", before.items.single().text)
        host.append(1, "重複")
        runCurrent()
        assertEquals("確認中です", before.items.single().text)
        host.append(4, "欠落")
        runCurrent()
        val current = mac.session!!
        assertEquals("再取得", current.items.single().text)
        mac.answer(before, before.approvals.single(), Decision.Once, seen = true, verified = true)
        mac.answer(current, current.approvals.single(), Decision.Once, seen = false, verified = true)
        mac.answer(current, current.approvals.single(), Decision.Once, seen = true, verified = false)
        runCurrent()
        assertFalse("approval.answer" in host.calls)
        mac.answer(current, current.approvals.single(), Decision.Once, seen = true, verified = true)
        runCurrent()
        assertTrue(current.approvals.isEmpty())
        assertEquals(1, host.calls.count { it == "approval.answer" })
        mac.close()
    }

    @Test fun aLostAnswerNeverReplaysAnActionOrClearsTheDraft() = runTest {
        val host = Host().apply { failOnPrompt = true }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.connect(host.hosts().single())
        runCurrent()
        mac.open("s")
        runCurrent()
        mac.drafts["s"] = "依頼"
        mac.prompt()
        runCurrent()
        assertEquals(1, host.calls.count { it == "session.prompt" })
        assertEquals("依頼", mac.drafts["s"])
        assertFalse(mac.online)
        assertNull(mac.session)
        assertNotNull(mac.problem)
        mac.close()
        assertTrue(mac.drafts.isEmpty())
    }
}
