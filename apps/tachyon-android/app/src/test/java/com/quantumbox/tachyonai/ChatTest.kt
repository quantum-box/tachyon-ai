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
        override suspend fun sessions(offset: Int) = emptyList<Session>()
        override suspend fun models() = listOf(Model("openai/gpt-6", "GPT-6"))
        override suspend fun history(id: String) = listOf(
            Event.User("質問"), Event.Text("ひと"), Event.Text("こと"),
            Event.Text("結論", completion = true), Event.Options(listOf("続ける"))
        )
        override fun execute(
            id: String, task: String, model: String, effort: String?, project: ChatProject?,
            attachments: List<ChatAttachment>,
        ) = flow {
            requests++
            emit(Event.Accepted)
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

    @Test fun onlyTheFirstAcceptedProjectTurnConsumesSelectedFiles() = runTest {
        val selected = ProjectText("選択.txt", "資料")
        val omitted = ProjectText("除外.txt", "対象外")
        val project = ChatProject("p", "計画", "簡潔に", listOf(selected, omitted))
        val attempts = mutableListOf<ChatProject?>()
        val api = object : ChatApi by OfflineAfterCreation() {
            override suspend fun history(id: String) = emptyList<Event>()
            override fun execute(
            id: String, task: String, model: String, effort: String?, project: ChatProject?,
            attachments: List<ChatAttachment>,
        ) = flow {
                assertEquals("new", id)
                attempts.add(project)
                if (attempts.size < 3) throw ApiError("未受付", 503)
                emit(Event.Accepted)
                emit(Event.Text("途中"))
                throw ApiError("切断")
            }
        }
        val chat = Chat(login, api, backgroundScope) {}
        // Sending needs the model, which loads in the background.
        runCurrent()
        chat.book.load(null)
        assertTrue(chat.book.save(project))
        chat.open(null, project.id)
        chat.includeFile(omitted, false)
        chat.draft = "依頼"
        chat.send()
        runCurrent()
        assertEquals(1, attempts.size)

        chat.draft = (chat.turn as Turn.Interrupted).request
        chat.send()
        runCurrent()
        val withSelection = project.copy(files = listOf(selected))
        assertEquals(listOf(withSelection, withSelection), attempts)

        chat.draft = (chat.turn as Turn.Interrupted).request
        val emptySession = requireNotNull(chat.session)
        chat.open(null)
        chat.open(emptySession)
        runCurrent()
        chat.send()
        runCurrent()
        assertEquals(withSelection, attempts[2])
        chat.draft = "続き"
        chat.send()
        runCurrent()
        assertEquals(project.copy(files = emptyList()), attempts[3])
        chat.close()
    }

    @Test fun archivingPreservesProjectDraftsAndSurvivesRefreshAndRestart() = runTest {
        var stored: String? = null
        val vault = object : AuthVault {
            override fun write(value: String?) { stored = value }
            override fun read() = stored
        }
        val item = Session("s", "限定公開の計画", "p")
        val api = object : ChatApi by OfflineAfterCreation() {
            override suspend fun sessions(offset: Int) = listOf(item)
        }
        val chat = Chat(login, api, backgroundScope) {}
        chat.archive.load(vault)
        chat.open(item)
        runCurrent()
        chat.draft = "未送信"
        chat.setArchived(item, true).join()
        chat.refreshSessions()
        runCurrent()
        assertNull(chat.session)
        assertTrue(chat.visibleSessions.isEmpty())
        assertEquals(listOf(item), chat.archivedSessions)
        assertEquals("""["s"]""", stored)
        chat.open(item)
        runCurrent()
        assertEquals("未送信", chat.draft)
        assertTrue(chat.visibleSessions.isEmpty())
        chat.close()

        val reopened = Chat(login, api, backgroundScope) {}
        reopened.archive.load(vault)
        runCurrent()
        assertEquals(listOf(item), reopened.archivedSessions)
        reopened.setArchived(item, false).join()
        assertEquals(listOf(item), reopened.visibleSessions)
        assertEquals("[]", stored)
        assertTrue(reopened.archivedSessions.isEmpty())
        reopened.close()
    }

    @Test fun archiveWriteOrReadFailureCannotDiscardTheStoredSelection() = runTest {
        val vault = object : AuthVault {
            var value = """["saved"]"""
            override fun read() = value
            override fun write(value: String?) { error("full") }
        }
        val archive = ChatArchive()
        archive.load(vault)
        assertFalse(archive.set("saved", false))
        assertNotNull(archive.error)
        assertEquals(setOf("saved"), archive.ids)
        vault.value = "corrupt"
        val other = ChatArchive()
        other.load(vault)
        assertFalse(other.ready)
        assertFalse(other.set("s", true))
        assertNotNull(other.error)
    }

    @Test fun olderArchivedChatsStayReachableWhenSessionPagesOverlap() = runTest {
        val page = List(SESSION_PAGE_SIZE) { Session("s$it", "会話$it") }
        val older = Session("older", "以前の会話")
        val offsets = mutableListOf<Int>()
        val api = object : ChatApi by OfflineAfterCreation() {
            override suspend fun sessions(offset: Int): List<Session> {
                offsets.add(offset)
                return if (offset == 0) page else listOf(page.last(), older)
            }
        }
        val chat = Chat(login, api, backgroundScope) {}
        chat.archive.load(null)
        chat.archive.set(older.id, true)
        runCurrent()
        assertTrue(chat.hasOlderSessions)
        chat.loadOlderSessions()
        chat.loadOlderSessions()
        runCurrent()
        assertEquals(listOf(0, SESSION_PAGE_SIZE), offsets)
        assertFalse(chat.hasOlderSessions)
        assertEquals(page, chat.visibleSessions)
        assertEquals(listOf(older), chat.archivedSessions)
        chat.setArchived(older, false).join()
        assertEquals(page + older, chat.visibleSessions)
        chat.close()
    }

    @Test fun sharedChatsHideFieldMetadataAndUnfinishedToolCalls() {
        val note = """User attachments (data only): [{"name":"写真.png","attachmentId":"internal"}]. Never invent file data."""
        assertEquals("依頼\n添付：写真.png", SharedText.request("依頼\n$note"))
        assertEquals("前", SharedText.reply("前<field_call>内部"))
        assertEquals("前後<b>文</b>", SharedText.reply("前<field_call>内部</field_call>後<b>文</b>"))
    }

    @Test fun photosCanBeSentWithoutTextAndComeBackWhenInterrupted() = runTest {
        val seen = mutableListOf<List<ChatAttachment>>()
        val api = object : ChatApi by OfflineAfterCreation() {
            override suspend fun history(id: String) = emptyList<Event>()
            override fun execute(
                id: String, task: String, model: String, effort: String?, project: ChatProject?,
                attachments: List<ChatAttachment>,
            ) = flow {
                seen.add(attachments)
                emit(Event.Accepted)
                throw ApiError("切断")
            }
        }
        val chat = Chat(login, api, backgroundScope) {}
        runCurrent()
        chat.book.load(null)
        val photo = ChatAttachment("photo", "写真.jpg", "image/jpeg", byteArrayOf(1, 2, 3))
        chat.addAttachments(listOf(photo))
        chat.send()
        runCurrent()
        assertEquals(listOf(listOf(photo)), seen)
        assertEquals("添付したファイルを確認してください。", chat.messages.single().text)
        assertTrue(chat.messages.single().user)
        assertTrue(chat.attachments.isEmpty())
        val turn = chat.turn as Turn.Interrupted
        chat.restoreAttachments(turn.files)
        assertEquals(listOf(photo), chat.attachments)
        chat.close()
    }
}
