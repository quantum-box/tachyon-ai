package com.quantumbox.tachyonai

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.compose.runtime.*
import java.io.ByteArrayOutputStream
import java.util.Base64
import java.util.UUID
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject

data class ProjectText(val name: String, val text: String) {
    internal fun attachment(): JSONObject = JSONObject().put("filename", name)
        .put("content_type", "text/plain").put("data", Base64.getEncoder().encodeToString(text.encodeToByteArray()))

    companion object {
        internal const val LIMIT = 256 * 1024
        internal fun read(context: Context, uri: Uri): ProjectText {
            require(uri.scheme == "content")
            val resolver = context.contentResolver
            val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            }.orEmpty().substringAfterLast('/').filterNot { it.isISOControl() || it == '\\' }
                .take(120).ifBlank { "メモ.txt" }
            val bytes = ByteArrayOutputStream()
            requireNotNull(resolver.openInputStream(uri)).use { input ->
                val chunk = ByteArray(8192)
                while (true) {
                    val count = input.read(chunk)
                    if (count <= 0) break
                    require(bytes.size() + count <= LIMIT)
                    bytes.write(chunk, 0, count)
                }
            }
            val text = bytes.toByteArray().decodeToString(throwOnInvalidSequence = true)
            require(text.isNotBlank() && '\u0000' !in text)
            return ProjectText(name, text)
        }
    }
}

data class ChatProject(
    val id: String = UUID.randomUUID().toString(), val name: String = "",
    val instructions: String = "", val files: List<ProjectText> = emptyList(),
) {
    internal fun json() = JSONObject().put("id", id).put("name", name).put("instructions", instructions)
        .put("files", JSONArray(files.map { JSONObject().put("name", it.name).put("text", it.text) }))

    internal fun applyTo(body: JSONObject) {
        if (instructions.isNotBlank()) body.put("user_custom_instructions", instructions)
        if (files.isNotEmpty()) body.put("attachments", JSONArray(files.map { it.attachment() }))
    }

    companion object {
        internal fun decode(data: String): List<ChatProject> {
            val values = JSONArray(data)
            return List(values.length()) { index ->
                val row = values.getJSONObject(index)
                ChatProject(row.getString("id"), row.getString("name"), row.getString("instructions"),
                    row.objects("files").map { ProjectText(it.getString("name"), it.getString("text")) })
            }
        }
    }
}

/** Local to a signed-in user and tenant. Never save a file URI or a partial read. */
internal class ProjectBook {
    private var store: AuthVault? = null
    var projects by mutableStateOf(emptyList<ChatProject>())
        private set
    var ready by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)
        private set
    var saving by mutableStateOf(false)
        private set

    fun unavailable(message: String) { error = message }

    suspend fun load(vault: AuthVault?) {
        store = vault
        try {
            projects = withContext(Dispatchers.IO) { vault?.read()?.let(ChatProject::decode).orEmpty() }
            ready = true
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            error = "プロジェクトを読み込めませんでした。"
        }
    }

    suspend fun save(project: ChatProject, remove: Boolean = false): Boolean {
        if (!ready || saving || project.name.isBlank()) return false
        val rest = projects.filterNot { it.id == project.id }
        val next = if (remove) rest else listOf(project) + rest
        saving = true
        error = null
        return try {
            withContext(Dispatchers.IO) {
                val data = JSONArray(next.map { it.json() }).toString()
                require(data.encodeToByteArray().size <= 4 * 1024 * 1024)
                store?.write(data)
            }
            projects = next
            true
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            error = "保存できませんでした。全プロジェクトの合計を4 MB以内にしてください。"
            false
        } finally {
            saving = false
        }
    }
}
