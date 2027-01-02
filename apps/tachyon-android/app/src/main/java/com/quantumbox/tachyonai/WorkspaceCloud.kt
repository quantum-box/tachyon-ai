package com.quantumbox.tachyonai

import androidx.compose.runtime.*
import kotlinx.coroutines.*
import org.json.JSONObject
import java.net.URLEncoder

private const val CLOUD = "v1/agent/cloud-coding-jobs"
private val jobID = Regex("[A-Za-z0-9_-]+")
private val github = Regex("https://github\\.com/[A-Za-z0-9_-][A-Za-z0-9_.-]*/[A-Za-z0-9_.-]+")
private fun validRepo(url: String) = github.matches(url) && url.substringAfterLast('/') !in listOf(".", "..")
private fun query(text: String) = URLEncoder.encode(text, "UTF-8")
private fun checkedID(id: String): String = id.also { if (!jobID.matches(it)) throw ApiError(BAD_RESPONSE) }

internal data class CloudPermissions(
    val create: Boolean, val cancel: Boolean, val repositories: Boolean, val privateRepos: Boolean,
) {
    val canStart get() = create && repositories

    companion object {
        fun read(data: JSONObject) = CloudPermissions(data.opt("can_create") == true, data.opt("can_cancel") == true,
            data.opt("can_select_repository") == true, data.opt("can_clone_private_repositories") == true)
    }
}

internal data class CloudRepo(val url: String, val branch: String, val privateRepo: Boolean) {
    val name get() = url.removePrefix("https://github.com/")
    fun allowed(permissions: CloudPermissions) = permissions.canStart && validRepo(url) && (!privateRepo || permissions.privateRepos)

    companion object {
        fun read(row: JSONObject) = CloudRepo(row.getString("html_url"), row.getString("default_branch"), row.opt("private") != false)
    }
}

internal data class CloudJob(val id: String, val key: String, val status: String, val title: String?, val prompt: String,
    val created: String, val updated: String, val repository: String?, val branch: String?, val backend: String?,
    val agent: String? = null) {
    val active get() = status == "running" || status == "queued"
    val resumable get() = status == "succeeded" || (status == "cancelled" && backend == "workspace_runtime")
    val state get() = when (status) {
        "queued" -> "開始待ち"
        "running" -> "実行中"
        "succeeded" -> "完了"
        "failed" -> "失敗"
        "cancelled" -> "中止"
        else -> "状態不明"
    }

    companion object {
        fun read(row: JSONObject): CloudJob {
            val id = checkedID(row.getString("coding_job_id"))
            fun value(key: String) = row.stringOrNull(key)?.takeIf { it.isNotBlank() }
            return CloudJob(id, value("session_key") ?: value("session_pvc_claim") ?: id,
                row.getString("status"), value("session_title"), value("prompt_preview").orEmpty(),
                row.getString("created_at"), row.getString("updated_at"),
                value("repository_url")?.takeIf(::validRepo), value("branch"), value("execution_backend"), value("agent"))
        }
    }
}

internal class CloudSession(val turns: List<CloudJob>) {
    val latest = turns.last()
    val title = turns.asReversed().firstNotNullOfOrNull { it.title }
        ?: turns.first().prompt.ifBlank { "クラウドのセッション" }
    val repo = turns.firstNotNullOfOrNull { it.repository }?.removePrefix("https://github.com/")
    val branch = turns.firstNotNullOfOrNull { it.branch }

    companion object {
        fun grouped(jobs: List<CloudJob>) = jobs.distinctBy { it.id }.groupBy { it.key }.values
            .map { CloudSession(it.sortedWith(compareBy({ job -> job.created }, { job -> job.id }))) }
            .sortedByDescending { it.latest.updated }
    }
}

/** Only the response or assistant deltas are conversation text. Never render arbitrary tool payloads. */
internal data class CloudTurn(val prompt: String, val answer: String, val error: String?, val pullRequest: String?,
                              val submissionFailed: Boolean) {
    companion object {
        private val delta = Regex("(?i)(?:(?:codex|pi|opencode|response|item)[_/.])*(?:agent[_/.]?message(?:[_/.]?text)?|(?:output[_/.])?text)[_/.]?delta")
        private fun text(data: Any?, depth: Int = 0): String? {
            if (data is String) return data
            if (depth >= 8 || data !is JSONObject) return null
            return listOf("text", "delta", "content", "message", "output").firstNotNullOfOrNull(data::stringOrNull)
                ?: listOf("params", "item", "body").firstNotNullOfOrNull { text(data.opt(it), depth + 1) }
        }

        fun read(data: JSONObject, id: String): CloudTurn {
            val job = data.getJSONObject("job")
            if (job.getString("coding_job_id") != id) throw ApiError(BAD_RESPONSE)
            val output = job.optJSONObject("normalized_output")?.opt("body")
            val answer = text(output)?.takeIf { it.isNotBlank() } ?: buildString {
                val events = job.optJSONArray("raw_events") ?: return@buildString
                for (index in 0 until events.length()) {
                    val event = events.optJSONObject(index) ?: continue
                    if (delta.matches(event.optString("event_type"))) text(event.opt("payload"))?.let { append(it) }
                }
            }
            val result = output as? JSONObject
            val pr = result?.stringOrNull("pr_url")?.takeIf {
                validRepo(it.substringBeforeLast("/pull/", "")) && Regex("[1-9][0-9]*").matches(it.substringAfterLast("/pull/"))
            }
            return CloudTurn(job.getString("prompt"), answer, job.stringOrNull("error_message"), pr,
                result?.optJSONObject("submission")?.stringOrNull("status") == "failed")
        }
    }
}

