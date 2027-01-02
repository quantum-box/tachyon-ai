package com.quantumbox.tachyonai

import androidx.compose.runtime.*
import kotlinx.coroutines.CoroutineScope

/** Only unsent text survives a tab switch. No peer, prompt, transcript or access grant is retained. */
internal class WorkDrafts {
    data class Mac(val drafts: Map<String, String>, val folder: String?)
    val computers = mutableMapOf<String, Mac>()
    /** Messages to the work of a Bot that were not answered. A retry after leaving is still the same message. */
    val attempts = mutableMapOf<String, WorkMessage>()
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
    private val store: WorkChoiceStore = WorkChoiceStore(),
    private val expire: () -> Unit,
) {
    val directory = MacController(registry, scope, expire = expire)
    val computers = mutableStateMapOf<String, MacController>()
    var filter by mutableStateOf<Place?>(null)
    var management by mutableStateOf(false)
    var selected by mutableStateOf<MacController?>(null)
    var search by mutableStateOf("")
    var cloudKey by mutableStateOf<String?>(null)
    var newCloud by mutableStateOf(false)
    var archive by mutableStateOf(false)
    var allowed by mutableStateOf(false)
    var usage by mutableStateOf(false)
    /** The session to delete once the person agreed, and why an action on a session failed. */
    var deleting by mutableStateOf<Deletion?>(null)
    var failure by mutableStateOf<String?>(null)

    class Deletion(val title: String, val run: () -> Unit)

    /** Chosen for the next cloud session. */
    var cloudRepo by mutableStateOf(store.choices.repo)

    /** What the next session starts with. */
    var choices by store::choices

    /** Opens the chat before its first message. Text typed for another computer comes along. */
    fun begin(place: Place, folder: String? = null, repo: CloudRepo? = null) {
        val from = selected?.takeIf { it.creating }
        val text = if (newCloud) drafts.cloud else from?.drafts?.get(NEW_DRAFT).orEmpty()
        val target = (place as? Place.Mac)?.let { computers[it.id] ?: return }
        if (from != null && from != target) {
            from.drafts.remove(NEW_DRAFT)
            from.models = null
            from.creating = false
        }
        if (target != null) {
            if (newCloud) drafts.cloud = ""
            newCloud = false
            if (folder != null) target.draftFolder = folder
            if (text.isNotBlank()) target.drafts[NEW_DRAFT] = text
            selected = target
            target.creating = true
        } else {
            selected = null
            if (repo != null) cloudRepo = repo
            if (text.isNotBlank()) drafts.cloud = text
            newCloud = true
        }
    }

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
                MacController(registry, scope, drafts.attempts, expire).also { controller ->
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
        allowed = false
        usage = false
        deleting = null
        failure = null
        cloudKey = null
    }
}
