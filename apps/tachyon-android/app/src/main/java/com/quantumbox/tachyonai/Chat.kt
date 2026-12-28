package com.quantumbox.tachyonai

import androidx.compose.runtime.*
import kotlinx.coroutines.*

data class Message(
    val raw: String,
    val user: Boolean = false,
    val options: List<String> = emptyList(),
    val completion: Boolean? = null,
) {
    val text get() = if (user) raw else SharedText.reply(raw)
}

private fun MutableList<Message>.appendEvent(event: Event) {
    when (event) {
        is Event.User -> add(Message(SharedText.request(event.text), user = true))
        is Event.Activity -> Unit
        else -> {
            if (lastOrNull()?.user != false) add(Message(""))
            val previous = last()
            this[lastIndex] = when (event) {
                is Event.Text -> {
                    val separate = previous.completion != null && previous.completion != event.completion
                    previous.copy(
                        raw = previous.raw + (if (separate) "\n\n" else "") + event.text,
                        completion = event.completion,
                    )
                }
                is Event.Options -> previous.copy(options = event.options)
                else -> previous
            }
        }
    }
}

sealed interface Turn {
    data object Ready : Turn
    data object Loading : Turn
    data class LoadError(val detail: String) : Turn
    data class Streaming(val status: String) : Turn
    data class Interrupted(val detail: String, val request: String) : Turn
}

class Chat(
    val login: Login,
    private val api: ChatApi,
    parent: CoroutineScope,
    val isDemo: Boolean = false,
    private val expired: () -> Unit,
) {
    val tenantApi = (api as? TachyonApi)?.tenant
    internal val bots by lazy { BotLibrary(tenantApi) }
    fun expire() { if (scope.isActive) expired() }

    internal val scope = CoroutineScope(parent.coroutineContext + SupervisorJob(parent.coroutineContext.job))
    private val drafts = mutableMapOf<String?, String>()
    private var turnJob: Job? = null
    private var listJob: Job? = null
    var session by mutableStateOf<Session?>(null)
        private set
    val messages = mutableStateListOf<Message>()
    var turn by mutableStateOf<Turn>(Turn.Ready)
        private set
    var draft by mutableStateOf("")
    var sessions by mutableStateOf(emptyList<Session>())
        private set
    var listError by mutableStateOf<String?>(null)
        private set
    var models by mutableStateOf(emptyList<Model>())
        private set
    var model by mutableStateOf<Model?>(null)
        private set
    var modelError by mutableStateOf<String?>(null)
        private set
    var effort by mutableStateOf<String?>(null)

    init {
        refreshSessions()
        refreshModels()
    }

    fun close() = scope.cancel()

    private fun runRequest(failed: (String) -> Unit, work: suspend () -> Unit) = scope.launch {
        try {
            work()
        } catch (e: Exception) {
            ensureActive()
            when (e) {
                is CancellationException -> throw e
                is AuthExpired -> expired()
                is ApiError -> failed(e.message ?: "処理できませんでした。")
                else -> failed("通信に失敗しました。接続を確認してください。")
            }
        }
    }

    fun refreshSessions() {
        listJob?.cancel()
        listError = null
        listJob = runRequest({ listError = it }) {
            val result = api.sessions()
            currentCoroutineContext().ensureActive()
            val pending = sessions.filter { local ->
                (local.id == session?.id || local.id in drafts) && result.none { it.id == local.id }
            }
            sessions = pending + result
            result.find { it.id == session?.id }?.let { session = it }
        }
    }

    fun refreshModels() {
        modelError = null
        runRequest({ modelError = it }) {
            models = api.models()
            model = models.firstOrNull { it.id.contains("gpt-6") }
                ?: models.firstOrNull { it.id == "anthropic/claude-sonnet-5" }
                ?: models.firstOrNull()
            if (model == null) modelError = "利用できるモデルがありません。"
        }
    }

    fun choose(next: Model) {
        model = next
        if (!next.supportsEffort) effort = null
    }

    fun open(next: Session?) {
        if (turn is Turn.Streaming) return
        turnJob?.cancel()
        val key = session?.id
        if (draft.isBlank()) drafts.remove(key) else drafts[key] = draft
        draft = drafts.remove(next?.id).orEmpty()
        session = next
        messages.clear()
        turn = Turn.Ready
        if (next == null) return
        turn = Turn.Loading
        turnJob = runRequest({ turn = Turn.LoadError(it) }) {
            val history = api.history(next.id)
            currentCoroutineContext().ensureActive()
            messages.addAll(buildList { history.forEach { appendEvent(it) } })
            turn = Turn.Ready
        }
    }

    fun send() {
        val selected = model ?: return
        val task = draft.trim()
        if (task.isEmpty() || (turn !is Turn.Ready && turn !is Turn.Interrupted)) return
        val reasoning = effort.takeIf { selected.supportsEffort }
        draft = ""
        messages.add(Message(task, user = true))
        turn = Turn.Streaming("考え中…")
        turnJob = runRequest({
            turn = Turn.Interrupted(it, task)
            if (session != null) refreshSessions()
        }) {
            val id = session?.id ?: api.create().also {
                currentCoroutineContext().ensureActive()
                val created = Session(it, task.take(36))
                session = created
                sessions = listOf(created) + sessions.filterNot { old -> old.id == created.id }
            }
            api.execute(id, task, selected.id, reasoning).collect { event ->
                currentCoroutineContext().ensureActive()
                when (event) {
                    is Event.User -> Unit
                    is Event.Activity -> turn = Turn.Streaming(event.text)
                    else -> {
                        messages.appendEvent(event)
                        turn = Turn.Streaming("")
                    }
                }
            }
            if (messages.last().user) throw ApiError("返答がありませんでした。")
            turn = Turn.Ready
            refreshSessions()
        }
    }

    fun stop() {
        if (turn !is Turn.Streaming) return
        turnJob?.cancel()
        turn = Turn.Interrupted("生成を停止しました。", messages.last { it.user }.text)
        refreshSessions()
    }
}
