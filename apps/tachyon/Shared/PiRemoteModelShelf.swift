import Foundation
import Observation

/// Which models of the computers are offered, and which of them come first.
/// Kept on this device, for all computers. The Android app has the same rules in `ModelShelf.kt`.
struct PiRemoteModelChoices: Codable, Equatable {
    struct Group: Equatable, Identifiable {
        /// Nil for the pinned models.
        let provider: String?
        let models: [PiRemoteModel]
        var id: String { provider.map { "provider\n\($0)" } ?? "pinned" }
    }

    /// What a provider adds later is hidden too.
    private(set) var hiddenProviders: Set<String> = []
    /// Single models that differ from their provider, by `key`.
    private(set) var exceptions: [String: Bool] = [:]
    private(set) var pinnedProviders: [String] = []
    private(set) var pinnedModels: [String] = []
    /// What the computers offered last, so that the settings can list it without a connection.
    private(set) var seen: [PiRemoteModel] = []

    static func key(_ model: PiRemoteModel) -> String { "\(model.provider)\n\(model.id)" }

    func shows(_ provider: String) -> Bool { !hiddenProviders.contains(provider) }
    func shows(_ model: PiRemoteModel) -> Bool { exceptions[Self.key(model)] ?? shows(model.provider) }
    func pinned(_ provider: String) -> Bool { pinnedProviders.contains(provider) }
    func pinned(_ model: PiRemoteModel) -> Bool { pinnedModels.contains(Self.key(model)) }

    /// Also decides for every model of the provider.
    mutating func show(_ provider: String, _ shown: Bool) {
        if shown { hiddenProviders.remove(provider) } else { hiddenProviders.insert(provider) }
        exceptions = exceptions.filter { !$0.key.hasPrefix(provider + "\n") }
        guard !shown else { return }
        pinnedProviders.removeAll { $0 == provider }
        pinnedModels.removeAll { $0.hasPrefix(provider + "\n") }
    }

    mutating func show(_ model: PiRemoteModel, _ shown: Bool) {
        let key = Self.key(model)
        exceptions[key] = shown == shows(model.provider) ? nil : shown
        if !shown { pinnedModels.removeAll { $0 == key } }
    }

    mutating func pin(_ provider: String, _ on: Bool) {
        pinnedProviders.removeAll { $0 == provider }
        if on { pinnedProviders.append(provider) }
    }

    mutating func pin(_ model: PiRemoteModel, _ on: Bool) {
        let key = Self.key(model)
        pinnedModels.removeAll { $0 == key }
        if on {
            show(model, true)
            pinnedModels.append(key)
        }
    }

    /// A list replaces what was known of the providers in it.
    mutating func see(_ models: [PiRemoteModel]) {
        let providers = Set(models.map(\.provider))
        seen = seen.filter { !providers.contains($0.provider) } + models
    }

    /// Pinned models, then the providers: pinned ones first, the others by name.
    /// The model in use is always there, so that the list never lacks its mark.
    func groups(_ models: [PiRemoteModel], current: PiRemoteModel?) -> [Group] {
        let first = pinnedModels.compactMap { key in models.first { Self.key($0) == key } }
        let rest = models.filter { !pinned($0) && (shows($0) || $0.same(as: current)) }
        let providers = Dictionary(grouping: rest, by: \.provider)
        let names = pinnedProviders.filter { providers[$0] != nil } + providers.keys.filter { !pinned($0) }.sorted()
        return (first.isEmpty ? [] : [Group(provider: nil, models: first)])
            + names.map { Group(provider: $0, models: providers[$0] ?? []) }
    }

    /// The models that have every word of the search in their name, ID or provider.
    static func found(_ models: [PiRemoteModel], _ search: String) -> [PiRemoteModel] {
        let words = search.split(whereSeparator: \.isWhitespace)
        return models.filter { model in
            let agent = WorkAgent(model.provider)
            let text = [model.name ?? "", model.id, model.provider, agent?.name ?? "", agent == .antigravity ? "agy" : ""]
                .joined(separator: "\n")
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
    }

    func hiddenCount(_ models: [PiRemoteModel]) -> Int { models.count { !shows($0) } }
}

@MainActor @Observable
final class PiRemoteModelShelf {
    private static let key = "piRemoteModelChoices"
    @ObservationIgnored private let defaults: UserDefaults

    var choices: PiRemoteModelChoices {
        didSet {
            guard choices != oldValue, let data = try? JSONEncoder().encode(choices) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        choices = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(PiRemoteModelChoices.self, from: $0) } ?? PiRemoteModelChoices()
    }
}
