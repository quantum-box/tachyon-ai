package com.quantumbox.tachyonai

import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class VoiceInputTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

    @Test fun permissionRequestCanRoundTripThroughFragmentActivity() {
        // An undeclared permission exercises the same request code path without
        // prompting the user or recording audio on the test device.
        val result = CountDownLatch(1)
        val launcher = ui.runOnIdle {
            ui.activity.activityResultRegistry.register(
                "voice-permission-test", ActivityResultContracts.RequestPermission()
            ) { granted -> if (!granted) result.countDown() }
        }
        try {
            ui.runOnIdle { launcher.launch("com.quantumbox.tachyonai.TEST_UNDECLARED") }
            assertTrue(result.await(10, TimeUnit.SECONDS))
        } finally {
            ui.runOnIdle { launcher.unregister() }
        }
    }

    @Test fun cancelKeepsDraftAndCompletionInsertsEditableText() {
        ui.waitUntil(5_000) { ui.onAllNodesWithText("オフラインデモを試す").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("オフラインデモを試す").performClick()
        ui.onNodeWithText("メールを書く").performClick()
        ui.onNodeWithContentDescription("音声入力").performClick()
        ui.onNodeWithText("キャンセル").performClick()
        ui.onNode(hasSetTextAction() and hasText("お礼メール", substring = true)).assertIsDisplayed()
        ui.onNodeWithContentDescription("音声入力").performClick()
        ui.onNodeWithText("入力を終了").performClick()
        ui.waitUntil(3_000) {
            ui.onAllNodes(hasSetTextAction() and hasText("明日の予定", substring = true)).fetchSemanticsNodes().isNotEmpty()
        }
        ui.onNode(hasSetTextAction() and hasText("お礼メール", substring = true))
            .assertTextContains("明日の予定", substring = true)
    }
}
