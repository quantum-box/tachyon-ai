package com.quantumbox.tachyonai

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.runCurrent
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class MacControllerTest {
    private class Host : Macs, MacPeer {
        private var inbox = Channel<JSONObject>(Channel.UNLIMITED)
        var devices = listOf(MacHost("mac", "Mac", true))
        override var enabled = true
        val connections = mutableListOf<String>()
        var failConnect = false
        val calls = mutableListOf<String>()
        var failOnPrompt = false
        var aiReview = false
        var modelChoice = false
        var modelGaps = false
        var modeChoice = false
        var archive = false
        var always = false
        val rules = mutableListOf<JSONObject>()
        var refuse: String? = null
        var listed = listOf("s")
        val away = mutableListOf<String>()
        val creates = mutableListOf<JSONObject>()
        val modes = mutableListOf<JSONObject>()
        val worked = mutableListOf<Triple<String, String, String>>()
        var workFailure: ApiError? = null
        var bot: JSONObject? = null
        val apps = mutableListOf<JSONObject>()

        override suspend fun hosts() = devices
        override suspend fun pair(link: RemoteLink, confirm: (String) -> Unit) {
            devices = devices + MacHost(link.host, "New Mac", true)
        }
        override suspend fun join(host: String, confirm: (String) -> Unit) {
            confirm("012345")
            agreed.receive()
            devices = devices.map { it.copy(paired = true, joinable = false) }
        }
        val agreed = Channel<Unit>(Channel.UNLIMITED)
        val joins = mutableListOf<JSONObject>()
        fun ask(join: JSONObject?) {
            inbox.trySend(JSONObject().put("event", JSONObject().put("type", "join").put("join", join ?: JSONObject.NULL)))
        }
        override suspend fun remove(host: String) = error("Not requested")
        override suspend fun continueWork(job: String, text: String, request: String) {
            worked += Triple(job, text, request)
            workFailure?.let { throw it }
        }
        /** Another program on the Mac has "s" open: a prompt goes on in a copy. */
        var openElsewhere = false
        val opened = mutableListOf<String>()

        override suspend fun connect(host: String): MacPeer {
            connections += host
            if (failConnect) throw ApiError("Unavailable")
            return this
        }
        override fun close() { inbox.close() }
        fun reopen() { inbox = Channel(Channel.UNLIMITED) }
        override suspend fun receive() = inbox.receive()

        fun append(seq: Int, text: String) {
            val event = JSONObject().put("type", "append").put("id", "1").put("text", text)
            inbox.trySend(JSONObject().put("session", "s").put("epoch", "e").put("seq", seq).put("event", event))
        }

        override suspend fun send(message: JSONObject) {
            val method = message.getString("method")
            calls.add(method)
            if (method.startsWith("session.create") || method == "session.prompt") {
                assertEquals(method, true, message.getJSONObject("params").opt("aiReview"))
            }
            val result = when (method) {
                "hello" -> JSONObject("""{"protocol":1,"folders":[{"path":"project"}]}""").apply {
                    if (aiReview) put("aiReview", true)
                    if (modelChoice) put("model_selection", true)
                    if (modeChoice) put("mode_selection", true)
                    if (archive) put("session_archive", true)
                    if (always) put("allow_always", true)
                }
                "rules.list" -> JSONObject().put("rules", org.json.JSONArray(rules))
                "rules.remove" -> {
                    val rule = message.getJSONObject("params").getString("rule")
                    if (!rules.removeAll { it.getString("id") == rule }) {
                        inbox.send(JSONObject().put("id", message.getString("id")).put("error", JSONObject().put("code", "not_found")))
                        return
                    }
                    JSONObject()
                }
                "session.create", "session.createWithModel" -> {
                    creates.add(message.getJSONObject("params"))
                    JSONObject("""{"session":"s"}""")
                }
                "models.forFolder" -> JSONObject("""{"models":[{"provider":"p","id":"m","name":"M"}]}""").apply {
                    if (modeChoice) put("current", JSONObject("""{"provider":"p","id":"m"}"""))
                    if (modelGaps) put("other_unavailable", true)
                }
                "session.mode" -> {
                    val params = message.getJSONObject("params")
                    modes.add(params)
                    val requested = params.getString("mode")
                    val event = JSONObject().put("type", "mode")
                        .put("mode", if (requested == "ai") "confirm" else requested)
                        .put("aiReview", requested == "ai")
                    inbox.send(JSONObject().put("session", "s").put("epoch", "e")
                        .put("seq", 1 + modes.size).put("event", event))
                    JSONObject()
                }
                "sessions.list" -> {
                    val rows = if (message.getJSONObject("params").optBoolean("archived")) away else listed - away.toSet()
                    JSONObject().put("sessions", org.json.JSONArray(rows.map { JSONObject().put("id", it) }))
                }
                "session.archive", "session.delete" -> {
                    refuse?.let { code ->
                        inbox.send(JSONObject().put("id", message.getString("id")).put("error", JSONObject().put("code", code)))
                        return
                    }
                    val params = message.getJSONObject("params")
                    val id = params.getString("session")
                    if (method == "session.delete") { listed = listed - id; away.remove(id) }
                    else if (params.getBoolean("archived")) away.add(id) else away.remove(id)
                    JSONObject()
                }
                "session.open" -> {
                    opened += message.getJSONObject("params").getString("session")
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
                    """).apply {
                        if (aiReview) put("aiReview", true)
                        getJSONObject("session").put("id", opened.last())
                        bot?.let { getJSONObject("session").put("bot", it).put("state", "idle") }
                    }
                }
                "join.answer" -> {
                    joins.add(message.getJSONObject("params"))
                    JSONObject()
                }
                "session.app" -> {
                    val params = message.getJSONObject("params")
                    apps.add(params)
                    if (params.getString("action") == "open") JSONObject("""{"status":"page","html":"<p>","csp":{},
                        "arguments":{"n":1},"tool_result":{"content":["3 left"]}}""")
                    else JSONObject("""{"status":"confirmation_required","tool_name":"order"}""")
                }
                "session.prompt" -> {
                    if (failOnPrompt) return close()
                    val params = message.getJSONObject("params")
                    JSONObject().apply {
                        if (openElsewhere && params.getString("session") == "s" && params.optBoolean("fork")) put("session", "copy")
                    }
                }
                else -> JSONObject()
            }
            inbox.send(JSONObject().put("id", message.getString("id")).put("result", result))
        }
    }

    @Test fun aConversationOpenAtTheComputerGoesOnInACopy() = runTest {
        val host = Host().apply { aiReview = true }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        mac.open("s")
        runCurrent()
        mac.drafts["s"] = "続けて"
        mac.prompt()
        runCurrent()
        assertEquals(listOf("s"), host.opened)
        host.openElsewhere = true
        mac.drafts["s"] = "続けて"
        mac.prompt()
        runCurrent()
        assertEquals("copy", mac.session!!.id)
        assertEquals(listOf("s", "copy"), host.opened)
        assertNull(mac.drafts["s"])
    }

    @Test fun aPairedPhoneLetsThisOneIn() = runTest {
        val host = Host().apply { devices = listOf(MacHost("mac", "Mac", paired = false, joinable = true)) }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.refresh()
        runCurrent()
        mac.join("mac")
        runCurrent()
        assertTrue(mac.joining)
        assertEquals("012345", mac.digits)
        host.agreed.send(Unit)
        runCurrent()
        assertFalse(mac.joining)
        assertNull(mac.digits)
        assertTrue(mac.hosts!!.single().paired)
    }

    @Test fun anotherPhoneIsLetInOnlyByTheVerifiedOwner() = runTest {
        val host = Host()
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        val request = JSONObject("""{"id":"j","label":"iPhone","code":"012345"}""")
        host.ask(request)
        runCurrent()
        val join = mac.asking!!
        assertEquals("012 345", join.digits)
        mac.answer(join, allow = true, verified = false)
        runCurrent()
        assertEquals(join, mac.asking)
        mac.answer(join, allow = true, verified = true)
        runCurrent()
        assertNull(mac.asking)
        val said = host.joins.single()
        assertEquals("allow", said.getString("decision"))
        assertEquals("012345", said.getString("code"))
        assertEquals(true, said.getBoolean("verified"))
        host.ask(request)
        runCurrent()
        mac.answer(mac.asking!!, allow = false, verified = false)
        runCurrent()
        assertEquals("deny", host.joins.last().getString("decision"))
        host.ask(request)
        host.ask(null)
        runCurrent()
        assertNull(mac.asking)
        mac.close()
    }

    @Test fun workOfABotGoesOnThroughTheServer() = runTest {
        val host = Host().apply { bot = JSONObject().put("job", "J1") }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        mac.open("s")
        runCurrent()
        mac.drafts["s"] = " 色も直して "
        host.workFailure = ConnectionLost("lost")
        mac.continueWork()
        runCurrent()
        assertNotNull(mac.problem)
        assertEquals(" 色も直して ", mac.drafts["s"])
        host.workFailure = null
        mac.continueWork()
        runCurrent()
        assertEquals(listOf("J1" to "色も直して", "J1" to "色も直して"), host.worked.map { it.first to it.second })
        // The same text is the same message, so the server starts it once.
        assertEquals(1, host.worked.map { it.third }.toSet().size)
        val session = mac.session!!
        assertEquals("色も直して", mac.awaiting(session))
        mac.drafts["s"] = "もう一つ"
        mac.continueWork()
        runCurrent()
        assertEquals(2, host.worked.size)
        session.state = "running"
        assertNull(mac.awaiting(session))
        mac.continueWork()
        runCurrent()
        assertEquals(2, host.worked.size)
        assertFalse("session.prompt" in host.calls)
        // The work ran although its answer was lost. The retry waits for nothing.
        session.state = "idle"
        session.items.add(session.items.first())
        host.workFailure = ConnectionLost("lost")
        mac.continueWork()
        runCurrent()
        session.items.add(session.items.first())
        host.workFailure = null
        mac.continueWork()
        runCurrent()
        assertEquals(2, host.worked.map { it.third }.toSet().size)
        assertNull(mac.awaiting(session))
        mac.close()
    }

    @Test fun switchingTabsRestoresDraftsOnlyForTheSamePairedComputer() = runTest {
        val directory = Host().apply {
            failConnect = true
            devices = listOf(MacHost("one", "Mac", true), MacHost("two", "Mac", true))
        }
        val drafts = WorkDrafts()
        val work = Workspace(directory, backgroundScope, drafts) { fail() }
        fun openWorkspace() {
            work.directory.refresh()
            runCurrent()
            work.reconcile()
            runCurrent()
        }
        openWorkspace()
        val a = work.computers.getValue("one")
        val b = work.computers.getValue("two")
        a.drafts["same-session"] = "A"
        b.drafts["same-session"] = "B"
        b.draftFolder = "/work"
        work.selected = a
        work.close()
        assertNull(work.selected)
        assertTrue(a.drafts.isEmpty())
        assertTrue(b.drafts.isEmpty())
        openWorkspace()
        assertEquals("A", work.computers.getValue("one").drafts["same-session"])
        assertEquals("B", work.computers.getValue("two").drafts["same-session"])
        assertEquals("/work", work.computers.getValue("two").draftFolder)
        work.filter = Place.Mac("one")
        work.selected = work.computers.getValue("one")
        directory.devices = directory.devices.drop(1)
        openWorkspace()
        assertNull(work.filter)
        assertNull(work.selected)
        work.close()
        assertEquals(setOf("two"), drafts.computers.keys)
    }

    private fun MacController.ids() = sessions.map { it.getString("id") }

    @Test fun archivingAndDeletingMoveOnlyWhatTheMacAccepted() = runTest {
        val host = Host().apply { archive = true; listed = listOf("s", "junk") }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        assertTrue(mac.supportsArchive)
        val failures = mutableListOf<String>()
        host.refuse = "busy"
        mac.setArchived("junk", true, failures::add)
        runCurrent()
        mac.delete("junk", failures::add)
        runCurrent()
        assertEquals(2, failures.size)
        assertTrue(failures.all { "作業中" in it })
        assertNull(mac.problem)
        assertEquals(listOf("s", "junk"), mac.ids())

        host.refuse = null
        mac.setArchived("junk", true, failures::add)
        runCurrent()
        assertEquals(listOf("s"), mac.ids())
        assertNull(mac.loadArchived())
        assertEquals(listOf("junk"), mac.archived?.map { it.getString("id") })
        mac.setArchived("junk", false, failures::add)
        runCurrent()
        assertEquals(emptyList<JSONObject>(), mac.archived)
        mac.refreshSessions()
        runCurrent()
        assertEquals(listOf("s", "junk"), mac.ids())
        mac.drafts["junk"] = "下書き"
        mac.delete("junk", failures::add)
        runCurrent()
        assertEquals(listOf("s"), mac.ids())
        assertTrue(mac.drafts.isEmpty())
        assertEquals(2, failures.size)
    }

    @Test fun puttingAwayTheOpenConversationLeavesIt() = runTest {
        val host = Host().apply { archive = true; bot = JSONObject() }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        val failures = mutableListOf<String>()
        fun open() { mac.open("s"); runCurrent(); assertNotNull(mac.session) }
        open()
        host.refuse = "busy"
        mac.setArchived("s", true, failures::add)
        runCurrent()
        mac.delete("s", failures::add)
        runCurrent()
        assertNotNull(mac.session)
        assertEquals(2, failures.size)

        host.refuse = null
        mac.setArchived("s", true, failures::add)
        runCurrent()
        assertNull(mac.session)
        assertEquals("session.close", host.calls.last())
        open()
        mac.setArchived("s", false, failures::add)
        runCurrent()
        assertNotNull(mac.session)
        mac.delete("s", failures::add)
        runCurrent()
        assertNull(mac.session)
        assertEquals(1, host.calls.count { it == "session.close" })
        assertEquals(2, failures.size)
        assertNull(mac.problem)
    }

    @Test fun allowedCommandsAreListedAndTakenBack() = runTest {
        val host = Host().apply { always = true }
        for (id in listOf("a", "b")) host.rules += JSONObject("""{"id":"$id","folder":"/p","command":"make $id","created_at":1}""")
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        assertNull(mac.allowed)
        assertNull(mac.loadAllowed())
        assertEquals(listOf("make a", "make b"), mac.allowed?.map { it.command })
        val (a, b) = mac.allowed!!
        mac.forget(a) { fail(it) }
        runCurrent()
        assertEquals(listOf(b), mac.allowed)
        // Another phone was faster.
        host.rules.clear()
        mac.forget(b) { fail(it) }
        runCurrent()
        assertEquals(emptyList<MacAllowed>(), mac.allowed)
        mac.close()
        assertFalse(mac.supportsAllowAlways)
    }

    @Test fun anOlderMacIsNotAskedForAllowedCommands() = runTest {
        val host = Host()
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        assertNull(mac.loadAllowed())
        assertNull(mac.allowed)
        assertFalse("rules.list" in host.calls)
        mac.close()
    }

    @Test fun anOlderMacIsNotAskedToArchive() = runTest {
        val host = Host()
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        val failures = mutableListOf<String>()
        mac.setArchived("s", true, failures::add)
        mac.delete("s", failures::add)
        runCurrent()
        assertEquals(2, failures.size)
        assertFalse(host.calls.any { it == "session.archive" || it == "session.delete" })
        assertEquals(listOf("s"), mac.ids())
    }

    @Test fun aRetryAfterLeavingIsStillTheSameMessage() = runTest {
        val host = Host().apply {
            bot = JSONObject().put("job", "J1")
            workFailure = ConnectionLost("lost")
        }
        val work = Workspace(host, backgroundScope, WorkDrafts()) { fail() }
        fun send() {
            work.directory.refresh()
            runCurrent()
            work.reconcile()
            runCurrent()
            val mac = work.computers.getValue("mac")
            mac.open("s")
            runCurrent()
            if (host.worked.isEmpty()) mac.drafts["s"] = "色も直して"
            mac.continueWork()
            runCurrent()
        }
        send()
        work.close()
        host.reopen()
        host.workFailure = null
        send()
        assertEquals(2, host.worked.size)
        assertEquals(1, host.worked.map { it.third }.toSet().size)
        work.close()
    }

    @Test fun enteringOpensTheOnlyPairedHostOnceWithoutRunningAnything() = runTest {
        val host = Host().apply { devices = listOf(MacHost("other", "Other", false)) + devices }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        mac.enter()
        runCurrent()
        assertEquals(listOf("mac"), host.connections)
        assertEquals(listOf("hello", "sessions.list"), host.calls)
        assertTrue(mac.online)
        assertNull(mac.session)
        mac.close()
        mac.refresh()
        runCurrent()
        assertNull(mac.active)
        assertEquals(1, host.connections.size)
    }

    @Test fun noImplicitConnectionForUnpairedDisabledOrAmbiguousHosts() = runTest {
        val paired = MacHost("one", "Mac", true)
        val host = Host()
        val mac = MacController(host, backgroundScope) { fail() }
        for (devices in listOf(emptyList(), listOf(paired.copy(paired = false)),
            listOf(paired, paired.copy(id = "two")))) {
            host.devices = devices
            mac.enter()
            runCurrent()
            assertEquals(devices, mac.hosts)
            assertNull(mac.active)
        }
        host.devices = listOf(paired)
        host.enabled = false
        mac.enter()
        runCurrent()
        assertFalse(mac.enabled)
        assertNull(mac.active)
        assertTrue(host.connections.isEmpty())
    }

    @Test fun aNewPairingOpensThatMacEvenWhenAnotherIsPaired() = runTest {
        val host = Host()
        val mac = MacController(host, backgroundScope) { fail() }
        val id = "rh_" + "a0".repeat(13)
        mac.pair("tachyon-ai://pi-remote?v=1&host=$id&key=${"0f".repeat(32)}&secret=${"A".repeat(43)}")
        runCurrent()
        assertEquals(listOf(id), host.connections)
        assertTrue(mac.online)
        assertNull(mac.digits)
        mac.close()
    }

    @Test fun failedEntryWaitsForExplicitRetry() = runTest {
        val host = Host().apply { failConnect = true }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        assertNotNull(mac.problem)
        assertFalse(mac.online)
        mac.enter()
        runCurrent()
        assertEquals(1, host.connections.size)
        host.failConnect = false
        mac.connect(mac.active!!)
        runCurrent()
        assertTrue(mac.online)
        assertEquals(2, host.connections.size)
        mac.close()
    }

    @Test fun aPageOfAToolResultComesFromTheComputer() = runTest {
        val host = Host()
        val mac = MacController(host, backgroundScope) { fail() }
        mac.refresh()
        runCurrent()
        mac.connect(mac.hosts!!.single())
        runCurrent()
        mac.open("s")
        runCurrent()
        val tool = MacItem.read(JSONObject("""{"id":"t1","kind":"tool","name":"mcp__stock__show","status":"done",
            "output":"3 left","app":{"server":"stock"}}"""))
        assertEquals("stock", tool.app)
        assertNull(MacItem.read(JSONObject("""{"id":"t2","kind":"tool","name":"bash","app":null}""")).app)

        val session = mac.session!!
        val page = McpAppPage(McpAppView(tool.id, tool.app!!, "{}", "{}"), this,
            { item, request -> mac.operateApp(session, item, request) }, { fail() }, {}, {})
        page.open(McpAppPage.PLACEHOLDER, dark = false)
        runCurrent()
        val config = JSONObject(page.html!!)
        assertEquals(1, config.getJSONObject("arguments").getInt("n"))
        assertEquals("3 left", config.getJSONObject("result").getJSONArray("content").getString(0))
        page.receive(JSONObject("""{"type":"call","id":"1","tool":"order","arguments":{}}""")
            .put("token", config.getString("token")).toString())
        runCurrent()
        assertEquals(listOf("open", "call"), host.apps.map { it.getString("action") })
        assertTrue(host.apps.all { it.getString("session") == "s" && it.getString("item") == "t1" })
        page.decide(page.questions.single(), false)
        runCurrent()
        assertEquals("nothing runs without the person", 2, host.apps.size)
        mac.close()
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

    @Test fun aiReviewStartsOnTheFirstTurnAndRequiresVerificationWhenReselected() = runTest {
        val host = Host().apply { aiReview = true }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        assertTrue(mac.supportsAiReview)
        mac.create("project", "作業")
        runCurrent()
        val session = mac.session!!
        assertEquals(MacMode.AiReview, session.mode)
        assertEquals(listOf("hello", "sessions.list", "session.create", "session.open"), host.calls)
        mac.drafts["s"] = "続き"
        mac.prompt()
        runCurrent()
        assertEquals("session.prompt", host.calls.last())
        val approval = session.approvals.single()
        assertFalse(session.canAllowSession(approval))
        mac.mode(session, MacMode.Confirm, verified = false)
        runCurrent()
        assertEquals(MacMode.Confirm, session.mode)
        assertTrue(session.canAllowSession(approval))
        for (mode in listOf(MacMode.AiReview, MacMode.Auto)) {
            mac.mode(session, mode, verified = false)
            runCurrent()
            assertNotEquals(mode, session.mode)
            mac.mode(session, mode, verified = true)
            runCurrent()
            assertEquals(mode, session.mode)
            mac.answer(session, approval, Decision.Session, seen = true, verified = true)
            runCurrent()
            assertFalse("approval.answer" in host.calls)
        }
        assertEquals(listOf("confirm", "ai", "auto"), host.modes.map { it.getString("mode") })
        assertEquals(listOf(false, true, true), host.modes.map { it.getBoolean("verified") })
        mac.close()
        assertFalse(mac.supportsAiReview)
    }

    @Test fun aNewSessionStartsWithTheChosenModelAndMode() = runTest {
        val host = Host().apply { aiReview = true; modelChoice = true; modeChoice = true }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        mac.creating = true
        val model = mac.folderModels("project")!!.usual(WorkAgent.Pi)!!
        assertEquals("M", model.name)
        mac.create("project", "作業", model, MacMode.Auto)
        runCurrent()
        assertTrue("full auto needs the owner", host.creates.isEmpty())
        mac.create("project", "作業", model, MacMode.Confirm)
        runCurrent()
        val sent = host.creates.single()
        assertEquals("session.createWithModel", host.calls.last { it.startsWith("session.create") })
        assertEquals("p", sent.getString("provider"))
        assertEquals("m", sent.getString("id"))
        assertEquals("confirm", sent.getString("mode"))
        assertFalse(sent.getBoolean("verified"))
        assertNotNull(mac.session)
        assertFalse(mac.creating)
        assertNull(mac.starting)
        mac.close()
    }

    @Test fun aNewSessionStartsInANewWorktreeWhereTheMacOffersIt() = runTest {
        val host = Host().apply { aiReview = true }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        mac.create("project", "作業", worktree = true)
        runCurrent()
        assertTrue("it would start in the folder itself", host.creates.isEmpty())
        mac.folders = listOf(JSONObject().put("path", "project").put("new_worktree", true))
        mac.create("project", "作業")
        runCurrent()
        assertFalse(host.creates.single().has("worktree"))
        mac.create("project", "作業", worktree = true)
        runCurrent()
        assertTrue(host.creates.last().getBoolean("worktree"))
        mac.close()
    }

    @Test fun eachAgentStartsWithItsOwnModel() {
        val rows = listOf("openai-chatgpt" to "gpt-6", "claude-code" to "default", "codex" to "gpt-6", "codex" to "gpt-6-luna")
            .map { (provider, id) -> JSONObject().put("provider", provider).put("id", id) }
        val known = FolderModels(rows, MacModel.from(rows[0]))
        assertEquals("openai-chatgpt", known.usual(WorkAgent.Pi)?.provider)
        assertEquals(MacModel.from(rows[2]), known.usual(WorkAgent.Codex))
        assertNull(known.usual(WorkAgent.Antigravity))
        assertEquals(WorkAgent.Pi, WorkAgent.of(MacModel.from(rows[0])))
    }

    @Test fun anAgentStaysUsableWhenAnotherCannotBeAsked() = runTest {
        val host = Host().apply { aiReview = true; modelChoice = true; modelGaps = true }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        val known = mac.folderModels("project")!!
        assertEquals("m", MacModel.from(known.rows.single()).id)
        assertFalse(known.whole)
        mac.close()
    }

    /** pi-remote 0.6.1 takes a model but no mode, and does not tell the default. */
    @Test fun aMacThatTakesOnlyAModel() = runTest {
        val host = Host().apply { aiReview = true; modelChoice = true }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        val known = mac.folderModels("project")!!
        assertNull(known.usual(WorkAgent.Pi))
        val model = MacModel.from(known.rows.single())
        mac.create("project", "作業", model, MacMode.Confirm)
        runCurrent()
        assertNotNull(mac.problem)
        assertTrue(host.creates.isEmpty())
        mac.create("project", "作業", model)
        runCurrent()
        assertEquals("m", host.creates.single().getString("id"))
        assertFalse(host.creates.single().has("mode"))
        mac.close()
    }

    @Test fun anOlderMacIsNeverSentAChoiceItWouldIgnore() = runTest {
        val host = Host().apply { aiReview = true }
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        assertNull(mac.folderModels("project"))
        mac.create("project", "作業", mode = MacMode.Confirm)
        runCurrent()
        assertNotNull(mac.problem)
        assertTrue(host.creates.isEmpty())
        mac.create("project", "作業")
        runCurrent()
        assertFalse(host.creates.single().has("mode"))
        mac.close()
    }

    @Test fun legacyMacSupportsExistingSessionsButCannotStartAnUncheckedTurn() = runTest {
        val host = Host()
        val mac = MacController(host, backgroundScope) { fail() }
        mac.enter()
        runCurrent()
        assertFalse(mac.supportsAiReview)
        mac.create("project", "作業")
        runCurrent()
        assertFalse("session.create" in host.calls)
        assertTrue(mac.problem.orEmpty().contains("更新"))
        mac.open("s")
        runCurrent()
        val session = mac.session!!
        assertEquals(MacMode.Confirm, session.mode)
        mac.mode(session, MacMode.AiReview, verified = true)
        runCurrent()
        assertTrue(host.modes.isEmpty())
        assertTrue(session.canAllowSession(session.approvals.single()))
        mac.close()
    }

    @Test fun aRefusalCanSayWhatToDoInstead() = runTest {
        for (lost in listOf(false, true)) {
            val host = Host().apply { failOnPrompt = lost }
            val mac = MacController(host, backgroundScope) { fail() }
            mac.connect(host.hosts().single())
            runCurrent()
            mac.open("s")
            runCurrent()
            mac.drafts["s"] = "書きかけ"
            val session = mac.session!!
            mac.answer(session, session.approvals.single(), Decision.Deny, false, false, "先にテストを書いて")
            runCurrent()
            assertEquals(listOf("approval.answer", "session.prompt"), host.calls.takeLast(2))
            assertEquals(if (lost) "書きかけ\n\n先にテストを書いて" else "書きかけ", mac.drafts["s"])
            mac.close()
        }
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
        val warning = mac.problem
        assertNotNull(warning)
        host.reopen()
        advanceTimeBy(1_001)
        runCurrent()
        assertTrue(mac.online)
        assertEquals("the person still has to check", warning, mac.problem)
        assertEquals(1, host.calls.count { it == "session.prompt" })
        assertEquals("依頼", mac.drafts["s"])
        mac.close()
        assertTrue(mac.drafts.isEmpty())
    }

    @Test fun aLostConnectionComesBackWithItsConversation() = runTest {
        val host = Host()
        val mac = MacController(host, backgroundScope) { fail() }
        mac.connect(host.hosts().single())
        runCurrent()
        mac.open("s")
        runCurrent()
        val before = mac.session!!
        host.close()
        runCurrent()
        assertFalse(mac.online)
        assertNotNull(mac.problem)
        assertSame("still there to read", before, mac.session)
        // The first try fails too.
        advanceTimeBy(1_001)
        runCurrent()
        assertFalse(mac.online)
        host.reopen()
        advanceTimeBy(2_001)
        runCurrent()
        assertTrue(mac.online)
        assertNull(mac.problem)
        assertNotSame(before, mac.session)
        assertEquals("再取得", mac.session!!.items.single().text)
        mac.close()
    }

    @Test fun aConversationCanBeLeftWithoutAConnection() = runTest {
        val host = Host()
        val mac = MacController(host, backgroundScope) { fail() }
        mac.connect(host.hosts().single())
        runCurrent()
        mac.open("s")
        runCurrent()
        host.close()
        runCurrent()
        mac.leave()
        assertNull(mac.session)
        host.reopen()
        // By hand it does not wait for the next try.
        mac.connect(mac.active!!)
        runCurrent()
        assertTrue(mac.online)
        assertNull(mac.session)
        mac.close()
        advanceTimeBy(60_000)
        assertEquals("closed for good", 2, host.connections.size)
    }
}
