package com.quantumbox.tachyonai

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import org.json.JSONObject

/**
 * Development the reader asked a Bot for in this chat. The agent pushes and opens the
 * pull request itself; the app only shows how the work goes.
 */
internal data class BotDevelopment(val id: String, val title: String, val place: String, val runs: List<Run>) {
    data class Run(val status: String, val job: String?)

    companion object {
        fun read(row: JSONObject) = BotDevelopment(
            row.getString("id"), row.getString("title"),
            listOfNotNull(row.stringOrNull("repository")?.substringAfterLast('/'),
                row.stringOrNull("mac")?.let { "$it で実行" }).joinToString(" · "),
            row.objects("runs").map { Run(it.getString("status"), it.stringOrNull("coding_job_id")) }
        )
    }
}

/** What a coding job says about itself. Nothing else of the job is kept. */
internal data class BotDevelopmentJob(val status: String, val pullRequest: String?, val submissionFailed: Boolean) {
    val ended get() = status !in setOf("queued", "running")

    companion object {
        // Only a pull request on github.com becomes a link.
        private val address = Regex("https://github\\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/pull/[1-9][0-9]*")

        fun read(reply: JSONObject): BotDevelopmentJob {
            val job = reply.getJSONObject("job")
            val result = job.optJSONObject("normalized_output")?.optJSONObject("body")
            return BotDevelopmentJob(job.getString("status"),
                result?.stringOrNull("pr_url")?.takeIf(address::matches),
                result?.optJSONObject("submission")?.stringOrNull("status") == "failed")
        }
    }
}

/** The development list of one Bot chat. */
internal class BotDevelopments(private val library: BotLibrary, private val bot: Bot) {
    var items by mutableStateOf(emptyList<BotDevelopment>())
        private set
    private val jobs = mutableStateMapOf<String, BotDevelopmentJob>()

    /** This server or company has no such list, so there is nothing to ask again. */
    var unavailable by mutableStateOf(false)
        private set

    val active get() = items.count(::isActive)

    fun isActive(item: BotDevelopment): Boolean {
        val run = item.runs.lastOrNull() ?: return false
        if (run.status == "starting") return true
        return run.status == "started" && run.job != null && jobs[run.job]?.ended != true
    }

    fun label(item: BotDevelopment): String {
        val run = item.runs.lastOrNull()
        if (run == null || run.status == "starting") return "開始しています"
        if (run.status == "failed") return "開始できませんでした"
        if (run.status != "started" || run.job == null) return "開始を確認できません"
        val job = jobs[run.job]
        return when (job?.status) {
            "queued" -> "開始待ち"
            "running" -> "実行中"
            "succeeded" -> if (job.submissionFailed) "PRを作れませんでした" else "作業完了"
            "failed" -> "失敗"
            "cancelled" -> "中止"
            "hidden" -> "状態を見る権限がありません"
            else -> "受付済み"
        }
    }

    /** A later run adds to the same pull request, so an earlier one still counts. */
    fun pullRequest(item: BotDevelopment) =
        item.runs.asReversed().firstNotNullOfOrNull { run -> run.job?.let { jobs[it]?.pullRequest } }

    /** A failed look leaves the chat and the last known list as they are. */
    suspend fun refresh() {
        quietly(denied = { unavailable = true; items = emptyList() }) {
            val page = library.call(bot, "work")
            unavailable = !page.optBoolean("available")
            items = if (unavailable) emptyList() else page.objects("work").map(BotDevelopment::read)
        }
        for (id in items.mapNotNull { it.runs.lastOrNull()?.job }) {
            if (jobs[id]?.ended == true) continue
            quietly(denied = { jobs[id] = BotDevelopmentJob("hidden", null, false) }) {
                jobs[id] = BotDevelopmentJob.read(library.codingJob(id))
            }
        }
    }

    private suspend fun quietly(denied: () -> Unit, read: suspend () -> Unit) {
        try {
            read()
        } catch (e: CancellationException) {
            throw e
        } catch (e: AuthExpired) {
            throw e
        } catch (e: ApiError) {
            if (e.status == 403 || e.status == 404) denied()
        } catch (_: Exception) {
            // Keep what was known until the next look.
        }
    }
}

/** One line that opens to the list. Nothing where no development was asked for. */
@Composable
internal fun BotDevelopmentPanel(developments: BotDevelopments) {
    if (developments.items.isEmpty()) return
    var open by remember { mutableStateOf(false) }
    val browser = LocalUriHandler.current
    val colors = MaterialTheme.colorScheme
    Surface(Modifier.widthIn(max = 720.dp).fillMaxWidth().padding(vertical = 4.dp),
        shape = RoundedCornerShape(17.dp), border = BorderStroke(1.dp, colors.outlineVariant)) {
        Column {
            Row(Modifier.fillMaxWidth()
                .clickable(role = Role.Button, onClickLabel = if (open) "閉じる" else "開く") { open = !open }
                .heightIn(min = 48.dp).padding(horizontal = 14.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("開発の仕事", fontWeight = FontWeight.SemiBold)
                Text(if (developments.active > 0) "${developments.active}件が進行中" else "${developments.items.size}件",
                    Modifier.weight(1f), color = colors.onSurfaceVariant, style = MaterialTheme.typography.labelMedium)
                Icon(if (open) Icons.Default.KeyboardArrowUp else Icons.Default.KeyboardArrowDown, null,
                    tint = colors.onSurfaceVariant)
            }
            AnimatedVisibility(open) {
                Column(Modifier.heightIn(max = 260.dp).verticalScroll(rememberScrollState())) {
                    developments.items.forEach { item ->
                        HorizontalDivider(color = colors.outlineVariant)
                        Row(Modifier.fillMaxWidth().padding(start = 14.dp, end = 6.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f).padding(vertical = 9.dp)) {
                                Text(item.title, maxLines = 2, overflow = TextOverflow.Ellipsis,
                                    style = MaterialTheme.typography.bodyMedium)
                                Text(listOf(developments.label(item), item.place).filter(String::isNotEmpty).joinToString(" · "),
                                    color = colors.onSurfaceVariant, style = MaterialTheme.typography.labelMedium)
                            }
                            developments.pullRequest(item)?.let { url ->
                                TextButton(onClick = { runCatching { browser.openUri(url) } }) {
                                    Text("PR #" + url.substringAfterLast('/'))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
