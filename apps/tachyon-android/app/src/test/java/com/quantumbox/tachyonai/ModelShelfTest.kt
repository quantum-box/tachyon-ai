package com.quantumbox.tachyonai

import org.junit.Assert.*
import org.junit.Test

class ModelShelfTest {
    private fun model(provider: String, id: String) = MacModel(id, provider, id)
    private val nova = model("amazon-bedrock", "nova")
    private val opus = model("amazon-bedrock", "opus")
    private val sonnet = model("anthropic", "sonnet")
    private val gpt = model("openai", "gpt")
    private val all = listOf(gpt, nova, opus, sonnet)

    private fun names(choices: ModelChoices, models: List<MacModel> = all, current: MacModel? = null) =
        choices.groups(models, current).map { group -> (group.provider ?: "pinned") to group.models.map { it.id } }

    @Test fun everythingIsShownByProviderAtFirst() {
        assertEquals(listOf("amazon-bedrock" to listOf("nova", "opus"), "anthropic" to listOf("sonnet"), "openai" to listOf("gpt")),
            names(ModelChoices()))
    }

    @Test fun aHiddenProviderAlsoHidesWhatItAddsLater() {
        val choices = ModelChoices().show("amazon-bedrock", false)
        assertEquals(listOf("anthropic", "openai"), names(choices, all + model("amazon-bedrock", "new")).map { it.first })
        assertEquals(listOf("opus"), names(choices.show(opus, true)).first().second)
        assertEquals("the switch of the provider decides for all", 4,
            names(choices.show(opus, true).show("amazon-bedrock", true)).sumOf { it.second.size })
        assertTrue("another provider with a longer name", choices.shows("amazon-bedrock-2"))
    }

    @Test fun theModelInUseStaysInTheList() {
        val choices = ModelChoices().show("amazon-bedrock", false)
        assertEquals("amazon-bedrock" to listOf("nova"), names(choices, current = nova).first())
        assertFalse(choices.shows(nova))
    }

    @Test fun pinnedOnesComeFirstAndHidingUnpins() {
        val choices = ModelChoices().pin("openai", true).pin(sonnet, true).pin(opus, true)
        assertEquals(listOf("pinned" to listOf("sonnet", "opus"), "openai" to listOf("gpt"), "amazon-bedrock" to listOf("nova")), names(choices))
        assertEquals(listOf("sonnet"), names(choices.show("amazon-bedrock", false)).first().second)
        assertFalse(choices.show(opus, false).pinned(opus))
        assertFalse(choices.show("openai", false).pinned("openai"))
        assertTrue("a pin shows it", ModelChoices().show("amazon-bedrock", false).pin(opus, true).shows(opus))
    }

    @Test fun aSearchFindsByEveryWordInNameIdOrProvider() {
        val agy = MacModel("gemini-high", "antigravity", "Gemini Pro (High)")
        fun found(text: String) = ModelChoices.found(all + agy, text).map { it.id }
        assertEquals(5, found("  ").size)
        assertEquals(listOf("opus"), found("BEDROCK op"))
        assertEquals(listOf("gemini-high"), found("pro gemini"))
        assertEquals(listOf("gemini-high"), found("agy"))
        assertTrue(found("nova gpt").isEmpty())
        assertTrue("pi-rs lists it too", WorkAgent.offers(WorkAgent.Pi, agy))
        assertFalse(WorkAgent.offers(WorkAgent.Codex, agy))
    }

    @Test fun aListReplacesOnlyItsOwnProviders() {
        val choices = ModelChoices().see(all).see(listOf(opus))
        assertEquals(setOf(opus, sonnet, gpt), choices.seen.toSet())
    }

    @Test fun choicesAreKept() {
        var text: String? = null
        ModelShelf({ text }, { text = it }).apply { choices = choices.see(all).show("amazon-bedrock", false).show(opus, true).pin(gpt, true).pin("anthropic", true) }
        val kept = ModelShelf({ text }, { text = it }).choices
        assertEquals(ModelChoices(setOf("amazon-bedrock"), mapOf("amazon-bedrock\nopus" to true), listOf("anthropic"), listOf("openai\ngpt"), all), kept)
        assertEquals(ModelChoices(), ModelChoices.read("broken"))
    }
}
