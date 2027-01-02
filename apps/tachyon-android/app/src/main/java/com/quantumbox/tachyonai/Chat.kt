package com.quantumbox.tachyonai

import android.content.Context
import android.net.Uri
import androidx.compose.runtime.*
import kotlinx.coroutines.*
import org.json.JSONObject

data class Message(
    val raw: String,
    val user: Boolean = false,
    val options: List<String> = emptyList(),
    val completion: Boolean? = null,
    val apps: List<McpAppView> = emptyList(),
) {
    val text get() = if (user) raw else SharedText.reply(raw)
}

private fun MutableList<Message>.appendEvent(event: Event) {
    when (event) {
        is Event.User -> add(Message(SharedText.request(event.text), user = true))
        Event.Accepted, is Event.Activity -> Unit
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
                is Event.App -> previous.copy(apps = previous.apps + event.view)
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
    data class Interrupted(
        val detail: String,
        val request: String,
        val files: List<ChatAttachment> = emptyList(),
    ) : Turn
}

class Chat(
    val login: Login,
    private val api: ChatApi,
    parent: CoroutineScope,
    val isDemo: Boolean = false,
    private val expired: () -> Unit,
) {
    internal var tab by mutableStateOf(MobileTab.Chat)
    internal val workDrafts = WorkDrafts()

    val tenantApi = (api as? TachyonApi)?.tenant
    internal val bots by lazy { BotLibrary(tenantApi) }
    /** Asks the server of a page shown in the open conversation. */
    internal suspend fun operateApp(app: String, body: JSONObject) =
        api.operateApp(session?.id ?: throw ApiError(BAD_RESPONSE), app, body)
    fun expire() { if (scope.isActive) expired() }

    internal val scope = CoroutineScope(parent.coroutineContext + SupervisorJob(parent.coroutineContext.job))
    private data class DraftKey(val sessionId: String?, val projectId: String?)
    private val drafts = mutableMapOf<DraftKey, String>()
    // A session can exist before its first execute is accepted. Preserve that
    // session's exact selection, even when another chat starts in the same project.
    private val pendingFiles = mutableMapOf<DraftKey, List<ProjectText>>()
    internal val archive = ChatArchive()
    internal val book = ProjectBook()
    private var projectId by mutableStateOf<String?>(null)
    private val excluded = mutableStateMapOf<String, Set<ProjectText>>()
    internal val currentProject get() = book.projects.find { it.id == projectId }
    internal val activeFiles get() = currentProject?.files.orEmpty().filterNot { excluded[projectId]?.contains(it) == true }

    internal fun includeFile(file: ProjectText, include: Boolean) {
        val id = projectId ?: return
        val files = excluded[id].orEmpty()
        excluded[id] = if (include) files - file else files + file
    }

    fun attach(context: Context, uris: List<Uri>) {
        if (uris.isEmpty()) return
        attachmentError = null
        scope.launch {
            val loaded = withContext(Dispatchers.IO) {
                uris.map { uri -> runCatching { AttachmentLoader.load(context.applicationContext, uri) } }
            }
            for (result in loaded) {
                result.fold(
                    onSuccess = { addAttachments(listOf(it)) },
                    onFailure = { attachmentError = attachmentError ?: it.message ?: "添付ファイルを読み込めませんでした" },
                )
            }
        }
    }

    fun addAttachments(files: List<ChatAttachment>) {
        attachmentError = null
        for (file in files) {
            val total = attachments.sumOf { it.data.size }
            if (total + file.data.size > AttachmentLoader.maximumTotalBytes) {
                attachmentError = "添付の合計が大きすぎます (合計 約3MB まで)"
                continue
            }
            attachments.add(file)
        }
    }

    fun removeAttachment(id: String) {
        attachments.removeAll { it.id == id }
        attachmentError = null
    }

    fun restoreAttachments(files: List<ChatAttachment>) {
        attachments.clear()
        addAttachments(files)
    }

    internal fun loadLocalData(context: android.content.Context) {
        val tenant = tenantApi ?: return
        runRequest({ book.unavailable(it); archive.unavailable() }) {
            val key = accountPartition(tenant, tenant.bearer())
            archive.load(KeystoreVault(context.applicationContext, "chat_archive_" + key))
            book.load(KeystoreVault(context.applicationContext, "chat_projects_" + key))
        }
    }

    internal fun setArchived(item: Session, archived: Boolean) = scope.launch {
        if (turn is Turn.Streaming && session?.id == item.id) return@launch
        if (archive.set(item.id, archived) && archived && session?.id == item.id) open(null)
    }

    private var turnJob: Job? = null
    private var listJob: Job? = null
    var session by mutableStateOf<Session?>(null)
        private set
    val messages = mutableStateListOf<Message>()
    var turn by mutableStateOf<Turn>(Turn.Ready)
        private set
    var draft by mutableStateOf("")
    val attachments = mutableStateListOf<ChatAttachment>()
    var attachmentError by mutableStateOf<String?>(null)
        private set
    var sessions by mutableStateOf(emptyList<Session>())
        private set
    internal val visibleSessions get() = if (tenantApi != null && !archive.ready && archive.error == null) {
        emptyList()
    } else sessions.filterNot { it.id in archive.ids }
    internal val archivedSessions get() = sessions.filter { it.id in archive.ids }
    private var nextOffset by mutableStateOf<Int?>(null)
    internal val hasOlderSessions get() = nextOffset != null
    internal var loadingSessions by mutableStateOf(false)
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
        if (isDemo) scope.launch {
            archive.load(null)
            book.load(null)
        }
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

    fun refreshSessions() = loadSessions(0)

    internal fun loadOlderSessions() {
        if (!loadingSessions) nextOffset?.let(::loadSessions)
    }

    private fun loadSessions(offset: Int) {
        listJob?.cancel()
        listError = null
        loadingSessions = true
        listJob = runRequest({
            loadingSessions = false
            listError = it
        }) {
            val result = api.sessions(offset)
            currentCoroutineContext().ensureActive()
            // The cursor counts server rows only. Pending local drafts and page overlaps
            // must not move it or crowd an older archived conversation out of the list.
            val keep = if (offset > 0) sessions else sessions.filter { local ->
                (local.id == session?.id || drafts.keys.any { it.sessionId == local.id }) && result.none { it.id == local.id }
            }
            sessions = (keep + result).distinctBy { it.id }
            nextOffset = if (result.size == SESSION_PAGE_SIZE) offset + result.size else null
            result.find { it.id == session?.id }?.let { session = it }
            loadingSessions = false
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

    fun open(next: Session?, project: String? = next?.projectId) {
        if (turn is Turn.Streaming) return
        turnJob?.cancel()
        val key = DraftKey(session?.id, projectId)
        if (draft.isBlank()) drafts.remove(key) else drafts[key] = draft
        draft = drafts.remove(DraftKey(next?.id, project)).orEmpty()
        projectId = project
        session = next
        messages.clear()
        turn = Turn.Ready
        if (next == null) return
        turn = Turn.Loading
        turnJob = runRequest({ turn = Turn.LoadError(it) }) {
            val history = api.history(next.id)
            currentCoroutineContext().ensureActive()
            if (history.isNotEmpty()) pendingFiles.remove(DraftKey(next.id, project))
            messages.addAll(buildList { history.forEach { appendEvent(it) } })
            turn = Turn.Ready
        }
    }

    fun send() {
        val selected = model ?: return
        val files = attachments.toList()
        val task = draft.trim().ifEmpty {
            if (files.isEmpty()) return
            "添付したファイルを確認してください。"
        }
        if (turn !is Turn.Ready && turn !is Turn.Interrupted) return
        val source = projectId
        val project = currentProject?.let { current ->
            val existing = session
            val projectFiles = if (existing == null) activeFiles else {
                // Do not include a file added or replaced since the interrupted attempt.
                pendingFiles[DraftKey(existing.id, source)].orEmpty().filter { it in current.files }
            }
            current.copy(files = projectFiles)
        }
        val reasoning = effort.takeIf { selected.supportsEffort }
        draft = ""
        attachments.clear()
        attachmentError = null
        messages.add(Message(task, user = true))
        turn = Turn.Streaming("考え中…")
        turnJob = runRequest({
            turn = Turn.Interrupted(it, task, files)
            if (session != null) refreshSessions()
        }) {
            val id = session?.id ?: api.create(source).also {
                currentCoroutineContext().ensureActive()
                val created = Session(it, task.take(36), source)
                if (project != null) {
                    if (project.files.isNotEmpty()) pendingFiles[DraftKey(it, source)] = project.files
                    excluded.remove(project.id)
                }
                session = created
                sessions = listOf(created) + sessions.filterNot { old -> old.id == created.id }
            }
            val key = DraftKey(id, source)
            api.execute(id, task, selected.id, reasoning, project, files).collect { event ->
                currentCoroutineContext().ensureActive()
                when (event) {
                    Event.Accepted -> pendingFiles.remove(key)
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
