package com.quantumbox.tachyonai

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class WorkChoicesTest {
    private val sonnet = MacModel("sonnet", "anthropic", "Sonnet")
    private val gpt = MacModel("gpt-6", "codex", "GPT-6")
    private fun list(vararg models: MacModel) = FolderModels(models.map {
        JSONObject().put("provider", it.provider).put("id", it.id).put("name", it.name)
    }, null)

    @Test fun theNextSessionStartsWithWhatWasChosen() {
        var text: String? = null
        val store = WorkChoiceStore({ text }, { text = it })
        store.choices = store.choices.choose(sonnet).choose(gpt).choose("first", MacMode.Confirm).choose("first", "/src")
        val next = WorkChoiceStore({ text }).choices
        assertEquals(store.choices, next)
        assertEquals(Place.Mac("first"), next.place)
        assertEquals("/src", next.folder("first"))
        assertEquals(WorkAgent.Codex, next.agent)
        assertEquals(gpt, next.model(WorkAgent.Codex, null))
        assertEquals("each agent keeps its own", sonnet, next.model(WorkAgent.Pi, null))
    }

    @Test fun aModelThatTheFolderLacksIsNotUsed() {
        val choices = WorkChoices().choose(sonnet)
        assertNull(choices.model(WorkAgent.Pi, list(gpt)))
        assertEquals("Sonnet 5", choices.model(WorkAgent.Pi, list(sonnet.copy(name = "Sonnet 5")))?.name)
    }

    @Test fun aModeStaysWithItsComputer() {
        val choices = WorkChoices().choose("first", MacMode.Auto)
        assertEquals(MacMode.Auto, choices.mode("first"))
        assertEquals(MacMode.AiReview, choices.mode("second"))
    }

    @Test fun theCloudKeepsItsRepository() {
        val repo = CloudRepo("https://github.com/sample/project", "next", false)
        val choices = WorkChoices.read(WorkChoices().choose(repo).write())
        assertEquals(Place.Cloud, choices.place)
        assertEquals(repo, choices.repo)
        assertEquals(WorkChoices(), WorkChoices.read("not JSON"))
    }
}
