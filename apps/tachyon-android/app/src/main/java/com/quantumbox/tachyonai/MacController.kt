package com.quantumbox.tachyonai

import androidx.compose.runtime.*
import kotlinx.coroutines.*
import org.json.JSONObject
import java.util.UUID

internal data class MacPower(val percent: Int, val plugged: Boolean) {
    val description get() = "電池 ${percent}%" + if (plugged) "・電源接続中" else ""
}

/** A new phone that asks this one to let it use the computer. */
internal data class MacJoin(val id: String, val label: String, val code: String) {
    val digits get() = code.take(3) + " " + code.drop(3)
}

internal class MacRefused(val code: String?, message: String) : ApiError(message)

/** A command that the Mac runs without asking, in one folder. */
internal data class MacAllowed(val id: String, val folder: String, val command: String) {
    companion object {
        fun from(row: JSONObject) = MacAllowed(row.getString("id"), row.getString("folder"), row.getString("command"))
    }
}

internal data class MacUsageCredits(val hasCredits: Boolean, val unlimited: Boolean, val balance: String?) {
    val summary: String?
        get() = when {
            unlimited -> "クレジット: 無制限"
            hasCredits && !balance.isNullOrBlank() -> "クレジット残高: $balance"
            else -> null
        }

    companion object {
        fun from(obj: JSONObject?) = obj?.let {
            MacUsageCredits(
                hasCredits = it.optBoolean("has_credits"),
                unlimited = it.optBoolean("unlimited"),
                balance = it.opt("balance")?.toString()?.takeIf { s -> s.isNotBlank() && s != "null" },
            )
        }
    }
}

internal data class MacUsageWindow(
    val id: String,
    val window: String,
    val windowMinutes: Int?,
    val remainingPercent: Double,
    val usedPercent: Double,
    val resetsAt: Long?,
) {
    val label: String
        get() = when (window) {
            "5h" -> "5時間枠"
            "weekly" -> "週間枠"
            "daily" -> "日次枠"
            else -> when {
                windowMinutes != null && windowMinutes >= 1440 && windowMinutes % 1440 == 0 -> "${windowMinutes / 1440}日枠"
                windowMinutes != null && windowMinutes >= 60 && windowMinutes % 60 == 0 -> "${windowMinutes / 60}時間枠"
                windowMinutes != null -> "${windowMinutes}分枠"
                else -> window
            }
        }

    val remainingText: String get() = "残り ${Math.round(remainingPercent)}%"

    companion object {
        fun from(obj: JSONObject) = MacUsageWindow(
            id = obj.optString("id").ifBlank { obj.optString("window", "quota") },
            window = obj.optString("window", "quota"),
            windowMinutes = if (obj.has("window_minutes") && !obj.isNull("window_minutes")) obj.optInt("window_minutes") else null,
            remainingPercent = obj.optDouble("remaining_percent", 0.0).coerceIn(0.0, 100.0),
            usedPercent = obj.optDouble("used_percent", 0.0).coerceIn(0.0, 100.0),
            resetsAt = if (obj.has("resets_at") && !obj.isNull("resets_at")) obj.optLong("resets_at") else null,
        )
    }
}

internal data class MacUsageGroup(val name: String, val detail: String?, val windows: List<MacUsageWindow>) {
    companion object {
        fun from(obj: JSONObject) = MacUsageGroup(
            name = obj.optString("name"),
            detail = obj.opt("detail")?.toString()?.takeIf { it.isNotBlank() && it != "null" },
            windows = obj.objects("windows").map(MacUsageWindow::from),
        )
    }
}

internal data class MacProviderUsage(
    val agent: String,
    val name: String,
    val plan: String?,
    val groups: List<MacUsageGroup>,
    val credits: MacUsageCredits?,
    val note: String?,
) {
    val workAgent: WorkAgent? get() = WorkAgent.of(agent)

    companion object {
        fun from(obj: JSONObject) = MacProviderUsage(
            agent = obj.optString("agent"),
            name = obj.optString("name"),
            plan = obj.opt("plan")?.toString()?.takeIf { it.isNotBlank() && it != "null" },
            groups = obj.objects("groups").map(MacUsageGroup::from),
            credits = MacUsageCredits.from(obj.optJSONObject("credits")),
            note = obj.opt("note")?.toString()?.takeIf { it.isNotBlank() && it != "null" },
        )
    }
}

