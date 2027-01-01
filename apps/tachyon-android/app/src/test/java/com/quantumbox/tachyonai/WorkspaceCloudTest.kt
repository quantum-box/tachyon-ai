package com.quantumbox.tachyonai

import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class WorkspaceCloudTest {
    @Test fun onlyFoldersTheSystemClearsAreTemporary() {
        for (path in listOf("/tmp", "/tmp/check", "/private/tmp/check", "/private/var/folders/ab/T/gpt-6.d", "/var/tmp/x"))
            assertTrue(path, temporaryFolder(path))
        for (path in listOf("", "/Users/me/git/pi-rs", "/Users/me/tmp", "/tmpfiles/x", "/private/etc"))
            assertFalse(path, temporaryFolder(path))
    }

    @Test fun theAgentOfASessionIsReadAndAnUnknownOneIsLeftOut() {
        assertEquals(WorkAgent.Pi, WorkAgent.of(JSONObject()))
        assertEquals(WorkAgent.ClaudeCode, WorkAgent.of(JSONObject().put("agent", "claude-code")))
        assertEquals(WorkAgent.Codex, WorkAgent.of(JSONObject().put("agent", "codex")))
        assertEquals(WorkAgent.Antigravity, WorkAgent.of(JSONObject().put("agent", "antigravity")))
        assertEquals(null, WorkAgent.of(JSONObject().put("agent", "another")))
        assertEquals(null, WorkAgent.of(null as String?))
    }

    @Test fun aRepositoryIsOneGroupOnEveryComputer() {
        fun place(computer: String, path: String, repository: String?) =
            ProjectPlace(computer, path.substringAfterLast('/'), path, repository)
        assertEquals(1, groupKeys(listOf(
            place("mac", "/Users/me/git/app", "acme/app"), place("mac", "/Users/me/worktrees/fix-1", "Acme/App"),
            place("server", "/home/user/app", null), place("cloud", "acme/app", "acme/app"))).toSet().size)
        assertEquals("other owners, an unclear name and folders without a repository", 5, groupKeys(listOf(
            place("mac", "/a/app", "acme/app"), place("mac", "/b/app", "me/app"), place("server", "/app", null),
            place("mac", "/a/notes", ""), place("server", "/a/notes", ""))).toSet().size)
        assertEquals("older computers go by the folder's name", 1, groupKeys(listOf(
            place("mac", "/a/lib", null), place("server", "/b/Lib", null))).toSet().size)
    }

    private val server = MockWebServer()
    private val cloud = WorkspaceCloud(TenantApi("tenant", { "access" }, server.url("/")))
    private val caps = """{"can_create":true,"can_select_repository":true,"can_cancel":true,"can_clone_private_repositories":false}"""
    private val first = """{"coding_job_id":"j1","session_key":"s","prompt_preview":"First","created_at":"01","updated_at":"03","status":"succeeded","repository_url":"https://github.com/team/app"}"""
    private val second = """{"coding_job_id":"j2","session_key":"s","created_at":"02","updated_at":"04","status":"running","session_title":"Work"}"""

    @After fun close() = server.shutdown()

    private suspend fun load() {
        server.enqueue(MockResponse().setBody("""{"capabilities":$caps,"jobs":[$second,$first],"next_cursor":"C+/="}"""))
        cloud.refresh()
        val list = server.takeRequest()
        assertEquals("/v1/agent/cloud-coding-jobs?limit=50&archived=false", list.path)
        assertEquals("tenant", list.getHeader("x-operator-id"))
    }

    @Test fun groupsJobsBySessionAndUsesNewestStatusAcrossPages() = runBlocking {
        load()
        val session = cloud.sessions.single()
        assertEquals("team/app", session.repo)
        assertEquals("Work", session.title)
        assertEquals(listOf("j1", "j2"), session.turns.map { it.id })
        assertTrue(session.latest.active)
        server.enqueue(MockResponse().setBody("""{"capabilities":$caps,"jobs":[$first]}"""))
        cloud.refresh(more = true)
        assertEquals("C+/=", server.takeRequest().requestUrl?.queryParameter("cursor"))
        assertNull(cloud.cursor)
        assertEquals(2, cloud.sessions.single().turns.size)
        server.enqueue(MockResponse().setBody("{}"))
        cloud.cancel(session.latest)
        val stop = server.takeRequest()
        assertEquals("POST", stop.method)
        assertEquals("/v1/agent/cloud-coding-jobs/j2/cancel", stop.path)
    }

    @Test fun archivingPatchesTheSessionAndListsOnlyWhatIsPutAway() = runBlocking {
        val api = TenantApi("tenant", { "access" }, server.url("/"))
        server.enqueue(MockResponse().setBody("""{"capabilities":$caps,"jobs":[$first]}"""))
        cloud.refresh()
        server.takeRequest()
        server.enqueue(MockResponse().setBody("{}"))
        server.enqueue(MockResponse().setBody("""{"capabilities":$caps,"jobs":[]}"""))
        cloud.move(cloud.sessions.single())
        val patch = server.takeRequest()
        assertEquals("PATCH", patch.method)
        assertEquals("/v1/agent/cloud-coding-jobs/j1/session", patch.path)
        assertEquals("""{"archived":true}""", patch.body.readUtf8())
        server.takeRequest()
        assertTrue(cloud.sessions.isEmpty())

        val archive = WorkspaceCloud(api, archived = true)
        server.enqueue(MockResponse().setBody("""{"capabilities":$caps,"jobs":[$first]}"""))
        archive.refresh()
        assertEquals("/v1/agent/cloud-coding-jobs?limit=50&archived=true", server.takeRequest().path)
        server.enqueue(MockResponse().setResponseCode(409))
        assertEquals(409, (runCatching { archive.move(archive.sessions.single()) }.exceptionOrNull() as ApiError).status)
        assertEquals("""{"archived":false}""", server.takeRequest().body.readUtf8())
        assertEquals(1, archive.sessions.size)
    }

    @Test fun pollingRefreshesOlderRunningPagesWithoutLosingTheRestOfTheList() = runBlocking {
        val older = second.replace("j2", "other").replace("\"s\"", "\"another\"")
        server.enqueue(MockResponse().setBody("""{"capabilities":$caps,"jobs":[$first],"next_cursor":"p2"}"""))
        server.enqueue(MockResponse().setBody("""{"capabilities":$caps,"jobs":[$older],"next_cursor":"p3"}"""))
        cloud.refresh()
        cloud.refresh(more = true)
        assertEquals(2, cloud.sessions.size)
        assertTrue(cloud.sessions.any { it.latest.active })

        val completed = older.replace("running", "succeeded")
        server.enqueue(MockResponse().setBody("""{"capabilities":$caps,"jobs":[$first],"next_cursor":"p2"}"""))
        server.enqueue(MockResponse().setBody("""{"capabilities":$caps,"jobs":[$completed],"next_cursor":"p3"}"""))
        cloud.refresh(polling = true)
        assertFalse(cloud.sessions.any { it.latest.active })
        assertEquals("p3", cloud.cursor)
        assertEquals(4, server.requestCount)

        server.enqueue(MockResponse().setBody("""{"capabilities":$caps,"jobs":[$first],"next_cursor":"p2"}"""))
        cloud.refresh(polling = true)
        assertEquals(5, server.requestCount)
        assertEquals(2, cloud.sessions.size)
        assertEquals("p3", cloud.cursor)
    }

    @Test fun repeatingNextCursorFailsWithoutDroppingLoadedSessions() = runBlocking {
        load()
        server.enqueue(MockResponse().setBody("""{"capabilities":$caps,"jobs":[],"next_cursor":"C+/="}"""))
        cloud.refresh(more = true)
        assertNotNull(cloud.error)
        assertNull(cloud.permissions)
        assertEquals("j2", cloud.sessions.single().latest.id)
        assertEquals("C+/=", cloud.cursor)
    }

    @Test fun submitsPrivateByDefaultWithoutPublishingAndNeverReplaysAPost() = runBlocking {
        load()
        val link = "https://github.com/team/app"
        val repo = CloudRepo(link, "main", false)
        assertFalse(repo.copy(privateRepo = true).allowed(cloud.permissions!!))
        assertFalse(repo.copy(url = "$link/../app").allowed(cloud.permissions!!))
        assertFalse(repo.copy(url = "https://github.com/team/..").allowed(cloud.permissions!!))
        assertFalse(repo.copy(url = "https://github.com.evil.invalid/team/app").allowed(cloud.permissions!!))
        assertTrue(runCatching { cloud.submit("test", repo.copy(privateRepo = true)) }.isFailure)
        assertTrue(runCatching { cloud.submit("test", resume = cloud.sessions.single().latest) }.isFailure)
        server.enqueue(MockResponse().setBody("""{"coding_job_id":"j3"}"""))
        assertEquals("j3", cloud.submit(" fix ", repo, "main", "codex"))
        val create = server.takeRequest()
        assertEquals("POST", create.method)
        assertEquals("/v1/agent/cloud-coding-jobs", create.path)
        val body = JSONObject(create.body.readUtf8())
        assertEquals("fix", body.getString("prompt"))
        assertEquals(link, body.getString("repository_url"))
        assertEquals("main", body.getString("branch"))
        assertEquals("codex", body.getString("agent"))
        val policy = body.getJSONObject("workspace_options")
        assertEquals("local_only", policy.getString("git_policy"))
        assertEquals(20, policy.getInt("max_turns"))
        assertEquals(1000, policy.getInt("budget_cents"))
        server.enqueue(MockResponse().setResponseCode(503).addHeader("Retry-After", "0"))
        server.enqueue(MockResponse().setBody("""{"coding_job_id":"unexpected"}"""))
        assertTrue(runCatching { cloud.submit("continue", resume = cloud.sessions.single().turns.first()) }.isFailure)
        assertEquals(3, server.requestCount)
        val resume = JSONObject(server.takeRequest().body.readUtf8())
        assertEquals("j1", resume.getString("resume_coding_job_id"))
        assertFalse(resume.has("repository_url"))
    }

    @Test fun acceptsOnlyTheRequestedJobAndAssistantOutput() {
        val data = JSONObject("""{"job":{"coding_job_id":"j","prompt":"question","raw_events":[
            {"event_type":"tool_output_text_delta","payload":{"text":"private"}},
            {"event_type":"pi.agent_message_delta","payload":{"delta":"answer"}}],
            "normalized_output":{"body":{"pr_url":"https://github.com/org/app/pull/45"}}}}""")
        val turn = CloudTurn.read(data, "j")
        assertEquals("answer", turn.answer)
        assertEquals("https://github.com/org/app/pull/45", turn.pullRequest)
        assertTrue(runCatching { CloudTurn.read(data, "other") }.isFailure)
        data.getJSONObject("job").getJSONObject("normalized_output").getJSONObject("body")
            .put("pr_url", "https://github.com/org/../pull/45").put("text", "done")
        val done = CloudTurn.read(data, "j")
        assertNull(done.pullRequest)
        assertEquals("done", done.answer)
    }

    @Test fun permissionLossRemovesCloudDataAndBlocksActions() = runBlocking {
        load()
        val active = cloud.sessions.single().latest
        server.enqueue(MockResponse().setResponseCode(403))
        cloud.refresh()
        assertTrue(cloud.sessions.isEmpty())
        assertNull(cloud.permissions)
        assertTrue(runCatching { cloud.cancel(active) }.isFailure)
        assertEquals(2, server.requestCount)
    }
}
