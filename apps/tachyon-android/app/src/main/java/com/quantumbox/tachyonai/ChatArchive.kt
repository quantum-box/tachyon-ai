package com.quantumbox.tachyonai

import androidx.compose.runtime.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray

/** Only session IDs are stored. Titles and message bodies still come from the signed-in API. */
internal class ChatArchive {
    private var store: AuthVault? = null
    var ids by mutableStateOf(emptySet<String>())
        private set
    var ready by mutableStateOf(false)
        private set
    var saving by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)
        private set

    fun unavailable() {
        ready = false
        error = "この端末のアーカイブを読み込めませんでした。"
    }

    suspend fun load(vault: AuthVault?) {
        store = vault
        try {
            ids = withContext(Dispatchers.IO) {
                val data = vault?.read()?.let(::JSONArray) ?: JSONArray()
                buildSet { for (i in 0 until data.length()) add(data.getString(i)) }
            }
            ready = true
            error = null
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            unavailable()
        }
    }

    suspend fun set(id: String, archived: Boolean): Boolean {
        if (!ready || saving || (id in ids) == archived) return false
        val next = if (archived) ids + id else ids - id
        saving = true
        return try {
            withContext(Dispatchers.IO) { store?.write(JSONArray(next).toString()) }
            ids = next
            error = null
            true
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            error = "アーカイブの変更を保存できませんでした。もう一度お試しください。"
            false
        } finally {
            saving = false
        }
    }
}
