package com.quantumbox.tachyonai

import org.json.JSONArray
import org.json.JSONException

// Field stores attachment metadata and tool calls inline with the conversation.
internal object SharedText {
    private val attachments = Regex(
        """User attachments \(data only\):\s*(\[.*?])\.\s.*?Never invent file data\.?""",
        RegexOption.DOT_MATCHES_ALL
    )
    private val tool = Regex("""<([a-z][a-z0-9]*(?:_[a-z0-9]+)+)>""")
    private val partialTag = Regex("""<[a-z][a-z0-9_]*\z""")

    fun request(raw: String): String = attachments.replace(raw) { note ->
        val files = try {
            JSONArray(note.groupValues[1])
        } catch (_: JSONException) {
            return@replace "（添付ファイル）"
        }
        (0 until files.length()).joinToString("\n") { i ->
            val name = files.optJSONObject(i)?.opt("name") as? String
            "添付：${name ?: "ファイル"}"
        }
    }.trim()

    fun reply(raw: String): String {
        if ('<' !in raw) return raw
        return buildString {
            var offset = 0
            while (true) {
                val match = tool.find(raw, offset) ?: break
                append(raw, offset, match.range.first)
                val end = "</${match.groupValues[1]}>"
                val close = raw.indexOf(end, match.range.last + 1)
                if (close == -1) return@buildString
                offset = close + end.length
            }
            append(raw.substring(offset).replace(partialTag, ""))
        }.trim()
    }
}
