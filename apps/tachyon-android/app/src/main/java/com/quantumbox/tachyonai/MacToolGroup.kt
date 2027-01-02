package com.quantumbox.tachyonai

import androidx.annotation.DrawableRes

internal enum class ToolKind(@param:DrawableRes val icon: Int) {
    Command(R.drawable.ic_terminal), Search(R.drawable.ic_search), Read(R.drawable.ic_file),
    Change(R.drawable.ic_pencil), Other(R.drawable.ic_tool);

    fun text(count: Int) = when (this) {
        Command -> "${count}件のコマンドを実行"
        Search -> "${count}件を検索"
        Read -> "${count}件のファイルを確認"
        Change -> "${count}件のファイルを変更"
        Other -> "ツールを${count}件呼び出し"
    }

    /** Next to other kinds, where the whole sentence would not fit on a phone. */
    fun short(count: Int) = when (this) {
        Command -> "コマンド${count}件"
        Search -> "検索${count}件"
        Read -> "確認${count}件"
        Change -> "変更${count}件"
        Other -> "その他${count}件"
    }

    companion object {
        fun of(name: String) = when (name.lowercase()) {
            "bash" -> Command
            "grep", "find", "ls" -> Search
            "read" -> Read
            "edit", "write" -> Change
            else -> Other
        }
    }
}

internal sealed interface MacRow {
    data class Item(val item: MacItem) : MacRow

    /** Tools that ran one after another, told in one line of the conversation. */
    data class Tools(
        val steps: List<MacItem>,
        /** Whether the work goes on here: a tool runs, or pi thinks about the next one. */
        val live: Boolean = false,
    ) : MacRow {
        /** The first step's, so that a group stays open while more steps join it. */
        val id get() = steps.first().id
        val icon get() = ToolKind.of(steps.first().name).icon
        val running get() = steps.any { it.status == "running" }

        /** What was done. What did not happen is left to [problems]. */
        val summary: String get() {
            val counts = linkedMapOf<ToolKind, Int>()
            val files = mutableSetOf<Pair<ToolKind, String>>()
            for (tool in steps) {
                val kind = ToolKind.of(tool.name)
                if (tool.status == "denied" || (kind == ToolKind.Change && tool.status == "failed")) continue
                // Reading or changing one file again is still one file.
                if ((kind == ToolKind.Read || kind == ToolKind.Change) && !files.add(kind to tool.title)) continue
                counts[kind] = (counts[kind] ?: 0) + 1
            }
            counts.entries.singleOrNull()?.let { return it.key.text(it.value) }
            return counts.entries.joinToString(" · ") { it.key.short(it.value) }
        }

        val compactTitle: String get() {
            val kind = ToolKind.of(steps.first().name)
            val running = running || live
            if (steps.any { ToolKind.of(it.name) != kind }) {
                return "${steps.size}件の操作" + if (running) "を実行中" else ""
            }
            if (running && steps.size == 1) return when (kind) {
                ToolKind.Command -> "コマンドを実行中"
                ToolKind.Search -> "検索中"
                ToolKind.Read -> "ファイルを確認中"
                ToolKind.Change -> "ファイルを変更中"
                ToolKind.Other -> "ツールを実行中"
            }
            return summary.ifEmpty { "${steps.size}件の操作" } + if (running) "中" else ""
        }

        val problems get() = listOf("failed" to "失敗", "denied" to "拒否").mapNotNull { (status, label) ->
            steps.count { it.status == status }.takeIf { it > 0 }?.let { "${it}件$label" }
        }.joinToString(" · ").ifEmpty { null }
    }

    companion object {
        /**
         * Items that show nothing do not come between two tools. While the session is [working], a group
         * with a tool that runs is live, and so is one at the end.
         */
        fun of(items: List<MacItem>, working: Boolean = false): List<MacRow> = buildList {
            for (item in items) when (item.kind) {
                "tool" -> {
                    val group = lastOrNull() as? Tools
                    if (group == null) add(Tools(listOf(item))) else set(lastIndex, Tools(group.steps + item))
                }
                "assistant" -> if (item.text.isNotEmpty()) add(Item(item))
                "user", "notice" -> add(Item(item))
            }
            if (working) for (index in indices) {
                val group = this[index] as? Tools ?: continue
                if (group.running || index == lastIndex) set(index, group.copy(live = true))
            }
        }
    }
}

/**
 * One line for a tool. pi starts most commands by going to the session's own folder,
 * which would leave no room for the command itself.
 */
internal fun toolTitle(tool: MacItem, folder: String): String {
    val line = visible(tool.title.ifEmpty { tool.name }).lines().filter { it.isNotEmpty() }.joinToString(" ")
        .let { if (it.length > 400) it.take(400) + "…" else it }
    if (ToolKind.of(tool.name) != ToolKind.Command || folder.isEmpty()) return line
    for (path in listOf(folder, "\"$folder\"", "'$folder'")) {
        if (!line.startsWith("cd $path")) continue
        val rest = line.removePrefix("cd $path").trimStart()
        val command = rest.removePrefix("&&").trimStart()
        if (rest.startsWith("&&") && command.isNotEmpty()) return command
    }
    return line
}
