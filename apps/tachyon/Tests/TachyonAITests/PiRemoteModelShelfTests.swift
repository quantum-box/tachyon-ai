import XCTest
@testable import TachyonAI

final class PiRemoteModelShelfTests: XCTestCase {
    private let nova = PiRemoteModel(provider: "amazon-bedrock", id: "nova")
    private let opus = PiRemoteModel(provider: "amazon-bedrock", id: "opus")
    private let sonnet = PiRemoteModel(provider: "anthropic", id: "sonnet")
    private let gpt = PiRemoteModel(provider: "openai", id: "gpt")
    private var all: [PiRemoteModel] { [gpt, nova, opus, sonnet] }

    private func changed(_ start: PiRemoteModelChoices = .init(), _ change: (inout PiRemoteModelChoices) -> Void) -> PiRemoteModelChoices {
        var choices = start
        change(&choices)
        return choices
    }

    private func names(_ choices: PiRemoteModelChoices, _ models: [PiRemoteModel]? = nil, current: PiRemoteModel? = nil) -> [String] {
        choices.groups(models ?? all, current: current).map { "\($0.provider ?? "pinned"): " + $0.models.map(\.id).joined(separator: " ") }
    }

    func testEverythingIsShownByProviderAtFirst() {
        XCTAssertEqual(names(.init()), ["amazon-bedrock: nova opus", "anthropic: sonnet", "openai: gpt"])
    }

    func testAHiddenProviderAlsoHidesWhatItAddsLater() {
        let choices = changed { $0.show("amazon-bedrock", false) }
        XCTAssertEqual(names(choices, all + [PiRemoteModel(provider: "amazon-bedrock", id: "new")]), ["anthropic: sonnet", "openai: gpt"])
        let one = changed(choices) { $0.show(opus, true) }
        XCTAssertEqual(names(one).first, "amazon-bedrock: opus")
        XCTAssertEqual(changed(one) { $0.show("amazon-bedrock", true) }.hiddenCount(all), 0, "the switch of the provider decides for all")
        XCTAssertTrue(choices.shows("amazon-bedrock-2"), "another provider with a longer name")
    }

    func testTheModelInUseStaysInTheList() {
        let choices = changed { $0.show("amazon-bedrock", false) }
        XCTAssertEqual(names(choices, current: nova).first, "amazon-bedrock: nova")
        XCTAssertFalse(choices.shows(nova))
    }

    func testPinnedOnesComeFirstAndHidingUnpins() {
        let choices = changed { $0.pin("openai", true); $0.pin(sonnet, true); $0.pin(opus, true) }
        XCTAssertEqual(names(choices), ["pinned: sonnet opus", "openai: gpt", "amazon-bedrock: nova"])
        XCTAssertEqual(names(changed(choices) { $0.show("amazon-bedrock", false) }).first, "pinned: sonnet")
        XCTAssertFalse(changed(choices) { $0.show(opus, false) }.pinned(opus))
        XCTAssertFalse(changed(choices) { $0.show("openai", false) }.pinned("openai"))
        XCTAssertTrue(changed { $0.show("amazon-bedrock", false); $0.pin(opus, true) }.shows(opus), "a pin shows it")
    }

    func testASearchFindsByEveryWordInNameIDOrProvider() {
        let agy = PiRemoteModel(provider: "antigravity", id: "gemini-high", name: "Gemini Pro (High)")
        func found(_ text: String) -> [String] { PiRemoteModelChoices.found(all + [agy], text).map(\.id) }
        XCTAssertEqual(found("  ").count, 5)
        XCTAssertEqual(found("BEDROCK op"), ["opus"])
        XCTAssertEqual(found("pro gemini"), ["gemini-high"])
        XCTAssertEqual(found("agy"), ["gemini-high"])
        XCTAssertEqual(found("nova gpt"), [])
    }

    func testAListReplacesOnlyItsOwnProviders() {
        XCTAssertEqual(Set(changed { $0.see(all); $0.see([opus]) }.seen), [opus, sonnet, gpt])
    }

    @MainActor func testChoicesAreKept() throws {
        let suite = "models.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shelf = PiRemoteModelShelf(defaults: defaults)
        shelf.choices.see(all)
        shelf.choices.show("amazon-bedrock", false)
        shelf.choices.show(opus, true)
        shelf.choices.pin(gpt, true)
        shelf.choices.pin("anthropic", true)
        XCTAssertEqual(PiRemoteModelShelf(defaults: defaults).choices, shelf.choices)
        XCTAssertEqual(names(shelf.choices), ["pinned: gpt", "anthropic: sonnet", "amazon-bedrock: opus"])
    }
}
