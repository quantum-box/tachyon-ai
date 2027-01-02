package com.quantumbox.tachyonai

import java.util.concurrent.TimeUnit
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ChatApiTest {
    private val server = MockWebServer()
    private var access = "first"
    private val api = TachyonApi("tn_one", { access }, server.url("/"))

    @After fun stop() = server.shutdown()

    @Test fun listsAndCreatesWithCurrentTokenAndTenant() = runBlocking {
        server.enqueue(MockResponse().setBody("""{"models":[{"id":"m1"}]}"""))
        server.enqueue(MockResponse().setBody("""{"sessions":[{"id":"s1","name":null}]}"""))
        server.enqueue(MockResponse().setBody("""{"session_id":"s2"}"""))

        assertEquals(listOf(Model("m1", "m1")), api.models())
        val models = server.takeRequest()
        assertEquals("/v1/llms/models", models.path)
        assertEquals("Bearer first", models.getHeader("Authorization"))

        access = "refreshed"
        assertEquals(listOf(Session("s1", "新規チャット")), api.sessions())
        val sessions = server.takeRequest()
        assertEquals("/v1/llms/sessions?limit=50&offset=0", sessions.path)
        assertEquals("Bearer refreshed", sessions.getHeader("Authorization"))
        assertEquals("tn_one", sessions.getHeader("x-operator-id"))
        assertEquals("s2", api.create())
        val create = server.takeRequest()
        assertEquals("POST", create.method)
        assertEquals("/v1/llms/sessions", create.path)
        assertEquals("{}", create.body.readUtf8())
    }

    @Test fun requestsOlderHistoryUsingServerOffset() = runBlocking {
        server.enqueue(MockResponse().setBody("""{"sessions":[]}"""))
        assertTrue(api.sessions(50).isEmpty())
        assertEquals("/v1/llms/sessions?limit=50&offset=50", server.takeRequest().path)
    }

    @Test fun projectContextStaysOutOfSessionMetadataAndIsSentOnlyWithTheTurn() = runBlocking {
        val project = ChatProject("mobile", "Android", "日本語で", listOf(ProjectText("計画.txt", "対象は端末")))
        server.enqueue(MockResponse().setBody("""{"sessions":[{"id":"s","name":"予定","metadata":{"project_id":"mobile"}}]}"""))
        server.enqueue(MockResponse().setBody("""{"session_id":"s"}"""))
        server.enqueue(MockResponse().setBody("data: {\"type\":\"done\"}\n\n"))
        assertEquals(Session("s", "予定", "mobile"), api.sessions().single())
        server.takeRequest()
        val id = api.create(project.id)
        val create = JSONObject(server.takeRequest().body.readUtf8())
        assertEquals(setOf("metadata"), create.keys().asSequence().toSet())
        val metadata = create.getJSONObject("metadata")
        assertEquals("mobile", metadata.getString("project_id"))
        assertEquals(1, metadata.length())

        api.execute(id, "質問", "m", null, project).toList()
        val request = server.takeRequest()
        assertEquals("tn_one", request.getHeader("x-operator-id"))
        val body = JSONObject(request.body.readUtf8())
        assertEquals("日本語で", body.getString("user_custom_instructions"))
        val file = body.getJSONArray("attachments").getJSONObject(0)
        assertEquals("計画.txt", file.getString("filename"))
        assertEquals("text/plain", file.getString("content_type"))
        assertEquals("対象は端末", java.util.Base64.getDecoder().decode(file.getString("data")).decodeToString())
    }

    @Test fun explicitAttachmentsAreSentWithTheTurn() = runBlocking {
        server.enqueue(MockResponse().setBody("data: {\"type\":\"done\"}\n\n"))
        val photo = ChatAttachment("photo", "写真.jpg", "image/jpeg", byteArrayOf(1, 2, 3))
        api.execute("s", "見て", "m", null, attachments = listOf(photo)).toList()
        val body = JSONObject(server.takeRequest().body.readUtf8())
        val file = body.getJSONArray("attachments").getJSONObject(0)
        assertEquals("写真.jpg", file.getString("filename"))
        assertEquals("image/jpeg", file.getString("content_type"))
        assertEquals("AQID", file.getString("data"))
    }

    @Test fun historyOmitsProgressAndSubagentsButKeepsTurnsAfterAnError() = runBlocking {
        server.enqueue(MockResponse().setBody("""
            {"messages":[
              {"type":"user","text":"質問"},
              {"type":"thinking"},
              {"type":"say","agent":"other","text":"nested"},
              {"type":"error","code":"PAYMENT_REQUIRED"},
              {"type":"user","text":"もう一度"},
              {"type":"ask","text":"色は？","options":["赤","青"]}
            ]}
        """.trimIndent()))
        val events = api.history("s1")
        assertEquals(Event.User("質問"), events.first())
        assertTrue((events[1] as Event.Text).text.contains("課金"))
        assertEquals(listOf(
            Event.User("もう一度"), Event.Text("色は？"), Event.Options(listOf("赤", "青"))
        ), events.drop(2))
        assertEquals("/v1/llms/sessions/s1/agent/messages?limit=500&offset=0", server.takeRequest().path)
    }

    @Test fun streamsOnlyMainReplyAndSendsOnlyWebTools() = runBlocking {
        server.enqueue(MockResponse().setBody("""
            : heartbeat

            data: {"type":"thinking"}

            data: {"type":"tool_call","tool_name":"web_search"}

            data: {"type":"say","text":"非表示","agent":"helper"}

            data: {"type":"say","text":"あ"}

            data: {"type":"attempt_completion","result":"い"}

            event: done
            data:

            data: {"type":"say","text":"after"}
        """.trimIndent()))
        val events = api.execute("s2", "テスト", "openai/gpt-6", "high").toList()
        assertEquals(Event.Accepted, events.first())
        assertTrue(events[1] is Event.Activity && events[2] is Event.Activity)
        assertEquals(listOf(Event.Text("あ"), Event.Text("い", true)), events.drop(3))
        val request = server.takeRequest()
        assertEquals("POST", request.method)
        assertEquals("/v1/llms/sessions/s2/agent/execute", request.path)
        assertEquals("text/event-stream", request.getHeader("Accept"))
        val body = JSONObject(request.body.readUtf8())
        assertEquals("テスト", body.getString("task"))
        assertEquals("openai/gpt-6", body.getString("model"))
        assertEquals("high", body.getString("reasoning_effort"))
        val tools = body.getJSONArray("tool_access")
        assertEquals(listOf("web_search", "url_fetch"), List(tools.length()) {
            val tool = tools.getJSONObject(it)
            assertEquals("builtin", tool.getString("type"))
            tool.getString("name")
        })
    }

    @Test fun neverReplaysFailedTurnEvenWhenRetryAfterIsZero() = runBlocking {
        server.enqueue(MockResponse().setResponseCode(503).addHeader("Retry-After", "0"))
        server.enqueue(MockResponse().setBody("data: {\"type\":\"done\"}\n\n"))
        val events = mutableListOf<Event>()
        val error = runCatching { api.execute("s", "task", "other", "high").toList(events) }.exceptionOrNull()
        assertTrue(events.isEmpty())
        assertTrue(error is ApiError)
        assertEquals(1, server.requestCount)
        assertFalse(JSONObject(server.takeRequest().body.readUtf8()).has("reasoning_effort"))
    }

    @Test fun keepsPartialTextOnServerErrorOrPrematureEof() = runBlocking {
        for (end in listOf("", "data: {\"type\":\"error\"}\n\n")) {
            server.enqueue(MockResponse().setBody("data: {\"type\":\"say\",\"text\":\"partial\"}\n\n$end"))
            val events = mutableListOf<Event>()
            val error = runCatching {
                api.execute("s", "task", "other", null).toList(events)
            }.exceptionOrNull()
            assertTrue(error is ApiError)
            assertEquals(listOf(Event.Accepted, Event.Text("partial")), events)
        }
    }

    @Test fun unauthorizedRequiresLogin() = runBlocking {
        server.enqueue(MockResponse().setResponseCode(401))
        assertTrue(runCatching { api.sessions() }.exceptionOrNull() is AuthExpired)
    }

    @Test fun cancellingSilentStreamDoesNotWaitForTimeout() = runBlocking {
        server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE))
        val job = launch(kotlinx.coroutines.Dispatchers.IO) { api.execute("s", "task", "m", null).toList() }
        assertTrue(server.takeRequest(5, TimeUnit.SECONDS) != null)
        withTimeout(5_000) { job.cancelAndJoin() }
        assertTrue(job.isCancelled)
    }
}
