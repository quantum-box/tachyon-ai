package com.quantumbox.tachyonai

import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ConversationTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

    private fun enter() {
        ui.waitUntil(5_000) { ui.onAllNodesWithText("オフラインデモを試す").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("オフラインデモを試す").performClick()
    }

    @Test fun draftSurvivesRotationAndHistoryNavigation() {
        enter()
        ui.onNodeWithText("メールを書く").performClick()
        ui.activityRule.scenario.recreate()
        ui.onNode(hasSetTextAction() and hasText("お礼メール", substring = true)).assertIsDisplayed()
        ui.onNodeWithContentDescription("チャット履歴").performClick()
        ui.onNodeWithText("京都", substring = true).performClick()
        ui.onNodeWithText("哲学の道", substring = true).assertIsDisplayed()
        ui.onNodeWithContentDescription("新規チャット").performClick()
        ui.onNode(hasSetTextAction() and hasText("お礼メール", substring = true)).assertIsDisplayed()
    }

    @Test fun stopAndRestoreThenSend() {
        enter()
        ui.onNodeWithText("アイデアを出す").performClick()
        ui.onNodeWithContentDescription("送信").performClick()
        ui.onNodeWithContentDescription("生成を停止").performClick()
        ui.onNodeWithText("入力欄に戻す").performClick()
        ui.onNode(hasSetTextAction() and hasText("アイデア", substring = true)).assertIsDisplayed()
        ui.onNodeWithContentDescription("送信").performClick()
        ui.waitUntil(10_000) { ui.onAllNodesWithText("プランです。", substring = true).fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithContentDescription("チャット履歴").performClick()
        ui.onNodeWithText("デモを終了").performClick()
        ui.onNodeWithText("Tachyon でログイン").assertIsDisplayed()
    }
}
