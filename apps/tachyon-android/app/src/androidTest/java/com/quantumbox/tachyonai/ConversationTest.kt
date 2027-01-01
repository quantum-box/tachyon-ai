package com.quantumbox.tachyonai

import androidx.compose.ui.test.*
import androidx.compose.ui.semantics.SemanticsActions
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
        ui.onNodeWithContentDescription("チャット一覧").performClick()
        ui.onNodeWithText("京都", substring = true).performClick()
        ui.onNodeWithText("哲学の道", substring = true).assertIsDisplayed()
        ui.onNodeWithContentDescription("新規チャット").performClick()
        ui.onNode(hasSetTextAction() and hasText("お礼メール", substring = true)).assertIsDisplayed()
    }

    @Test fun archiveHidesTheRowUntilRestoredWithoutDeletingItsMessages() {
        enter()
        ui.onNodeWithContentDescription("チャット一覧").performClick()
        ui.onNodeWithContentDescription("アーカイブ").performClick()
        ui.waitUntil(5_000) { ui.onAllNodesWithText("アーカイブ済み").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("京都", substring = true).assertDoesNotExist()
        ui.onNodeWithText("アーカイブ済み").performClick()
        ui.onNodeWithText("京都", substring = true).assertIsDisplayed()
        ui.onNodeWithContentDescription("履歴に戻す").performClick()
        ui.waitUntil(5_000) { ui.onAllNodesWithText("京都", substring = true).fetchSemanticsNodes().isEmpty() }
        ui.onNodeWithContentDescription("チャット一覧に戻る").performClick()
        ui.onNodeWithText("京都", substring = true).performClick()
        ui.onNodeWithText("哲学の道", substring = true).assertIsDisplayed()
    }

    @Test fun projectDraftSurvivesGoingHomeAndSwitchingTabs() {
        enter()
        ui.onNode(hasContentDescription("Chat") and isSelectable()).assertIsSelected()
        ui.onNodeWithContentDescription("モデルを選択").assertDoesNotExist()
        ui.onNodeWithContentDescription("チャット一覧").performClick()
        ui.onNodeWithContentDescription("プロジェクトを作成").performClick()
        ui.onNodeWithText("プロジェクト名").performTextInput("Android")
        ui.onNodeWithText("共通の指示").performTextInput("日本語で")
        ui.onNodeWithText("作成").performScrollTo().performSemanticsAction(SemanticsActions.OnClick)
        ui.waitUntil(5_000) { ui.onAllNodesWithContentDescription("プロジェクト設定").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("メッセージを入力").performTextInput("残したい質問")
        ui.onNodeWithContentDescription("モデルを選択").assertIsDisplayed()
        ui.onNodeWithContentDescription("新規チャット").performClick()
        ui.waitUntil(5_000) { ui.onAllNodes(hasContentDescription("Bot") and isSelectable()).fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("残したい質問").assertDoesNotExist()
        ui.onNodeWithContentDescription("Bot").performClick()
        ui.onNode(hasContentDescription("Chat") and isSelectable()).performClick()
        ui.onNodeWithContentDescription("チャット一覧").performClick()
        ui.onNodeWithText("Android").performClick()
        ui.onNodeWithText("日本語で").assertIsDisplayed()
        ui.onNode(hasSetTextAction() and hasText("残したい質問")).assertIsDisplayed()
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
        ui.onNodeWithContentDescription("新規チャット").performClick()
        ui.onNodeWithText("何をお手伝いしましょうか？").assertIsDisplayed()
        ui.onNodeWithText("デモを終了").assertIsNotDisplayed()
        ui.onNodeWithContentDescription("チャット一覧").performClick()
        ui.onNodeWithText("デモを終了").performClick()
        ui.onNodeWithText("Tachyon でログイン").assertIsDisplayed()
    }

    private fun back() = ui.activityRule.scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }

    @Test fun backLeadsToTheListThenHome() {
        enter()
        ui.onNodeWithContentDescription("チャット一覧").performClick()
        ui.onNodeWithText("京都", substring = true).performClick()
        ui.onNodeWithText("哲学の道", substring = true).assertIsDisplayed()
        back()
        ui.onNodeWithText("デモを終了").assertIsDisplayed()
        back()
        ui.onNodeWithText("デモを終了").assertIsNotDisplayed()
        ui.onNodeWithText("何をお手伝いしましょうか？").assertIsDisplayed()
    }

    @Test fun listKeepsTheReplyRunningAndAsksBeforeStoppingIt() {
        enter()
        ui.onNodeWithText("アイデアを出す").performClick()
        ui.onNodeWithContentDescription("送信").performClick()
        ui.onNodeWithContentDescription("チャット一覧に戻る").performClick()
        ui.onNodeWithContentDescription("生成を停止").assertExists()
        ui.onNodeWithText("京都", substring = true).performClick()
        ui.onNodeWithText("キャンセル").performClick()
        ui.onNodeWithContentDescription("生成を停止").assertExists()
        ui.onNodeWithText("京都", substring = true).performClick()
        ui.onNodeWithText("停止して移動").performClick()
        ui.onNodeWithText("哲学の道", substring = true).assertIsDisplayed()
    }
}