internal data class MacUsage(val checkedAt: Long?, val providers: List<MacProviderUsage>) {
    companion object {
        fun from(obj: JSONObject) = MacUsage(
            checkedAt = if (obj.has("checked_at") && !obj.isNull("checked_at")) obj.optLong("checked_at") else null,
            providers = obj.objects("providers").map(MacProviderUsage::from),
        )
    }
}

/** What a new session in a folder could use. Not every Mac tells the default. */
/** [whole] is false when an agent could not be asked. Its models may be there the next time. */
internal class FolderModels(val rows: List<JSONObject>, private val current: MacModel?, val whole: Boolean = true) {
    /** What a new session with this agent uses until another is chosen. */
    fun usual(agent: WorkAgent) = if (agent == WorkAgent.Pi) current
        else rows.map(MacModel::from).firstOrNull { WorkAgent.of(it) == agent }
}

/** The key of the draft for a session that has not started. No session has it. */
internal const val NEW_DRAFT = "new"

private const val RECONNECTING = "接続が切れました。つなぎ直しています。"

/** Text for the work of a Bot, and how long the conversation was when it was first tried. */
internal class WorkMessage(val text: String, val items: Int) {
    val request = UUID.randomUUID().toString()
}

internal class MacController(
    private val macs: Macs,
    private val scope: CoroutineScope,
    /** What was last tried for the work of a Bot, by job. The same text is the same message. */
    private val attempts: MutableMap<String, WorkMessage> = mutableMapOf(),
    private val expire: () -> Unit,
) {
    var enabled by mutableStateOf(false)
        private set
    var hosts by mutableStateOf<List<MacHost>?>(null)
    var digits by mutableStateOf<String?>(null)
    /** Whether a paired phone has to agree to [digits], and not the computer. */
    var joining by mutableStateOf(false)
        private set
    var asking by mutableStateOf<MacJoin?>(null)
        private set
    var active by mutableStateOf<MacHost?>(null)
    var online by mutableStateOf(false)
    var supportsAiReview by mutableStateOf(false)
        private set
    /** What can be chosen before a session starts. */
    var supportsModelChoice by mutableStateOf(false)
        private set
    var supportsModeChoice by mutableStateOf(false)
        private set
    var supportsArchive by mutableStateOf(false)
        private set
    /** What the person put away. Null until it was asked for. */
    var archived by mutableStateOf<List<JSONObject>?>(null)
        private set
    var supportsAllowAlways by mutableStateOf(false)
        private set
    /** What runs without asking. Null until it was asked for. */
    var allowed by mutableStateOf<List<MacAllowed>?>(null)
        private set
    var supportsUsage by mutableStateOf(false)
        private set
    /** Account quota usage reported by installed agents. Null until asked for. */
    var usage by mutableStateOf<MacUsage?>(null)
        private set
    /** The empty chat of a session that starts with its first message. */
    var creating by mutableStateOf(false)
    var draftFolder by mutableStateOf<String?>(null)
    /** Whether the Mac first makes a worktree for the session in [starting]. */
    var startingApart by mutableStateOf(false)
        private set
    /** The first message while the Mac starts its session. */
    var starting by mutableStateOf<String?>(null)
        private set
    var power by mutableStateOf<MacPower?>(null)
    var folders by mutableStateOf(emptyList<JSONObject>())
    var sessions by mutableStateOf(emptyList<JSONObject>())
    var session by mutableStateOf<MacSession?>(null)
    var busy by mutableStateOf(false)
    var problem by mutableStateOf<String?>(null)
    var diff by mutableStateOf<String?>(null)
    var models by mutableStateOf<List<JSONObject>?>(null)
    val drafts = mutableStateMapOf<String, String>()
    /** What the server took, by session. */
    private val accepted = mutableStateMapOf<String, WorkMessage>()

    private var connection: Job? = null
    /** Between two tries to connect. Asking for it then does not wait. */
    private var resting = false
    private var work: Job? = null
    private var peer: MacPeer? = null
    private val waiting = mutableMapOf<String, CompletableDeferred<JSONObject>>()
    private var opening: MutableList<JSONObject>? = null

    private fun perform(failed: (String) -> Unit = { problem = it }, block: suspend () -> Unit) {
        if (busy || opening != null) return
        busy = true
        problem = null
        work = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            try {
                block()
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive()
                when (e) {
                    is AuthExpired -> expire()
                    is ApiError -> failed(e.message.orEmpty())
                    else -> failed("コンピュータと通信できませんでした。操作を繰り返す前にコンピュータ側の状態を確認してください。")
                }
            } finally {
                if (isActive) busy = false
            }
        }
    }

    private suspend fun reloadHosts(): List<MacHost> {
        val current = macs.hosts()
        currentCoroutineContext().ensureActive()
        hosts = current
        enabled = macs.enabled
        return current
    }

    fun enter() {
        if (active != null) return
        perform {
            reloadHosts().singleOrNull { it.paired }?.let(::startConnection)
        }
    }

    fun refresh() = perform { reloadHosts() }

    fun pair(text: String, connectAfterPairing: Boolean = true) = perform {
        val link = try {
            RemoteLink.parse(text)
        } catch (_: Exception) {
            throw ApiError("pi-remote pair で表示した QR コードを読み取ってください。")
        }
        try {
            macs.pair(link) { digits = it }
            val paired = reloadHosts().singleOrNull { it.id == link.host }
            if (connectAfterPairing && paired != null) startConnection(paired)
        } finally {
            digits = null
        }
    }

    fun join(host: String) = perform {
        joining = true
        try {
            macs.join(host) { digits = it }
            reloadHosts()
        } finally {
            joining = false
            digits = null
        }
    }

    /** A yes needs that the owner was [verified] for it. */
    fun answer(join: MacJoin, allow: Boolean, verified: Boolean) {
        if (asking != join || (allow && !verified)) return
        asking = null
        scope.launch {
            problem = try {
                call("join.answer", JSONObject().put("join", join.id).put("decision", if (allow) "allow" else "deny")
                    .put("code", join.code).put("verified", verified))
                null
            } catch (e: Exception) {
                ensureActive()
                when {
                    !allow -> null
                    (e as? MacRefused)?.code == "not_found" -> "新しい端末からの依頼は終わっていました。新しい端末でもう一度お試しください。"
                    else -> "新しい端末を追加できませんでした。新しい端末でもう一度お試しください。"
                }
            }
        }
    }

    fun remove(id: String) = perform {
        macs.remove(id)
        reloadHosts()
    }

    private suspend fun call(method: String, params: JSONObject = JSONObject(), patience: Long = 60_000): JSONObject {
        val socket = peer ?: throw ApiError("コンピュータに接続してください。")
        val id = UUID.randomUUID().toString()
        val answer = CompletableDeferred<JSONObject>()
        waiting[id] = answer
        try {
            return withTimeout(patience) {
                socket.send(JSONObject().put("id", id).put("method", method).put("params", params))
                answer.await()
            }
        } finally {
            waiting.remove(id)
        }
    }

    /** [again] is when the connection is made anew by itself: the open conversation stays to be read. */
    private fun clearConnection(again: Boolean = false) {
        peer?.close()
        peer = null
        online = false
        supportsAiReview = false
        supportsModelChoice = false
        supportsModeChoice = false
        supportsArchive = false
        archived = null
        supportsAllowAlways = false
        allowed = null
        supportsUsage = false
        usage = null
        starting = null
        power = null
        asking = null
        if (!again) session = null
        models = null
        diff = null
        opening = null
        val pending = waiting.values.toList()
        waiting.clear()
        pending.forEach { it.completeExceptionally(ApiError("接続が切れました。操作結果をコンピュータで確認してください。")) }
    }

    fun close() {
        work?.cancel()
        connection?.cancel()
        clearConnection()
        active = null
        hosts = null
        enabled = false
        creating = false
        sessions = emptyList()
        folders = emptyList()
        drafts.clear()
        accepted.clear()
        draftFolder = null
        digits = null
        problem = null
        busy = false
    }

    fun connect(host: MacHost) {
        if (!busy) startConnection(host)
    }

    private fun startConnection(host: MacHost) {
        if (!macs.enabled || !host.paired || online || (connection?.isActive == true && !resting)) return
        connection?.cancel()
        active = host
        problem = null
        resting = false
        connection = scope.launch {
            // Only a connection that worked before is made again without being asked.
            var worked = session != null
            var failures = 0
            while (true) {
                val again = attempt(host, worked) { worked = true; failures = 0 }
                if (!again) return@launch
                resting = true
                delay(minOf(1_000L shl minOf(failures++, 5), 30_000L))
                resting = false
            }
        }
    }

    /** Runs one connection until it ends. True when another one should follow. */
    private suspend fun attempt(host: MacHost, worked: Boolean, connected: () -> Unit): Boolean = coroutineScope {
        var again = worked
        try {
            val socket = macs.connect(host.id)
            if (!isActive) {
                socket.close()
                return@coroutineScope false
            }
            peer = socket
            coroutineScope {
                val update = kotlinx.coroutines.channels.Channel<Unit>(kotlinx.coroutines.channels.Channel.CONFLATED)
                launch {
                    while (isActive) {
                        val message = try {
                            socket.receive()
                        } catch (e: CancellationException) {
                            ensureActive()
                            throw ApiError("接続が切れました。")
                        }
                        ensureActive()
                        if (message.has("id")) {
                            val answer = waiting[message.getString("id")] ?: continue
                            if (!message.isNull("error")) {
                                answer.completeExceptionally(refusal(message.optJSONObject("error")))
                            } else answer.complete(message.getJSONObject("result"))
                        } else if (message.has("event")) {
                            val event = message.getJSONObject("event")
                            when (event.getString("type")) {
                                "power" -> power = event.optJSONObject("power")?.let {
                                    MacPower(it.getInt("percent").coerceIn(0, 100), it.optBoolean("plugged"))
                                }
                                "join" -> asking = event.optJSONObject("join")?.let {
                                    MacJoin(it.getString("id"), it.getString("label"), it.getString("code"))
                                }
                                "sessions" -> update.trySend(Unit)
                            }
                            val buffer = opening
                            if (buffer != null) {
                                check(buffer.size < 4096)
                                buffer.add(message)
                            } else if (session?.apply(message) == false) {
                                // What is on screen stays until the whole conversation is here.
                                val id = session!!.id
                                launch(start = CoroutineStart.UNDISPATCHED) { load(id) }
                            }
                        }
                    }
                }
                val hello = call("hello", JSONObject().put("protocol", 1))
                require(hello.getInt("protocol") == 1)
                supportsAiReview = hello.opt("aiReview") == true
                supportsModelChoice = hello.opt("model_selection") == true
                supportsModeChoice = hello.opt("mode_selection") == true
                supportsArchive = hello.opt("session_archive") == true
                supportsAllowAlways = hello.opt("allow_always") == true
                supportsUsage = hello.opt("usage") == true
                folders = hello.objects("folders")
                session?.id?.let { id ->
                    try {
                        load(id)
                    } catch (e: MacRefused) {
                        session = null
                        problem = e.message
                    }
                }
                update.trySend(Unit)
                for (signal in update) {
                    sessions = call("sessions.list").objects("sessions")
                    if (problem == RECONNECTING) problem = null
                    online = true
                    again = true
                    connected()
                }
            }
        } catch (e: Exception) {
            if (isActive) {
                if (e is AuthExpired || (e is ApiError && e.status in listOf(401, 403, 404))) again = false
                if (e is AuthExpired) expire()
                else problem = if (again) RECONNECTING
                    else "接続できないか、接続が切れました。コンピュータ側の状態を確認してから再接続してください。"
            }
        } finally {
            if (isActive) clearConnection(again)
        }
        again
    }

    private fun refusal(error: JSONObject?) = MacRefused(error?.optString("code"), when (error?.optString("code")) {
        "chatgpt_login" -> "コンピュータで ChatGPT のログインを確かめられませんでした。コンピュータでログインし直すか、別のモデルを選んでください。"
        "model_unavailable" -> "このモデルは使えませんでした。別のモデルを選んでください。"
        "busy" -> "いまは受け付けられません。作業が終わってからもう一度お試しください。"
        "not_found" -> "コンピュータで見つかりませんでした。一覧を更新してください。"
        // The computer says why, such as that its agent needs a sign-in.
        else -> "コンピュータで処理できませんでした。" + visibleLine(error?.optString("message").orEmpty())
            .let { if (it.isEmpty()) "" else "\n$it" }
    })

    private fun visibleLine(text: String) = text.filterNot { it.isISOControl() || it.category == CharCategory.FORMAT }
        .trim().take(300)

    fun refreshSessions() = perform { sessions = call("sessions.list").objects("sessions") }

    /** Null, or why the list could not be read. */
    suspend fun loadArchived(): String? {
        if (!supportsArchive) return null
        return try {
            archived = call("sessions.list", JSONObject().put("archived", true)).objects("sessions")
            null
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            "アーカイブした会話をコンピュータから読み込めませんでした。"
        }
    }

    /** Null, or why the list could not be read. */
    suspend fun loadAllowed(): String? {
        if (!supportsAllowAlways) return null
        return try {
            allowed = call("rules.list").objects("rules").map(MacAllowed::from)
            null
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            "常に許可したコマンドをコンピュータから読み込めませんでした。"
        }
    }

    /** Null, or why quota usage could not be read. */
    suspend fun loadUsage(): String? {
        if (!supportsUsage) return null
        return try {
            usage = MacUsage.from(call("usage.read", patience = 30_000))
            null
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            "AI の利用枠をコンピュータから読み込めませんでした。"
        }
    }

    /** The Mac asks again before this command. */
    fun forget(rule: MacAllowed, failed: (String) -> Unit) = perform(failed) {
        if (!supportsAllowAlways) throw ApiError("コンピュータの pi-remote を更新してください。")
        try {
            call("rules.remove", JSONObject().put("rule", rule.id))
        } catch (e: MacRefused) {
            if (e.code != "not_found") throw e
        }
        allowed = allowed?.filterNot { it.id == rule.id }
    }

    private fun putAway(method: String, params: JSONObject, failed: (String) -> Unit, done: suspend () -> Unit) = perform(failed) {
        if (!supportsArchive) throw ApiError("コンピュータの pi-remote を更新してください。")
        try {
            call(method, params)
        } catch (e: MacRefused) {
            throw if (e.code == "busy") ApiError(
                "作業中の会話と、コンピュータのターミナルで開いている会話は片付けられません。終わってからもう一度お試しください。") else e
        }
        done()
    }

    /** Only the list changes. The Mac tells every phone, which brings a restored session back. */
    fun setArchived(id: String, on: Boolean, failed: (String) -> Unit) =
        putAway("session.archive", JSONObject().put("session", id).put("archived", on), failed) {
            if (on) {
                sessions = sessions.filterNot { it.optString("id") == id }
                if (closed(id)) try { call("session.close", JSONObject().put("session", id)) } catch (_: ApiError) {}
            } else archived = archived?.filterNot { it.optString("id") == id }
        }

    /** Removes the conversation from the Mac for good. Its folder stays. */
    fun delete(id: String, failed: (String) -> Unit) = putAway("session.delete", JSONObject().put("session", id), failed) {
        sessions = sessions.filterNot { it.optString("id") == id }
        archived = archived?.filterNot { it.optString("id") == id }
        drafts.remove(id)
        closed(id)
    }

    /** Back to the list, when the conversation that was put away is the open one. */
    private fun closed(id: String): Boolean {
        if (session?.id != id) return false
        session = null
        models = null
        diff = null
        return true
    }

    private suspend fun load(id: String) {
        val buffer = mutableListOf<JSONObject>()
        opening = buffer
        try {
            val opened = MacSession(id, call("session.open", JSONObject().put("session", id)))
            for (event in buffer) check(opened.apply(event))
            session = opened
        } finally {
            opening = null
        }
    }

    fun open(id: String) = perform { load(id) }

    // Tell the Mac that this phone distinguishes AI review from manual approval.
    private fun turn(text: String) = JSONObject().put("text", text.trim()).put("aiReview", true)

    /** The first turn may run at once, so its model and mode go with it. */
    fun create(folder: String, text: String, model: MacModel? = null, mode: MacMode = MacMode.AiReview,
               verified: Boolean = false, worktree: Boolean = false) {
        if (busy) return
        perform {
            if (!supportsAiReview) throw ApiError("新規作成にはコンピュータの pi-remote を更新してください。")
            require(folders.any { it.getString("path") == folder } && text.isNotBlank())
            val params = turn(text).put("folder", folder)
            // An older Mac would ignore the choice.
            if ((model != null && !supportsModelChoice) || (mode != MacMode.AiReview && !supportsModeChoice)) {
                throw ApiError("始める前に選ぶには、コンピュータの pi-remote を更新してください。")
            }
            if (mode == MacMode.Auto && !verified) return@perform
            if (supportsModeChoice) params.put("mode", mode.value).put("verified", verified)
            model?.let { params.put("provider", it.provider).put("id", it.id) }
            if (worktree) {
                if (folders.none { it.getString("path") == folder && it.optBoolean("new_worktree") }) {
                    throw ApiError("worktree で始めるには、コンピュータの pi-remote を更新してください。")
                }
                params.put("worktree", true)
            }
            startingApart = worktree
            starting = text.trim()
            try {
                val result = call(if (model == null) "session.create" else "session.createWithModel", params,
                    // It first fetches and writes out the repository.
                    if (worktree) 180_000 else 60_000)
                val id = result.optJSONObject("session")?.getString("id") ?: result.getString("session")
                drafts.remove(NEW_DRAFT)
                draftFolder = null
                load(id)
                creating = false
            } finally {
                starting = null
            }
        }
    }

    fun listModels(folder: String) = perform {
        val result = call("models.forFolder", JSONObject().put("folder", folder))
        val found = result.objects("models")
        if (found.isEmpty()) throw ApiError("コンピュータでモデルの一覧を取得できませんでした。もう一度お試しください。")
        models = found
    }

    /** Asked ahead, because it takes the Mac a while. A failure shows once the person asks for the list. */
    suspend fun folderModels(folder: String): FolderModels? {
        if (!supportsModelChoice) return null
        return try {
            val result = call("models.forFolder", JSONObject().put("folder", folder))
            val rows = result.objects("models").ifEmpty { return null }
            val current = result.optJSONObject("current")?.let(MacModel::from)
            FolderModels(rows, rows.map(MacModel::from).firstOrNull { current?.matches(it) == true } ?: current,
                whole = result.opt("other_unavailable") != true)
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            null
        }
    }

    private fun act(method: String, params: JSONObject = JSONObject(), after: (JSONObject) -> Unit = {}) {
        val current = session ?: return
        perform {
            val result = call(method, params.put("session", current.id))
            if (session === current) after(result)
        }
    }

    fun leave() {
        if (online) return act("session.close") { closed(session!!.id) }
        session?.let { closed(it.id) }
    }

    fun prompt() {
        val id = session?.id ?: return
        val draft = drafts[id] ?: return
        if (draft.isBlank()) return
        val current = session
        perform {
            val sent = call("session.prompt", turn(draft).put("session", id).put("fork", true))
            if (drafts[id] == draft) drafts.remove(id)
            // The computer goes on in a copy, as another program has this one open.
            val copy = sent.optString("session")
            if (copy.isNotEmpty() && copy != id && session === current) load(copy)
        }
    }

    fun botWork(session: MacSession): MacBotWork? = session.bot?.let { opened ->
        // The pull request is made after the phone opened the work.
        sessions.firstOrNull { it.optString("id") == session.id }?.let(MacBotWork::from) ?: opened
    }

    /** Nothing else writes to such a conversation, so a new item means that the text arrived. */
    fun awaiting(session: MacSession): String? = accepted[session.id]?.takeIf {
        session.state == "idle" && session.items.size == it.items
    }?.text

    /** The worker on the Mac runs it as the Bot's next instruction would be:
     * in the same place, within the same limits, toward the same pull request. */
    fun continueWork() {
        val current = session ?: return
        val job = botWork(current)?.job ?: return
        val draft = drafts[current.id] ?: return
        val text = draft.trim()
        if (text.isEmpty() || current.state != "idle" || awaiting(current) != null) return
        perform {
            if (text.toByteArray().size > 4096) throw ApiError("文章が長すぎます。短くしてから送ってください。")
            // An unanswered try may have run since, so a retry keeps the length from before it.
            val attempt = attempts[job]?.takeIf { it.text == text } ?: WorkMessage(text, current.items.size)
            attempts[job] = attempt
            try {
                macs.continueWork(job, text, attempt.request)
            } catch (e: ApiError) {
                throw workFailure(e)
            }
            currentCoroutineContext().ensureActive()
            attempts.remove(job)
            accepted[current.id] = attempt
            if (drafts[current.id] == draft) drafts.remove(current.id)
        }
    }

    private fun workFailure(error: ApiError) = when {
        error is ConnectionLost -> ApiError("届いたか確認できませんでした。同じ内容をもう一度送っても、二重には始まりません。")
        error.status == 403 -> ApiError("続きを頼む権限がないか、Bot の開発機能がオフになっています。")
        error.status == 404 -> ApiError("この作業には送れませんでした。Bot の会話から頼んだ、いま選んでいる会社の作業だけに送れます。")
        error.status == 409 -> ApiError("前の作業がまだ終わっていません。少し待ってからもう一度お試しください。")
        else -> error
    }

    fun abort() = act("session.abort")
    fun showDiff() = act("session.diff") {
        diff = it.getString("diff").ifBlank { "変更はありません。" } + if (it.optBoolean("truncated")) "\n（一部のみ表示）" else ""
    }

    /** What the page of a tool result asks the computer. A lost answer is never asked for twice. */
    suspend fun operateApp(expected: MacSession, item: String, request: JSONObject): JSONObject {
        if (session !== expected) throw ApiError("会話を開き直してください。")
        return call("session.app", request.put("session", expected.id).put("item", item))
    }

    fun listModels() = act("models.list") { models = it.objects("models") }

    fun selectModel(model: JSONObject) {
        val params = JSONObject().put("id", model.getString("id")).put("provider", model.getString("provider"))
        models = null
        act("session.model", params)
    }

    fun mode(expected: MacSession, target: MacMode, verified: Boolean) {
        if (session !== expected || !online || expected.mode == null || expected.mode == target) return
        if (target == MacMode.AiReview && !supportsAiReview) return
        if (target != MacMode.Confirm && !verified) return
        act("session.mode", JSONObject().put("mode", target.value).put("verified", verified))
    }

    fun answer(expected: MacSession, approval: Approval, decision: Decision, seen: Boolean, verified: Boolean,
               instruction: String = "") {
        val current = online && !busy && session === expected && approval in expected.approvals
        if (decision == Decision.Session && !expected.canAllowSession(approval)) return
        if (!approval.allows(decision, current, seen, verified, System.currentTimeMillis())) return
        val params = JSONObject().put("approval", approval.id).put("decision", decision.value)
            .put("verified", decision != Decision.Deny && verified)
        if (decision != Decision.Deny || instruction.isBlank()) {
            return act("approval.answer", params) { expected.approvals.remove(approval) }
        }
        // What does not arrive stays in the composer.
        val id = expected.id
        val before = drafts[id].orEmpty()
        val kept = listOf(before, instruction).filter { it.isNotBlank() }.joinToString("\n\n")
        drafts[id] = kept
        perform {
            call("approval.answer", params.put("session", id))
            if (session !== expected) return@perform
            expected.approvals.remove(approval)
            call("session.prompt", turn(instruction).put("session", id))
            if (drafts[id] == kept) if (before.isEmpty()) drafts.remove(id) else drafts[id] = before
        }
    }
}