/** Lists what the person put away if [archived], or everything else. */
internal class WorkspaceCloud(private val api: TenantApi, val archived: Boolean = false) {
    var sessions by mutableStateOf(emptyList<CloudSession>())
        private set
    var permissions by mutableStateOf<CloudPermissions?>(null)
        private set
    var loading by mutableStateOf(false)
        private set
    var cursor by mutableStateOf<String?>(null)
        private set
    var error by mutableStateOf<String?>(null)
        private set
    private data class JobPage(val jobs: List<CloudJob>, val next: String?)
    private var pages = emptyList<JobPage>()

    // The API sorts by job ID. An older page can still contain the active session.
    suspend fun refresh(more: Boolean = false, polling: Boolean = false) {
        if (loading || (more && cursor == null)) return
        loading = true
        error = null
        try {
            val loaded = if (more) pages.toMutableList() else mutableListOf()
            val seen = loaded.mapNotNullTo(mutableSetOf()) { it.next }
            val count = if (more) pages.size + 1 else maxOf(pages.size, 1)
            var capabilities = permissions
            for (index in loaded.size until count) {
                val after = loaded.lastOrNull()?.next
                if (index > 0 && after == null) break
                val cached = pages.getOrNull(index)
                val page = if (polling && index > 0 && cached != null && pages[index - 1].next == after &&
                    cached.jobs.none { it.active }) {
                    cached
                } else {
                    val suffix = if (after == null) "" else "&cursor=" + query(after)
                    val response = api.read("$CLOUD?limit=50&archived=$archived$suffix")
                    currentCoroutineContext().ensureActive()
                    capabilities = CloudPermissions.read(response.getJSONObject("capabilities"))
                    JobPage(response.objects("jobs").map(CloudJob::read), response.stringOrNull("next_cursor"))
                }
                if (page.next != null && (page.next.isBlank() || !seen.add(page.next))) throw ApiError(BAD_RESPONSE)
                loaded += page
            }
            val jobs = loaded.flatMap { it.jobs }.sortedByDescending { it.updated }
            sessions = CloudSession.grouped(jobs)
            pages = loaded
            permissions = capabilities
            cursor = loaded.lastOrNull()?.next
        } catch (e: AuthExpired) {
            clearAccess()
            throw e
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            permissions = null
            if (e is ApiError && e.status in listOf(401, 403, 404)) {
                clearAccess()
                error = "このアカウントではクラウドを利用できません。"
            } else error = "クラウドの作業を更新できませんでした。"
        } finally {
            loading = false
        }
    }

    /** Moves a session between this list and the other one. Any of its jobs stands for all of them. */
    suspend fun move(session: CloudSession, moved: () -> Unit = {}) {
        require(!session.latest.active)
        api.request("$CLOUD/${checkedID(session.latest.id)}/session", JSONObject().put("archived", !archived), "PATCH")
        sessions = sessions.filterNot { it.latest.key == session.latest.key }
        moved()
        refresh()
    }

    private fun clearAccess() {
        permissions = null
        pages = emptyList()
        sessions = emptyList()
        cursor = null
    }

    suspend fun turn(job: CloudJob) = CloudTurn.read(api.read("v1/agent/coding-jobs/${checkedID(job.id)}"), job.id)

    suspend fun repositories(search: String, page: Int): Pair<List<CloudRepo>, Boolean> {
        val permission = requireNotNull(permissions)
        require(permission.canStart && page > 0)
        val result = api.read("v1/apps/github/repositories?per_page=50&page=$page&search=" + query(search.trim()))
        return result.objects("repositories").map(CloudRepo::read).filter { it.allowed(permission) } to result.optBoolean("has_next_page")
    }

    suspend fun cancel(job: CloudJob) {
        require(permissions?.cancel == true && job.active)
        api.request("$CLOUD/${checkedID(job.id)}/cancel", JSONObject())
    }

    /** Single submission, without automatic retries. A new cloud session cannot publish changes. */
    suspend fun submit(text: String, repo: CloudRepo? = null, branch: String = "", agent: String = "pi",
                       resume: CloudJob? = null): String {
        val permission = requireNotNull(permissions)
        require(permission.create && text.isNotBlank())
        val body = JSONObject().put("prompt", text.trim())
        if (resume == null) {
            require(repo != null && repo.allowed(permission) && agent in listOf("pi", "codex"))
            body.put("repository_url", repo.url).put("agent", agent)
            if (branch.isNotBlank()) body.put("branch", branch.trim())
            body.put("workspace_options", JSONObject().put("git_policy", "local_only")
                .put("max_turns", 20).put("budget_cents", 1000))
        } else {
            require(resume.resumable && repo == null)
            body.put("resume_coding_job_id", checkedID(resume.id))
        }
        return checkedID(api.request(CLOUD, body).getString("coding_job_id"))
    }
}
