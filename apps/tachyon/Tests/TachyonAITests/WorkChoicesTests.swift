import XCTest
@testable import TachyonAI

@MainActor
final class WorkChoicesTests: XCTestCase {
    private let sonnet = PiRemoteModel(provider: "anthropic", id: "sonnet", name: "Sonnet")
    private let gpt = PiRemoteModel(provider: "codex", id: "gpt-6", name: "GPT-6")

    func testTheNextSessionStartsWithWhatWasChosen() throws {
        var choices = WorkChoices()
        choices.choose(sonnet)
        choices.choose(gpt)
        choices.choose(.confirm, on: .mac("first"))
        choices.choose(.mac("first"), folder: "/src")
        choices = try JSONDecoder().decode(WorkChoices.self, from: JSONEncoder().encode(choices))

        XCTAssertEqual(choices.computer, .mac("first"))
        XCTAssertEqual(choices[.mac("first")].folder, "/src")
        let draft = WorkRequest(id: .new(nil, nil), computer: .mac("first"), choices: choices)
        XCTAssertEqual(draft.agent, .codex)
        XCTAssertEqual(draft.mode, .confirm)
        XCTAssertEqual(choices.model(.codex, in: nil), gpt)
        XCTAssertEqual(choices.model(.pi, in: nil), sonnet, "each agent keeps its own")
    }

    func testAModelThatTheFolderLacksIsNotUsed() {
        var choices = WorkChoices()
        choices.choose(sonnet)
        XCTAssertNil(choices.model(.pi, in: PiRemoteModels(models: [gpt], current: nil)))
        let renamed = PiRemoteModel(provider: "anthropic", id: "sonnet", name: "Sonnet 5")
        XCTAssertEqual(choices.model(.pi, in: PiRemoteModels(models: [renamed], current: nil)), renamed)
    }

    func testAModeStaysWithItsComputer() {
        var choices = WorkChoices()
        choices.choose(.auto, on: .mac("first"))
        let draft = WorkRequest(id: .new(nil, nil), computer: .mac("first"), choices: choices)
        XCTAssertEqual(draft.mode, .auto)
        draft.select(.mac("second"), choices: choices)
        XCTAssertEqual(draft.mode, .ai)
        draft.select(.mac("first"), choices: choices)
        XCTAssertEqual(draft.mode, .auto)
    }

    func testTheCloudKeepsItsRepositoryAndRunsOnlyItsAgents() {
        var choices = WorkChoices()
        choices.choose(.antigravity)
        choices.choose(.cloud, folder: "https://github.com/sample/project", branch: "next")
        choices.choose(.mac("first"))
        XCTAssertEqual(choices.computer, .mac("first"))
        XCTAssertEqual(choices[.cloud].branch, "next")
        XCTAssertEqual(WorkRequest(id: .new(nil, nil), computer: .cloud, choices: choices).agent, .pi)
        XCTAssertEqual(choices.agent, .antigravity, "a computer still starts with it")
    }
}
