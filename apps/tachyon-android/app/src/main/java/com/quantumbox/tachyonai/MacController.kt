package com.quantumbox.tachyonai

import androidx.compose.runtime.*
import kotlinx.coroutines.*
import org.json.JSONObject
import java.util.UUID

internal data class MacPower(val percent: Int, val plugged: Boolean) {
    val description get() = "電池 ${percent}%" + if (plugged) "・電源接続中" else ""
}

internal class MacController(
    private val macs: Macs,
    private val scope: CoroutineScope,
    private val expire: () -> Unit,
) {
    var enabled by mutableStateOf(false)
        private set
    var hosts by mutableStateOf<List<MacHost>?>(null)
    var digits by mutableStateOf<String?>(null)
    var active by mutableStateOf<MacHost?>(null)
    var online by mutableStateOf(false)
    var power by mutableStateOf<MacPower?>(null)
    var folders by mutableStateOf(emptyList<JSONObject>())
    var sessions by mutableStateOf(emptyList<JSONObject>())
    var session by mutableStateOf<MacSession?>(null)
    var busy by mutableStateOf(false)
    var problem by mutableStateOf<String?>(null)
    var diff by mutableStateOf<String?>(null)
    var models by mutableStateOf<List<JSONObject>?>(null)
    val drafts = mutableStateMapOf<String, String>()

    private var connection: Job? = null
    private var work: Job? = null
    private var peer: MacPeer? = null
    private val waiting = mutableMapOf<String, CompletableDeferred<JSONObject>>()
    private var opening: MutableList<JSONObject>? = null

    private fun perform(block: suspend () -> Unit) {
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
                    is ApiError -> problem = e.message
                    else -> problem = "Mac と通信できませんでした。操作を繰り返す前に Mac 側の状態を確認してください。"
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

    fun pair(text: String) = perform {
        val link = try {
            RemoteLink.parse(text)
        } catch (_: Exception) {
            throw ApiError("pi-remote pair で表示した QR コードを読み取ってください。")
        }
        try {
            macs.pair(link) { digits = it }
            reloadHosts().singleOrNull { it.id == link.host }?.let(::startConnection)
        } finally {
            digits = null
        }
    }

    fun remove(id: String) = perform {
        macs.remove(id)
        reloadHosts()
    }

    private suspend fun call(method: String, params: JSONObject = JSONObject()): JSONObject {
        val socket = peer ?: throw ApiError("Mac に接続してください。")
        val id = UUID.randomUUID().toString()
        val answer = CompletableDeferred<JSONObject>()
        waiting[id] = answer
        try {
            return withTimeout(60_000) {
                socket.send(JSONObject().put("id", id).put("method", method).put("params", params))
                answer.await()
            }
        } finally {
            waiting.remove(id)
        }
    }

    private fun clearConnection() {
        peer?.close()
        peer = null
        online = false
        power = null
        session = null
        models = null
        diff = null
        opening = null
        val pending = waiting.values.toList()
        waiting.clear()
        pending.forEach { it.completeExceptionally(ApiError("接続が切れました。操作結果を Mac で確認してください。")) }
    }

    fun close() {
        work?.cancel()
        connection?.cancel()
        clearConnection()
        active = null
        hosts = null
        enabled = false
        sessions = emptyList()
        folders = emptyList()
        drafts.clear()
        digits = null
        problem = null
        busy = false
    }

    fun connect(host: MacHost) {
        if (!busy) startConnection(host)
    }

    private fun startConnection(host: MacHost) {
        if (!macs.enabled || !host.paired || online || connection?.isActive == true) return
        connection?.cancel()
        active = host
        problem = null
        connection = scope.launch {
            try {
                val socket = macs.connect(host.id)
                if (!isActive) {
                    socket.close()
                    return@launch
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
                                    answer.completeExceptionally(ApiError("Mac が操作を受け付けませんでした。状態を更新してください。"))
                                } else answer.complete(message.getJSONObject("result"))
                            } else if (message.has("event")) {
                                val event = message.getJSONObject("event")
                                when (event.getString("type")) {
                                    "power" -> power = event.optJSONObject("power")?.let {
                                        MacPower(it.getInt("percent").coerceIn(0, 100), it.optBoolean("plugged"))
                                    }
                                    "sessions" -> update.trySend(Unit)
                                }
                                val buffer = opening
                                if (buffer != null) {
                                    check(buffer.size < 4096)
                                    buffer.add(message)
                                } else if (session?.apply(message) == false) {
                                    val id = session!!.id
                                    session = null
                                    launch(start = CoroutineStart.UNDISPATCHED) { load(id) }
                                }
                            }
                        }
                    }
                    val hello = call("hello", JSONObject().put("protocol", 1))
                    require(hello.getInt("protocol") == 1)
                    folders = hello.objects("folders")
                    update.trySend(Unit)
                    for (signal in update) {
                        sessions = call("sessions.list").objects("sessions")
                        online = true
                    }
                }
            } catch (e: Exception) {
                if (isActive) {
                    if (e is AuthExpired) expire()
                    else problem = "接続できないか、接続が切れました。Mac 側の状態を確認してから再接続してください。"
                }
            } finally {
                if (connection == coroutineContext.job || isActive) clearConnection()
            }
        }
    }

    fun refreshSessions() = perform { sessions = call("sessions.list").objects("sessions") }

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

    fun create(folder: String, text: String) = perform {
        require(folders.any { it.getString("path") == folder } && text.isNotBlank())
        val result = call("session.create", JSONObject().put("folder", folder).put("text", text.trim()))
        val id = result.optJSONObject("session")?.getString("id") ?: result.getString("session")
        load(id)
    }

    private fun act(method: String, params: JSONObject = JSONObject(), after: (JSONObject) -> Unit = {}) {
        val current = session ?: return
        perform {
            val result = call(method, params.put("session", current.id))
            if (session === current) after(result)
        }
    }

    fun leave() = act("session.close") {
        session = null
        models = null
        diff = null
    }

    fun prompt() {
        val id = session?.id ?: return
        val draft = drafts[id] ?: return
        if (draft.isBlank()) return
        act("session.prompt", JSONObject().put("text", draft.trim())) {
            if (drafts[id] == draft) drafts.remove(id)
        }
    }

    fun abort() = act("session.abort")
    fun showDiff() = act("session.diff") {
        diff = it.getString("diff").ifBlank { "変更はありません。" } + if (it.optBoolean("truncated")) "\n（一部のみ表示）" else ""
    }

    fun listModels() = act("models.list") { models = it.objects("models") }

    fun selectModel(model: JSONObject) {
        val params = JSONObject().put("id", model.getString("id")).put("provider", model.getString("provider"))
        models = null
        act("session.model", params)
    }

    fun mode(expected: MacSession, auto: Boolean, verified: Boolean) {
        if (session !== expected || !online || expected.mode == null || (auto && !verified)) return
        act("session.mode", JSONObject().put("mode", if (auto) "auto" else "confirm").put("verified", auto))
    }

    fun answer(expected: MacSession, approval: Approval, decision: Decision, seen: Boolean, verified: Boolean) {
        val current = online && !busy && session === expected && approval in expected.approvals
        if (!approval.allows(decision, current, seen, verified, System.currentTimeMillis())) return
        val params = JSONObject().put("approval", approval.id).put("decision", decision.value)
            .put("verified", decision != Decision.Deny && verified)
        act("approval.answer", params) { expected.approvals.remove(approval) }
    }
}
