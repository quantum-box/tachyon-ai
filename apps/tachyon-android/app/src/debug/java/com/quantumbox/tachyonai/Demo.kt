package com.quantumbox.tachyonai

import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.flow

internal val demoFactory: (() -> ChatApi)? = ::Demo

private class Demo : ChatApi {
    private val conversations = mutableMapOf(
        "0" to mutableListOf<Event>(
            Event.User("週末の京都で、朝の散歩におすすめの場所は？"),
            Event.Text("早朝の哲学の道はいかがですか。銀閣寺の近くから南に向かい、疏水沿いをゆっくり歩けます。"),
        )
    )

    private val projects = mutableMapOf<String, String?>()
    override suspend fun sessions(offset: Int) = conversations.mapNotNull { (id, events) ->
        val first = events.firstOrNull() as? Event.User ?: return@mapNotNull null
        Session(id, first.text.take(28), projects[id])
    }.reversed().drop(offset).take(SESSION_PAGE_SIZE)

    override suspend fun models() = listOf(Model("demo", "デモ"))
    override suspend fun create(projectId: String?) = conversations.size.toString().also {
        conversations[it] = mutableListOf()
        projects[it] = projectId
    }
    override suspend fun history(id: String) = conversations.getValue(id).toList()

    override fun execute(
        id: String, task: String, model: String, effort: String?, project: ChatProject?,
        attachments: List<ChatAttachment>,
    ) = flow {
        val events = conversations.getValue(id)
        events.add(Event.User(task))
        emit(Event.Accepted)
        val reply = when {
            "アイデア" in task -> """
                ## 近所のパン屋を巡る
                週末の朝に、**「焼きたて」**を目当てに歩いてみませんか。

                1. 気になる店を `3軒` まで選ぶ
                2. 開店の時間に合わせて出かける
                   - 保冷剤があると安心です

                | 時間 | すること |
                |---|---|
                | 8:00 | 1軒目でパンを買う |
                | 9:00 | 公園でコーヒーと一緒に楽しむ |
                """.trimIndent()
            "メール" in task -> "件名：打ち合わせのお礼\n\n本日はお時間をいただき、ありがとうございました。お話しした内容をまとめて、明日中にお送りします。"
            else -> "これはデモ用の返答です。入力した文章はこの端末から送信されません。実際に AI と話すには、メニューからデモを終了してログインしてください。"
        }
        for (piece in reply.chunked(3)) {
            delay(110)
            val event = Event.Text(piece)
            events.add(event)
            emit(event)
        }
    }
}
