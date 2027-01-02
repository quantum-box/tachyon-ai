package com.quantumbox.tachyonai

import android.content.Context
import androidx.compose.runtime.*
import org.json.JSONException
import org.json.JSONObject

/**
 * What was last chosen around the message bar of a new session, so that the next one opens the same way.
 * As on iPhone. The message itself is never kept here.
 */
internal data class WorkChoices(
    val place: Place? = null,
    val agent: WorkAgent = WorkAgent.Pi,
    /** By agent, as changing the agent also changes the models. None is the default of the computer. */
    private val models: Map<WorkAgent, MacModel> = emptyMap(),
    private val folders: Map<String, String> = emptyMap(),
    /** By computer: one that was not set to work on its own never inherits that from another. */
    private val modes: Map<String, MacMode> = emptyMap(),
    /** Its branch is the one chosen for it. */
    val repo: CloudRepo? = null,
) {
    fun folder(mac: String?) = folders[mac]
    fun mode(mac: String?) = modes[mac] ?: MacMode.AiReview

    /**
     * The model kept for an agent. Folders differ in their models, so one that this folder lacks is left out.
     * Without a list yet, it is taken to be there.
     */
    fun model(agent: WorkAgent, known: FolderModels?): MacModel? {
        val model = models[agent] ?: return null
        return if (known == null) model else known.rows.map(MacModel::from).firstOrNull(model::matches)
    }

    fun choose(model: MacModel) = WorkAgent.of(model).let { copy(agent = it, models = models + (it to model)) }
    fun choose(mac: String, mode: MacMode) = copy(modes = modes + (mac to mode))
    fun choose(mac: String, folder: String) = copy(place = Place.Mac(mac), folders = folders + (mac to folder))
    fun choose(repo: CloudRepo) = copy(place = Place.Cloud, repo = repo)

    fun write(): String = JSONObject().put("cloud", place == Place.Cloud).put("mac", (place as? Place.Mac)?.id)
        .put("agent", agent.word)
        .put("models", JSONObject().also { rows ->
            for ((agent, model) in models) rows.put(agent.word,
                JSONObject().put("provider", model.provider).put("id", model.id).put("name", model.name))
        })
        .put("folders", JSONObject(folders)).put("modes", JSONObject(modes.mapValues { it.value.value }))
        .put("repo", repo?.let {
            JSONObject().put("html_url", it.url).put("default_branch", it.branch).put("private", it.privateRepo)
        }).toString()

    companion object {
        /** Starts over if what was kept cannot be read. */
        fun read(text: String?): WorkChoices = try {
            val data = JSONObject(text ?: "{}")
            fun <T : Any> map(name: String, value: (JSONObject, String) -> T?): Map<String, T> {
                val rows = data.optJSONObject(name) ?: return emptyMap()
                return rows.keys().asSequence().mapNotNull { key -> value(rows, key)?.let { key to it } }.toMap()
            }
            WorkChoices(
                if (data.optBoolean("cloud")) Place.Cloud else data.stringOrNull("mac")?.let(Place::Mac),
                WorkAgent.of(data.stringOrNull("agent")) ?: WorkAgent.Pi,
                map("models") { rows, key -> MacModel.from(rows.getJSONObject(key)) }
                    .mapNotNull { (word, model) -> WorkAgent.of(word)?.let { it to model } }.toMap(),
                map("folders", JSONObject::getString),
                map("modes") { rows, key -> MacMode.entries.find { it.value == rows.getString(key) } },
                data.optJSONObject("repo")?.let(CloudRepo::read))
        } catch (_: JSONException) {
            WorkChoices()
        }
    }
}

/** Keeps the choices on this device, apart for each company. */
internal class WorkChoiceStore(read: () -> String? = { null }, private val write: (String) -> Unit = {}) {
    private var kept by mutableStateOf(WorkChoices.read(read()))
    var choices: WorkChoices
        get() = kept
        set(value) {
            if (value == kept) return
            kept = value
            write(value.write())
        }

    companion object {
        private fun preferences(context: Context) = context.getSharedPreferences("workspace-choices", Context.MODE_PRIVATE)

        fun of(context: Context, tenant: String): WorkChoiceStore {
            val preferences = preferences(context)
            return WorkChoiceStore({ preferences.getString(tenant, null) }, { preferences.edit().putString(tenant, it).apply() })
        }

        /** The next person on this device starts over. */
        fun forget(context: Context) = preferences(context).edit().clear().apply()
    }
}
