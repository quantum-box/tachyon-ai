package com.quantumbox.tachyonai

import androidx.compose.ui.test.*
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.test.espresso.Espresso
import org.junit.Rule
import org.junit.Test

class MacScreenTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

    private fun openSession() {
        ui.waitUntil(5_000) { ui.onAllNodesWithText("オフラインデモを試す").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("オフラインデモを試す").performClick()
        ui.onNodeWithContentDescription("Workspace").performClick()
        ui.onNodeWithText("接続").assertDoesNotExist()
        ui.onNodeWithText("電池 78%", substring = true).assertDoesNotExist()
        ui.onNodeWithText("MacBook Pro（デモ）").performClick()
        ui.onNodeWithText("電池 78%", substring = true).assertIsDisplayed()
        ui.onNodeWithText("README に起動手順を追加").performClick()
    }

    @Test fun backFromSessionReturnsToWorkspaceAndManagementIsExplicit() {
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithText("すべて").assertIsDisplayed()
        ui.onNodeWithContentDescription("コンピュータを管理").performClick()
        ui.onNodeWithText("接続").assertIsDisplayed().performClick()
        ui.onNodeWithText("すべて").assertIsDisplayed()
    }

    // The IME animates these buttons while their semantic actions are already available.
    private fun chooseControl(label: String) {
        val control = ui.onNodeWithText(label)
        ui.waitUntil(5_000) { ui.onAllNodesWithText(label).fetchSemanticsNodes().size == 1 && control.isDisplayed() }
        control.assertIsEnabled().performSemanticsAction(SemanticsActions.OnClick)
    }

    @Test fun focusedComposerShowsModelAndKeepsAutomaticExecutionBehindConfirmation() {
        openSession()
        ui.onNodeWithText("MacBook Pro（デモ）").assertDoesNotExist()
        ui.onNodeWithText("確認待ち").assertDoesNotExist()
        ui.onNodeWithText("が確認を待っています", substring = true).assertIsDisplayed()
        ui.onNodeWithText("GPT-6").assertDoesNotExist()
        ui.onNodeWithText("AI確認").assertDoesNotExist()
        ui.onNodeWithText("コンピュータに依頼").performTextInput("残す下書き")
        chooseControl("GPT-6")
        chooseControl("Claude Sonnet 5")
        ui.onNodeWithText("Claude Sonnet 5").assertIsDisplayed()
        chooseControl("AI確認")
        chooseControl("全自動")
        chooseControl("キャンセル")
        chooseControl("AI確認")
        chooseControl("全自動")
        chooseControl("全自動に変更")
        ui.onNodeWithText("操作ごとの確認なし", substring = true).assertIsDisplayed()
        chooseControl("承認制に変更")
        chooseControl("承認制")
        chooseControl("AI確認")
        chooseControl("AI確認に変更")
        ui.onNodeWithText("AI確認").assertIsDisplayed()
        ui.onNodeWithText("変更案を作りました。差分をご確認ください。").performTouchInput { click() }
        ui.onNodeWithText("AI確認").assertDoesNotExist()
        ui.onNodeWithText("差分").assertIsDisplayed()
        ui.onNode(hasSetTextAction()).assertTextContains("残す下書き")
    }

    @Test fun consecutiveToolsAreOneLineThatOpensStepByStep() {
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithText("テストの結果を確認").performClick()
        ui.onNodeWithText("1件失敗").assertIsDisplayed()
        ui.onNodeWithText("cargo test --offline").assertDoesNotExist()
        ui.onNodeWithText("1件のコマンドを実行").performClick()
        ui.onNodeWithText("cargo test --offline").assertIsDisplayed()
        ui.onNodeWithText("1件のコマンドを実行").performClick()
        ui.onNodeWithText("rg -n", substring = true).assertDoesNotExist()
        ui.onNodeWithText("4件の操作").performClick()
        ui.onNodeWithText("rg -n", substring = true).assertIsDisplayed().performClick()
        ui.onNodeWithText("approval.rs:42", substring = true).assertExists()
        ui.onNodeWithText("cd /Users/demo/git/pi-rs", substring = true).assertExists()
    }

    @Test fun workOfABotLinksItsPullRequestAndGoesOn() {
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNode(hasStateDescription("Botの依頼、pi-rs")).assertIsDisplayed()
        ui.onNodeWithText("ログイン画面の文言を直す").performClick()
        ui.onNodeWithText("文言を直しました。").assertIsDisplayed()
        ui.onNodeWithText("PR を開く").assertIsDisplayed()
        ui.onNodeWithText("コンピュータに依頼").assertDoesNotExist()
        ui.onNodeWithText("続きの指示を入力").performTextInput("英語の文言も直して")
        ui.onNodeWithContentDescription("続きを送信").performClick()
        ui.onNodeWithText("英語の文言も直して").assertIsDisplayed()
        ui.onNodeWithText("受け付けました", substring = true).assertIsDisplayed()
    }

    @Test fun aProjectFoldsAndStaysFolded() {
        ui.waitUntil(5_000) { ui.onAllNodesWithText("オフラインデモを試す").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("オフラインデモを試す").performClick()
        ui.onNodeWithContentDescription("Workspace").performClick()
        ui.onNodeWithText("README に起動手順を追加").assertIsDisplayed()
        ui.onNodeWithText("tachyon-ai").performClick()
        ui.onNodeWithText("README に起動手順を追加").assertDoesNotExist()
        ui.onNodeWithText("テストの結果を確認").assertIsDisplayed()
        // The question in it still shows.
        ui.onNode(hasStateDescription("非表示、確認待ち")).assertIsDisplayed()
        ui.onNodeWithContentDescription("Chat").performClick()
        ui.onNodeWithContentDescription("Workspace").performClick()
        ui.onNodeWithText("README に起動手順を追加").assertDoesNotExist()
        ui.onNodeWithText("tachyon-ai").performClick()
        ui.onNodeWithText("README に起動手順を追加").assertIsDisplayed()
    }

    @Test fun temporaryFoldersStayClosedUntilTheyAreAskedFor() {
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNode(hasStateDescription("確認待ち、Claude Code")).assertIsDisplayed()
        ui.onNodeWithText("Reply with OK").assertDoesNotExist()
        ui.onNodeWithText("/private/var", substring = true).assertDoesNotExist()
        ui.onNodeWithText("一時フォルダ").performClick()
        ui.onNodeWithText("Reply with OK").assertIsDisplayed()
        ui.onNodeWithText("一時フォルダ").performClick()
        ui.onNodeWithText("Reply with OK").assertDoesNotExist()
    }

    @Test fun worktreesOfARepositoryAreOneProject() {
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithText("ログインのテストを追加").assertIsDisplayed()
        ui.onNodeWithText("login-fix").assertDoesNotExist()
        ui.onAllNodesWithText("tachyon-ai").assertCountEquals(1)
        // Only the session says that it works in a worktree, also once it is open.
        ui.onAllNodes(hasStateDescription("worktree、Codex")).assertCountEquals(1)
        ui.onNodeWithText("ログインのテストを追加").performClick()
        ui.onNodeWithText("tachyon-ai").assertIsDisplayed()
        ui.onNodeWithContentDescription("worktree").assertIsDisplayed()
        ui.onNodeWithText("login-fix").assertDoesNotExist()
    }

    @Test fun aLongPressArchivesRestoresAndDeletesAfterAQuestion() {
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        val title = "テストの結果を確認"
        ui.onNodeWithText("README に起動手順を追加").performTouchInput { longClick() }
        ui.onNodeWithText("アーカイブ").assertIsNotEnabled()
        ui.onNodeWithText("削除").assertIsNotEnabled()
        Espresso.pressBack()
        ui.onNodeWithText("ログイン画面の文言を直す").performTouchInput { longClick() }
        ui.onNodeWithText("アーカイブ").assertIsEnabled()
        ui.onNodeWithText("削除").assertDoesNotExist()
        Espresso.pressBack()
        ui.onNodeWithText(title).performTouchInput { longClick() }
        ui.onNodeWithText("アーカイブ").performClick()
        ui.onNodeWithText(title).assertDoesNotExist()
        ui.onNodeWithContentDescription("アーカイブ済み").performClick()
        ui.onNodeWithText(title).performClick()
        ui.onNodeWithText("デモのテストはすべて成功しました。").assertIsDisplayed()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithContentDescription("$title を一覧に戻す").performClick()
        ui.onNodeWithText("アーカイブした会話はありません").assertIsDisplayed()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithText(title).performTouchInput { longClick() }
        ui.onNodeWithText("削除").performClick()
        ui.onNodeWithText("作業フォルダやコードは消えません", substring = true).assertIsDisplayed()
        ui.onNodeWithText("キャンセル").performClick()
        ui.onNodeWithText(title).performTouchInput { longClick() }
        ui.onNodeWithText("削除").performClick()
        ui.onNodeWithText("削除する").performClick()
        ui.onNodeWithText(title).assertDoesNotExist()
    }

    @Test fun theOpenConversationIsArchivedRestoredAndDeletedFromItsMenu() {
        openSession()
        val title = "テストの結果を確認"
        fun menu() = ui.onNodeWithContentDescription("会話の操作").performClick()
        menu()
        ui.onNodeWithText("アーカイブ").assertIsNotEnabled()
        ui.onNodeWithText("削除").assertIsNotEnabled()
        Espresso.pressBack()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithText(title).performClick()
        menu()
        ui.onNodeWithText("アーカイブ").performClick()
        ui.onNodeWithText("プロジェクト").assertIsDisplayed()
        ui.onNodeWithText(title).assertDoesNotExist()
        ui.onNodeWithContentDescription("アーカイブ済み").performClick()
        ui.onNodeWithText(title).performClick()
        menu()
        ui.onNodeWithText("一覧に戻す").performClick()
        ui.onNodeWithText("デモのテストはすべて成功しました。").assertIsDisplayed()
        menu()
        ui.onNodeWithText("削除").performClick()
        ui.onNodeWithText("キャンセル").performClick()
        ui.onNodeWithText("デモのテストはすべて成功しました。").assertIsDisplayed()
        menu()
        ui.onNodeWithText("削除").performClick()
        ui.onNodeWithText("削除する").performClick()
        ui.onNodeWithText("アーカイブした会話はありません").assertIsDisplayed()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithText(title).assertDoesNotExist()
    }

    @Test fun newWorkOpensAsAChatFromTheBarOrFromItsProject() {
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithContentDescription("pi-rs で新しいセッション").performClick()
        ui.waitUntil(5_000) { ui.onAllNodesWithText("何を頼みますか？").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("何を頼みますか？").assertIsDisplayed()
        ui.onNodeWithContentDescription("作業フォルダ、pi-rs").assertIsDisplayed()
        ui.waitUntil(5_000) { ui.onAllNodes(hasSetTextAction() and isFocused()).fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithContentDescription("コンピュータに送信").assertIsNotEnabled()
        ui.onNode(hasSetTextAction()).performTextInput("依頼の下書き")
        ui.onNodeWithContentDescription("コンピュータに送信").assertIsEnabled()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithText("作業を依頼する").performClick()
        // The list has a search field of its own.
        ui.waitUntil(5_000) { ui.onAllNodesWithText("何を頼みますか？").fetchSemanticsNodes().isNotEmpty() }
        ui.onNode(hasSetTextAction()).assertTextContains("依頼の下書き")
        ui.onNodeWithContentDescription("コンピュータ、MacBook Pro（デモ）").assertIsDisplayed()
    }

    @Test fun newWorkStartsInANewWorktreeAndTheChoiceStays() {
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithContentDescription("tachyon-ai で新しいセッション").performClick()
        ui.onNodeWithContentDescription("作業する場所、このフォルダ").assertIsDisplayed().performClick()
        ui.onNodeWithText("新しい worktree で作業").performClick()
        ui.onNodeWithContentDescription("作業する場所、新しい worktree").assertExists()
        ui.onNode(hasSetTextAction()).performTextInput("別の場所で")
        ui.onNodeWithContentDescription("コンピュータに送信").performClick()
        ui.onNodeWithContentDescription("worktree").assertIsDisplayed()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithText("作業を依頼する").performClick()
        ui.onNodeWithContentDescription("作業する場所、新しい worktree").assertIsDisplayed().performClick()
        ui.onNodeWithText("このフォルダで作業").performClick()
        ui.onNodeWithContentDescription("作業する場所、このフォルダ").assertExists()
    }

    @Test fun anAgentIsChosenBeforeTheFirstMessage() {
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithContentDescription("pi-rs で新しいセッション").performClick()
        ui.waitUntil(5_000) { ui.onAllNodesWithContentDescription("エージェント、pi-rs").fetchSemanticsNodes().isNotEmpty() }
        ui.onNode(hasSetTextAction()).performTextInput("依頼")
        ui.onNodeWithContentDescription("エージェント、pi-rs").performClick()
        chooseControl("Codex")
        ui.onNodeWithContentDescription("エージェント、Codex").assertIsDisplayed()
        ui.onNodeWithText("Codex", useUnmergedTree = true).assertIsDisplayed()
        ui.onNodeWithContentDescription("コンピュータに送信").assertIsEnabled()
        ui.onNodeWithContentDescription("モデルを選択、GPT-6 Astra").performClick()
        ui.onNodeWithText("Claude Sonnet 5").assertDoesNotExist()
        ui.onNodeWithText("GPT-6 Luna").performClick()
        ui.onNodeWithContentDescription("モデルを選択、GPT-6 Luna").assertIsDisplayed()
        ui.onNodeWithContentDescription("エージェント、Codex").performClick()
        chooseControl("Antigravity")
        ui.onNodeWithContentDescription("モデルを選択、Gemini 3 Pro (High)").assertIsDisplayed()
    }

    @Test fun theNextSessionOpensWithWhatWasChosen() {
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithContentDescription("pi-rs で新しいセッション").performClick()
        ui.waitUntil(5_000) { ui.onAllNodesWithContentDescription("エージェント、pi-rs").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithContentDescription("エージェント、pi-rs").performClick()
        chooseControl("Codex")
        ui.onNodeWithContentDescription("モデルを選択、GPT-6 Astra").performClick()
        ui.onNodeWithText("GPT-6 Luna").performClick()
        ui.onNodeWithContentDescription("実行モード、AI確認").performClick()
        chooseControl("承認制")
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithContentDescription("pi-rs で新しいセッション").performClick()
        ui.onNodeWithContentDescription("エージェント、Codex").assertIsDisplayed()
        ui.onNodeWithContentDescription("モデルを選択、GPT-6 Luna").assertIsDisplayed()
        ui.onNodeWithContentDescription("実行モード、承認制").assertIsDisplayed()
    }

    @Test fun aModelIsSearchedAndOneOfAntigravityBringsItsAgent() {
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithContentDescription("pi-rs で新しいセッション").performClick()
        val picker = hasContentDescription("モデルを選択、GPT-6")
        ui.waitUntil(5_000) { ui.onAllNodes(hasContentDescription("エージェント、pi-rs")).fetchSemanticsNodes().isNotEmpty() }
        ui.onNode(hasSetTextAction()).performTextInput("依頼")
        ui.waitUntil(5_000) { ui.onAllNodes(picker).fetchSemanticsNodes().isNotEmpty() }
        ui.onNode(picker).performClick()
        val search = hasSetTextAction() and hasAnyAncestor(isDialog())
        ui.onNode(search).performTextInput("ない名前")
        ui.onNodeWithText("一致するモデルがありません。").assertIsDisplayed()
        ui.onNodeWithContentDescription("検索をクリア").performClick()
        ui.onNode(search).performTextInput("agy")
        ui.onNodeWithText("Nova Lite").assertDoesNotExist()
        ui.onNodeWithText("Gemini 3 Pro (High)").performClick()
        ui.onNodeWithContentDescription("エージェント、Antigravity").assertIsDisplayed()
        ui.onNodeWithContentDescription("モデルを選択、Gemini 3 Pro (High)").assertIsDisplayed()
        ui.onNodeWithContentDescription("コンピュータに送信").assertIsEnabled()
    }

    @Test fun providersAndModelsAreHiddenAndPinnedFromTheList() {
        val preferences = ui.activity.getSharedPreferences("model-shelf", android.content.Context.MODE_PRIVATE)
        preferences.edit().clear().commit()
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithContentDescription("pi-rs で新しいセッション").performClick()
        val picker = hasContentDescription("モデルを選択、GPT-6")
        ui.waitUntil(5_000) { ui.onAllNodes(hasContentDescription("エージェント、pi-rs")).fetchSemanticsNodes().isNotEmpty() }
        ui.onNode(hasSetTextAction()).performTextInput("依頼")
        ui.waitUntil(5_000) { ui.onAllNodes(picker).fetchSemanticsNodes().isNotEmpty() }
        ui.onNode(picker).performClick()
        ui.onNodeWithText("Nova Lite").assertIsDisplayed()
        // The strip jumps to a provider further down.
        val strip = hasScrollToNodeAction() and SemanticsMatcher.keyIsDefined(SemanticsProperties.HorizontalScrollAxisRange)
        ui.onNode(strip).performScrollToNode(hasText("openai"))
        ui.onAllNodesWithText("openai").onFirst().performClick()
        ui.onNode(hasText("GPT-6") and isSelected()).assertIsDisplayed()
        ui.onNode(strip).performScrollToNode(hasText("amazon-bedrock"))
        ui.onAllNodesWithText("amazon-bedrock").onFirst().performTouchInput { longClick() }
        ui.onNodeWithText("すべて非表示").performClick()
        ui.onNodeWithText("amazon-bedrock").assertDoesNotExist()
        ui.onNodeWithText("Claude Sonnet 5").performTouchInput { longClick() }
        ui.onNodeWithText("ピン留め").performClick()
        ui.onAllNodesWithText("ピン留め").onFirst().assertIsDisplayed()
        ui.onNodeWithText("6件のモデルを非表示にしています。").assertIsDisplayed()
        ui.onNodeWithText("表示するモデルを選ぶ").performClick()
        ui.onNodeWithText("6件中0件を表示").assertIsDisplayed()
        ui.onNode(hasText("amazon-bedrock") and isToggleable()).assertIsOff().performClick()
        ui.onNodeWithText("6件中6件を表示").assertIsDisplayed()
        ui.onNodeWithText("完了").performClick()
        ui.onAllNodesWithText("amazon-bedrock").onFirst().assertIsDisplayed()
        preferences.edit().clear().commit()
    }

    @Test fun anAllowedCommandIsTakenBack() {
        openSession()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithContentDescription("常に許可したコマンド").performClick()
        ui.onNodeWithText("cargo test --offline").assertIsDisplayed()
        ui.onNodeWithText("取り消す").performClick()
        ui.onNodeWithText("常に許可したコマンドはありません").assertIsDisplayed()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithText("作業を依頼する").assertIsDisplayed()
    }

    @Test fun theCardAnswersWithoutOpeningTheReview() {
        openSession()
        ui.onNodeWithText("edit · ", substring = true).performScrollTo()
        ui.waitUntil(5_000) { ui.onAllNodes(hasText("今回だけ許可") and isEnabled()).fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("README.md にインストール手順を追加", substring = true).assertIsDisplayed()
        ui.onNodeWithText("このセッションでは許可").assertDoesNotExist()
        ui.onNodeWithText("今回だけ許可").performClick()
        ui.onNodeWithText("デモの README を更新しました。").assertIsDisplayed()
        ui.onNodeWithText("が確認を待っています", substring = true).assertDoesNotExist()
    }

    @Test fun demoMacReviewAndFollowUp() {
        openSession()
        ui.onNodeWithText("が確認を待っています", substring = true).performClick()
        val dialog = hasAnyAncestor(isDialog())
        ui.onNode(hasText("Run ./gradlew", substring = true) and dialog).performScrollTo()
        ui.onNodeWithText("このセッションでは許可").assertDoesNotExist()
        ui.onNodeWithText("Claude Code への指示（任意）").assertExists()
        ui.onNode(hasText("今回だけ許可") and dialog).assertIsEnabled().performClick()
        ui.onNodeWithText("デモの README を更新しました。").assertIsDisplayed()
        ui.onNodeWithText("差分").performClick()
        ui.onNodeWithText("Run ./gradlew", substring = true).assertIsDisplayed()
        ui.onNodeWithText("閉じる").performClick()
        ui.onNodeWithContentDescription("戻る").performClick()
        ui.onNodeWithText("作業を依頼する").performClick()
        ui.onNodeWithContentDescription("コンピュータ、MacBook Pro（デモ）").assertIsDisplayed()
        ui.onNodeWithContentDescription("作業フォルダ、tachyon-ai").performClick()
        ui.onNodeWithText("/Users/demo/git/pi-rs").performClick()
        ui.onNodeWithText("AI確認").assertIsDisplayed()
        chooseControl("GPT-6")
        chooseControl("Claude Sonnet 5")
        ui.onNodeWithText("作業を依頼する").performTextInput("デモを確認")
        ui.onNodeWithContentDescription("コンピュータに送信").performClick()
        ui.onNodeWithContentDescription("作業を停止").performClick()
        ui.onNodeWithText("待機中").assertDoesNotExist()
        ui.onNodeWithContentDescription("作業を停止").assertDoesNotExist()
        ui.onNodeWithText("コンピュータに依頼").performClick()
        ui.onNodeWithText("AI確認").assertIsDisplayed()
        ui.onNodeWithText("Claude Sonnet 5").assertIsDisplayed()
    }
}
