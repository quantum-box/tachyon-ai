package com.quantumbox.tachyonai

import android.content.Context
import androidx.compose.runtime.*
import org.json.JSONArray
import org.json.JSONObject

/**
 * Which models of the computers are offered, and which of them come first.
 * The iOS app has the same rules in `PiRemoteModelShelf.swift`.
 */
internal data class ModelChoices(
    /** What a provider adds later is hidden too. */
    val hiddenProviders: Set<String> = emptySet(),
    /** Single models that differ from their provider, by [key]. */
    val exceptions: Map<String, Boolean> = emptyMap(),
    val pinnedProviders: List<String> = emptyList(),
    val pinnedModels: List<String> = emptyList(),
    /** What the computers offered last, so that it can be listed without a connection. */
    val seen: List<MacModel> = emptyList(),
) {
    /** [provider] is null for the pinned models. */
    data class Group(val provider: String?, val models: List<MacModel>)

    fun shows(provider: String) = provider !in hiddenProviders
    fun shows(model: MacModel) = exceptions[key(model)] ?: shows(model.provider)
    fun pinned(provider: String) = provider in pinnedProviders
    fun pinned(model: MacModel) = key(model) in pinnedModels

    /** Also decides for every model of the provider. */
    fun show(provider: String, shown: Boolean): ModelChoices {
        val own = provider + "\n"
        return copy(
            hiddenProviders = if (shown) hiddenProviders - provider else hiddenProviders + provider,
            exceptions = exceptions.filterKeys { !it.startsWith(own) },
            pinnedProviders = if (shown) pinnedProviders else pinnedProviders - provider,
            pinnedModels = if (shown) pinnedModels else pinnedModels.filterNot { it.startsWith(own) })
    }

    fun show(model: MacModel, shown: Boolean): ModelChoices {
        val key = key(model)
        return copy(exceptions = if (shown == shows(model.provider)) exceptions - key else exceptions + (key to shown),
            pinnedModels = if (shown) pinnedModels else pinnedModels - key)
    }

    fun pin(provider: String, on: Boolean) =
        copy(pinnedProviders = (pinnedProviders - provider).let { if (on) it + provider else it })

    fun pin(model: MacModel, on: Boolean): ModelChoices {
        val rest = copy(pinnedModels = pinnedModels - key(model))
        return if (on) rest.show(model, true).let { it.copy(pinnedModels = it.pinnedModels + key(model)) } else rest
    }

    /** A list replaces what was known of the providers in it. */
    fun see(models: List<MacModel>): ModelChoices {
        val providers = models.map { it.provider }.toSet()
        return copy(seen = seen.filter { it.provider !in providers } + models)
    }

    /**
     * Pinned models, then the providers: pinned ones first, the others by name.
     * The model in use is always there, so that the list never lacks its mark.
     */
    fun groups(models: List<MacModel>, current: MacModel?): List<Group> {
        val first = pinnedModels.mapNotNull { key -> models.firstOrNull { key(it) == key } }
        val providers = models.filter { !pinned(it) && (shows(it) || current?.matches(it) == true) }.groupBy { it.provider }
        val names = pinnedProviders.filter { it in providers } + providers.keys.filterNot(::pinned).sorted()
        return listOfNotNull(first.takeIf { it.isNotEmpty() }?.let { Group(null, it) }) +
            names.map { Group(it, providers.getValue(it)) }
    }

    fun hiddenCount(models: List<MacModel>) = models.count { !shows(it) }

    fun write() = JSONObject().put("hidden_providers", JSONArray(hiddenProviders.toList()))
        .put("exceptions", JSONObject(exceptions)).put("pinned_providers", JSONArray(pinnedProviders))
        .put("pinned_models", JSONArray(pinnedModels))
        .put("seen", JSONArray(seen.map { JSONObject().put("provider", it.provider).put("id", it.id).put("name", it.name) }))
        .toString()

    companion object {
        fun key(model: MacModel) = model.provider + "\n" + model.id

        /** The models that have every word of the search in their name, ID or provider. */
        fun found(models: List<MacModel>, search: String): List<MacModel> {
            val words = search.split(Regex("\\s+")).filter { it.isNotEmpty() }
            return models.filter { model ->
                val agent = WorkAgent.of(model.provider)
                val text = listOf(model.name, model.id, model.provider, agent?.label.orEmpty(),
                    if (agent == WorkAgent.Antigravity) "agy" else "").joinToString("\n")
                words.all { text.contains(it, ignoreCase = true) }
            }
        }

        /** Shows everything if what was kept cannot be read. */
        fun read(text: String?): ModelChoices = try {
            val data = JSONObject(text ?: "{}")
            fun words(name: String) = data.optJSONArray(name)?.let { list -> List(list.length(), list::getString) }.orEmpty()
            val exceptions = data.optJSONObject("exceptions")
            ModelChoices(words("hidden_providers").toSet(),
                exceptions?.keys()?.asSequence()?.associateWith(exceptions::getBoolean).orEmpty(),
                words("pinned_providers"), words("pinned_models"), data.objects("seen").map(MacModel::from))
        } catch (_: org.json.JSONException) {
            ModelChoices()
        }
    }
}

/** Keeps the choices on this device, for all computers. */
internal class ModelShelf(private val read: () -> String?, private val write: (String) -> Unit) {
    private var kept by mutableStateOf(ModelChoices.read(read()))
    var choices: ModelChoices
        get() = kept
        set(value) {
            if (value == kept) return
            kept = value
            write(value.write())
        }

    companion object {
        fun of(context: Context): ModelShelf {
            val preferences = context.getSharedPreferences("model-shelf", Context.MODE_PRIVATE)
            return ModelShelf({ preferences.getString("choices", null) }, { preferences.edit().putString("choices", it).apply() })
        }
    }
}
