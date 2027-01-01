package com.quantumbox.tachyonai

import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class McpAppTest {
    private val chunk = JSONObject("""{"type":"tool_result","tool_id":"t1","result":"hidden","mcp_app":{
        "app_id":"app_1","server_name":"mp_custom_demo","tool_name":"show","resource_uri":"ui://demo/view",
        "arguments":{"q":"</script>"},"tool_result":{"content":[]}}}""")
    private val template = "<script>${McpAppPage.PLACEHOLDER}</script>"

    private class Opened(val page: McpAppPage, val token: String, val asked: List<JSONObject>,
                         val told: List<JSONObject>, val links: List<String>, val suggested: List<String>)

    private fun TestScope.opened(): Opened {
        val asked = mutableListOf<JSONObject>()
        val told = mutableListOf<JSONObject>()
        val links = mutableListOf<String>()
        val suggested = mutableListOf<String>()
        val page = McpAppPage(McpAppView.read(chunk.getJSONObject("mcp_app"))!!, this, { _, body ->
            asked.add(JSONObject(body.toString()))
            JSONObject(when {
                body.getString("action") == "open" -> """{"status":"page","html":"<p>","csp":{}}"""
                body.optBoolean("confirmed") || body.getString("action") == "read" -> """{"status":"result","result":{"n":1}}"""
                else -> """{"status":"confirmation_required","tool_name":"save"}"""
            })
        }, {}, suggested::add, links::add)
        page.tell = { told.add(JSONObject(it)) }
        page.open(template, dark = false)
        runCurrent()
        val json = page.html!!.removeSurrounding("<script>", "</script>")
        assertFalse("nothing in the data ends the script", '<' in json)
        val config = JSONObject(json)
        assertEquals("</script>", config.getJSONObject("arguments").getString("q"))
        return Opened(page, config.getString("token"), asked, told, links, suggested)
    }

    private fun Opened.say(json: String, token: String = this.token) =
        page.receive(JSONObject(json).put("token", token).toString())

    @Test fun aBotRowKeepsThePageAndNothingElseOfAResult() {
        val log = BotLog()
        log.append(JSONObject("""{"type":"say","text":"前"}"""))
        log.append(JSONObject("""{"type":"tool_result","result":"hidden"}"""))
        log.append(chunk)
        log.append(JSONObject("""{"type":"say","text":"後"}"""))
        assertEquals(listOf("前", "", "後"), log.rows.map { it.raw })
        assertEquals("demo", log.rows[1].app?.service)
    }

    @Test fun aCallThatMayChangeSomethingWaitsForThePerson() = runTest {
        val opened = opened()
        opened.say("""{"type":"call","id":"1","tool":"save","arguments":{"a":1}}""")
        runCurrent()
        assertEquals(2, opened.asked.size)
        opened.page.decide(opened.page.questions.single(), false)
        runCurrent()
        assertEquals(2, opened.asked.size)
        assertEquals("利用者が許可しませんでした", opened.told.single().getString("error"))

        opened.say("""{"type":"call","id":"2","tool":"save","arguments":{"a":1}}""")
        runCurrent()
        opened.page.decide(opened.page.questions.single(), true)
        runCurrent()
        assertTrue(opened.asked.last().getBoolean("confirmed"))
        assertEquals(1, opened.told.last().getJSONObject("result").getInt("n"))
        assertTrue(opened.page.questions.isEmpty())
    }

    @Test fun onlyTheHostDocumentIsHeard() = runTest {
        val opened = opened()
        opened.say("""{"type":"call","id":"1","tool":"save"}""", token = "guess")
        opened.page.receive("not json")
        runCurrent()
        assertEquals(1, opened.asked.size)
        opened.say("""{"type":"size","height":9999}""")
        assertEquals(720, opened.page.height)
    }

    @Test fun aLinkWaitsForThePersonAndTextGoesToTheComposer() = runTest {
        val opened = opened()
        opened.say("""{"type":"link","id":"1","url":"intent://x"}""")
        runCurrent()
        assertTrue(opened.page.questions.isEmpty())
        opened.say("""{"type":"link","id":"2","url":"https://example.com/a"}""")
        opened.say("""{"type":"message","id":"3","text":"こんにちは"}""")
        runCurrent()
        assertTrue(opened.links.isEmpty())
        opened.page.decide(opened.page.questions.single(), true)
        runCurrent()
        assertEquals(listOf("https://example.com/a"), opened.links)
        assertEquals(listOf("こんにちは"), opened.suggested)
    }
}
