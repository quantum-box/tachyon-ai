import Foundation

/// The program that does the work of a session.
enum WorkAgent: String, CaseIterable, Codable {
    case pi = "pi-rs", claudeCode = "Claude Code", codex = "Codex", antigravity = "Antigravity"

    var name: String { rawValue }
    var icon: String {
        switch self {
        case .pi: "AgentPi"
        case .claudeCode: "AgentClaude"
        case .codex: "AgentCodex"
        case .antigravity: "AgentAntigravity"
        }
    }

    /// What a computer and the cloud call it.
    var word: String {
        switch self {
        case .pi: "pi"
        case .claudeCode: "claude-code"
        case .codex: "codex"
        case .antigravity: "antigravity"
        }
    }

    static let cloud: [Self] = [.pi, .codex]

    /// Nil for one that this version does not know.
    init?(_ word: String) {
        guard let agent = Self.allCases.first(where: { $0.word == word }) else { return nil }
        self = agent
    }
}

enum WorkspaceFolder {
    /// Folders that the system clears by itself. Scripts and checks leave sessions there.
    static func temporary(_ path: String) -> Bool {
        let path = path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
        return ["/tmp", "/var/tmp", "/var/folders"].contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// A folder on a computer, or a repository in the cloud.
    struct Place {
        let computer: String
        let path: String
        let name: String
        /// `owner/name`, empty without a repository, nil when an older computer does not say.
        let repository: String?
    }

    /// `owner/name` of an address on GitHub.
    static func repository(_ url: String) -> String {
        let name = url.hasPrefix("https://github.com/") ? String(url.dropFirst("https://github.com/".count)) : url
        return name.hasSuffix(".git") ? String(name.dropLast(4)) : name
    }

    /// A key for each place. Places of one repository share it on every computer.
    /// One that does not say its repository goes by the name of its folder.
    static func groups(_ places: [Place]) -> [String] {
        let known = Set(places.compactMap(\.repository).filter { !$0.isEmpty }.map { $0.lowercased() })
        return places.map { place in
            guard let repository = place.repository?.lowercased() else {
                let name = place.name.lowercased()
                let same = known.filter { $0.split(separator: "/").last.map(String.init) == name }
                return same.count == 1 ? "repository\n\(same.first!)" : "name\n\(name)"
            }
            return repository.isEmpty ? "folder\n\(place.computer)\n\(place.path)" : "repository\n\(repository)"
        }
    }
}
