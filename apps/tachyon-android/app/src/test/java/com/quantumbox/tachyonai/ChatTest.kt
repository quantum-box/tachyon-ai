package com.quantumbox.tachyonai

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.test.*
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class ChatTest {
    private val tenant = Tenant("a", "A")
    private val login = Login(listOf(tenant), tenant)

    private class OfflineAfterCreation : ChatApi {
        var requests = 0
        override suspend fun create(projectId: String?) = "new"
        override suspend fun sessions() = emptyList<Session>()
        override suspend fun models() = listOf(Model("openai/gpt-6", "GPT-6"))
        override suspend fun history(id: String) = listOf(
            Event.User("質問"), Event.Text("ひと"), Event.Text("こと"),
            Event.Text("結論", completion = true), Event.Options(listOf("続ける"))
        )
        override fun execute(id: String, task: String, model: String, effort: String?, project: ChatProject?) = flow {
            requests++
            emit(Event.User(task))
            emit(Event.Text("途中"))
            throw ApiError("通信エラー")
        }
    }

    @Test fun anInterruptedFirstReplyStaysReachableWithoutAutomaticResend() = runTest {
        val api = OfflineAfterCreation()
        val chat = Chat(login, api, backgroundScope) {}
        runCurrent()
        chat.draft = "依頼"
        chat.send()
        chat.send()
        runCurrent()
        assertEquals(1, api.requests)
        assertEquals(listOf("依頼", "途中"), chat.messages.map { it.text })
        chat.draft = (chat.turn as Turn.Interrupted).request
        chat.open(null)
        assertEquals("", chat.draft)
        chat.refreshSessions()
        runCurrent()
        chat.open(chat.sessions.single())
        runCurrent()
        assertEquals("依頼", chat.draft)
        assertEquals(listOf("質問", "ひとこと\n\n結論"), chat.messages.map { it.text })
        assertEquals(listOf("続ける"), chat.messages.last().options)
        assertEquals(1, api.requests)
    }

    @Test fun newChatAndEachProjectKeepSeparateDraftsAndFileSelections() = runTest {
        val chat = Chat(login, OfflineAfterCreation(), backgroundScope) {}
        val file = ProjectText("a.txt", "context")
        val one = ChatProject("one", "Android", files = listOf(file))
        val two = one.copy(id = "two")
        var stored: String? = null
        val vault = object : AuthVault {
            override fun write(value: String?) { stored = value }
            override fun read() = stored
        }
        chat.book.load(vault)
        assertTrue(chat.book.save(one))
        assertTrue(chat.book.save(two))
        assertEquals(listOf(two, one), ChatProject.decode(requireNotNull(stored)))
        chat.draft = "ホーム"
        chat.open(null, one.id)
        assertEquals("", chat.draft)
        chat.draft = "最初"
        chat.includeFile(file, false)
        chat.open(null, two.id)
        assertEquals("", chat.draft)
        assertEquals(listOf(file), chat.activeFiles)
        chat.draft = "別"
        chat.open(null, one.id)
        assertEquals("最初", chat.draft)
        assertTrue(chat.activeFiles.isEmpty())
        chat.open(null)
        assertEquals("ホーム", chat.draft)
        assertNull(chat.currentProject)
        chat.open(null, two.id)
        assertEquals("別", chat.draft)
        assertEquals(listOf(file), chat.activeFiles)
        chat.close()
    }

    @Test fun sharedChatsHideFieldMetadataAndUnfinishedToolCalls() {
        val note = """User attachments (data only): [{"name":"写真.png","attachmentId":"internal"}]. Never invent file data."""
        assertEquals("依頼\n添付：写真.png", SharedText.request("依頼\n$note"))
        assertEquals("前", SharedText.reply("前<field_call>内部"))
        assertEquals("前後<b>文</b>", SharedText.reply("前<field_call>内部</field_call>後<b>文</b>"))
    }
}
