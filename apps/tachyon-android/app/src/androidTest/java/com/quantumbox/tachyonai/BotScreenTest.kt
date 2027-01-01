package com.quantumbox.tachyonai

import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import org.junit.Rule
import org.junit.Test

class BotScreenTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

    @Test fun demoBotAnswersAndRetainsItsOwnDraft() {
        ui.waitUntil(5_000) { ui.onAllNodesWithText("オフラインデモを試す").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("オフラインデモを試す").performClick()
        ui.onNodeWithContentDescription("チャット履歴").performClick()
        ui.onNodeWithText("Bot").performClick()
        ui.onNodeWithText("旅の案内人").performClick()
        ui.waitUntil(5_000) { ui.onAllNodesWithText("1件が進行中").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("開発の仕事").performClick()
        ui.onNodeWithText("PR #12").assertIsDisplayed()
        ui.onNodeWithText("開発の仕事").performClick()
        ui.onNode(hasSetTextAction()).performTextInput("おはよう")
        ui.onNodeWithContentDescription("Bot に送信").performClick()
        ui.waitUntil(5_000) { ui.onAllNodesWithText("実際の Bot", substring = true).fetchSemanticsNodes().isNotEmpty() }
        ui.onNode(hasSetTextAction()).performTextInput("下書き")
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithText("旅の案内人").performClick()
        ui.onNode(hasSetTextAction()).assertTextContains("下書き")
        ui.onNodeWithText("おはよう").assertIsDisplayed()
    }
}
