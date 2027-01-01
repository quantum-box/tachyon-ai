package com.quantumbox.tachyonai

import androidx.compose.runtime.*
import kotlinx.coroutines.CoroutineScope

/** Only unsent text survives a tab switch. No peer, prompt, transcript or access grant is retained. */
internal class WorkDrafts {
    data class Mac(val drafts: Map<String, String>, val folder: String?)
    val computers = mutableMapOf<String, Mac>()
    var cloud by mutableStateOf("")
    val followUps = mutableStateMapOf<String, String>()
}

internal sealed interface Place {
    data object Cloud : Place
    data class Mac(val id: String) : Place
}

/** One directory lookup and a separate controller per paired computer. Never key sessions by their title. */
internal class Workspace(
    private val registry: Macs,
    private val scope: CoroutineScope,
    private val drafts: WorkDrafts,
    private val expire: () -> Unit,
) {
    val directory = MacController(registry, scope, expire)
    val computers = mutableStateMapOf<String, MacController>()
    var filter by mutableStateOf<Place?>(null)
    var management by mutableStateOf(false)
    var selected by mutableStateOf<MacController?>(null)
    var search by mutableStateOf("")
    var cloudKey by mutableStateOf<String?>(null)
    var newCloud by mutableStateOf(false)
    var archive by mutableStateOf(false)
    /** The session to delete once the person agreed, and why an action on a session failed. */
    var deleting by mutableStateOf<Deletion?>(null)
    var failure by mutableStateOf<String?>(null)

    class Deletion(val title: String, val run: () -> Unit)

    fun reconcile() {
        val hosts = directory.hosts ?: return
        val paired = hosts.filter { directory.enabled && it.paired }.associateBy { it.id }
        drafts.computers.keys.retainAll(paired.keys)
        for (id in computers.keys.toList()) {
            if (id !in paired) {
                val mac = computers.remove(id) ?: continue
                if (mac == selected) selected = null
                mac.close()
            }
        }
        val current = filter
        if (current is Place.Mac && current.id !in paired) filter = null
        for ((id, host) in paired) {
            val mac = computers.getOrPut(id) {
                MacController(registry, scope, expire).also { controller ->
                    drafts.computers.remove(id)?.let { draft ->
                        controller.drafts.putAll(draft.drafts)
                        controller.draftFolder = draft.folder
                    }
                }
            }
            if (mac.online) mac.active = host else mac.connect(host)
        }
    }

    fun refresh() {
        directory.refresh()
        computers.values.forEach { mac ->
            if (mac.online) mac.refreshSessions() else mac.active?.let(mac::connect)
        }
    }

    fun close() {
        for ((id, mac) in computers) {
            val text = mac.drafts.filterValues { it.isNotBlank() }
            if (text.isNotEmpty()) drafts.computers[id] = WorkDrafts.Mac(text, mac.draftFolder)
            mac.close()
        }
        computers.clear()
        directory.close()
        selected = null
        filter = null
        search = ""
        newCloud = false
        archive = false
        deleting = null
        failure = null
        cloudKey = null
    }
}
