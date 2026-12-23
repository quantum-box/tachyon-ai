import Foundation

/// A small self-contained page the agent wrote in a conversation, with every version it has had.
struct Artifact: Identifiable, Equatable {
    struct Version: Equatable {
        let number: Int
        let title: String
        let html: String
        /// The earlier version this one brought back.
        var restoredFrom: Int?
    }

    let id: String
    private(set) var versions: [Version]

    init(id: String, first: Version) {
        self.id = id
        versions = [first]
    }

    var latest: Version { versions[versions.count - 1] }

    func version(_ number: Int) -> Version? {
        versions.first { $0.number == number }
    }

    /// Versions are only ever added, so going back too far can be undone as well.
    fileprivate mutating func add(title: String, html: String, restoredFrom: Int? = nil) {
        versions.append(Version(number: latest.number + 1, title: title, html: html, restoredFrom: restoredFrom))
    }
}

/// The version of an artifact that a reply made.
struct ArtifactReference: Equatable {
    let artifactID: Artifact.ID
    let version: Int
    let title: String
}

/// The artifacts of one conversation.
///
/// Nothing is stored for them: the conversation's history keeps every tool call with its
/// arguments, and running the same calls in the same order gives the same artifacts. So
/// this must stay deterministic, IDs included, and must not depend on the device.
struct ArtifactLibrary {
    enum Outcome: Equatable {
        /// A new version, to be shown.
        case changed(ArtifactReference)
        /// Text for the agent.
        case read(String)
        case failed(String)
    }

    /// Far above what a page needs; it keeps a run of edits from growing without end.
    static let maximumLength = 1_000_000

    private(set) var artifacts: [Artifact] = []

    subscript(id: Artifact.ID) -> Artifact? {
        artifacts.first { $0.id == id }
    }

    mutating func run(_ tool: String, args: [String: Any]) -> Outcome {
        switch tool {
        case ArtifactTools.create: return create(args)
        case ArtifactTools.update: return update(args)
        case ArtifactTools.read: return read(args)
        default: return .failed("Unknown tool \(tool).")
        }
    }

    private mutating func create(_ args: [String: Any]) -> Outcome {
        guard let html = args["html"] as? String, !Self.isBlank(html) else {
            return .failed("html is required.")
        }
        guard html.utf8.count <= Self.maximumLength else { return .failed("The page is too large.") }
        let title = Self.title(args["title"]) ?? "アーティファクト"
        let artifact = Artifact(
            id: "a\(artifacts.count + 1)", first: Artifact.Version(number: 1, title: title, html: html))
        artifacts.append(artifact)
        return .changed(reference(to: artifact))
    }

    private mutating func update(_ args: [String: Any]) -> Outcome {
        guard let index = index(args) else { return .failed(unknownID) }
        let current = artifacts[index].latest
        let title = Self.title(args["title"])
        let edits = args["edits"] as? [[String: Any]] ?? []

        if let number = Self.integer(args["restore_version"]) {
            guard edits.isEmpty else { return .failed("Use either edits or restore_version, not both.") }
            guard let old = artifacts[index].version(number) else {
                return .failed("There is no version \(number). The latest is \(current.number).")
            }
            artifacts[index].add(title: title ?? old.title, html: old.html, restoredFrom: number)
            return .changed(reference(to: artifacts[index]))
        }

        guard !edits.isEmpty || title != nil else { return .failed("edits, title or restore_version is required.") }
        var html = current.html
        for (position, edit) in edits.enumerated() {
            guard let old = edit["old"] as? String, !old.isEmpty, let new = edit["new"] as? String else {
                return .failed("Edit \(position + 1) needs a non-empty old and a new. Nothing was changed.")
            }
            let places = Self.places(of: old, in: html)
            guard places.count == 1 else {
                let problem = places.isEmpty ? "was not found" : "is there \(places.count) times"
                return .failed("The old text of edit \(position + 1) \(problem); it has to match exactly one place. "
                    + "Nothing was changed. Use \(ArtifactTools.read) to see the current page.")
            }
            html.replaceSubrange(places[0], with: new)
        }
        guard !Self.isBlank(html) else { return .failed("The page would be empty. Nothing was changed.") }
        guard html.utf8.count <= Self.maximumLength else {
            return .failed("The page would be too large. Nothing was changed.")
        }
        artifacts[index].add(title: title ?? current.title, html: html)
        return .changed(reference(to: artifacts[index]))
    }

    private func read(_ args: [String: Any]) -> Outcome {
        guard let index = index(args) else { return .failed(unknownID) }
        let artifact = artifacts[index]
        let number = Self.integer(args["version"]) ?? artifact.latest.number
        guard let version = artifact.version(number) else {
            return .failed("There is no version \(number). The latest is \(artifact.latest.number).")
        }
        return .read("\(artifact.id) version \(number) of \(artifact.latest.number): \(version.title)\n\n\(version.html)")
    }

    private func index(_ args: [String: Any]) -> Int? {
        artifacts.firstIndex { $0.id == args["id"] as? String }
    }

    private var unknownID: String {
        artifacts.isEmpty
            ? "There is no artifact yet. Use \(ArtifactTools.create)."
            : "There is no such id. This conversation has: "
                + artifacts.map { "\($0.id) (\($0.latest.title))" }.joined(separator: ", ")
    }

    private func reference(to artifact: Artifact) -> ArtifactReference {
        ArtifactReference(artifactID: artifact.id, version: artifact.latest.number, title: artifact.latest.title)
    }

    /// Compared character code by character code: text that merely looks the same is not a match.
    private static func places(of text: String, in html: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        var start = html.startIndex
        while let place = html.range(of: text, options: .literal, range: start..<html.endIndex) {
            found.append(place)
            start = place.upperBound
        }
        return found
    }

    private static func title(_ value: Any?) -> String? {
        guard let title = (value as? String)?.split(whereSeparator: \.isWhitespace).joined(separator: " "),
              !title.isEmpty else { return nil }
        return String(title.prefix(80))
    }

    private static func integer(_ value: Any?) -> Int? {
        value as? Int ?? (value as? String).flatMap(Int.init)
    }

    private static func isBlank(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }
}

/// Client tools with which the agent writes artifacts. The app runs them and sends the result back.
enum ArtifactTools {
    static let create = "artifact_create"
    static let update = "artifact_update"
    static let read = "artifact_read"

    static let names: Set<String> = [create, update, read]

    /// A whole page has to fit into one answer of the model, so runs that may write one ask for more.
    static let maximumOutputTokens = 16_384

    /// What the agent hears after a new version was shown.
    static func result(_ reference: ArtifactReference, problems: [String]) -> String {
        let shown = "\(reference.artifactID) version \(reference.version) is shown to the user."
        guard !problems.isEmpty else { return shown + " It loaded without errors." }
        return shown + " While loading, the page reported:\n"
            + problems.map { "- " + $0 }.joined(separator: "\n")
            + "\nFix this with \(update). If it still fails after two attempts, tell the user what is wrong."
    }

    static let definitions: [[String: Any]] = [
        [
            "name": create,
            "description": "Show the user a small working page beside the chat: a calculator, a form or screen mock-up, "
                + "a diagram, a sortable table. Use it when they ask for something to look at or try out, not for plain "
                + "text or code they want to copy. Send one complete HTML document with its CSS and JavaScript inline. "
                + "The page is sealed off: it cannot load anything from the network (no CDN, web font, remote image or "
                + "API), open other pages or show alert/confirm/prompt dialogs, and what it stores is gone when it "
                + "closes. Use only sample data and say in the page that it is a sample; do not put the user's personal "
                + "or business data into it unless they ask. Support light and dark mode and narrow widths, and write "
                + "in the user's language. Keep the first version under about 40 KB; add more with \(update).",
            "parameters": [
                "type": "object",
                "properties": [
                    "title": ["type": "string", "description": "A short name for the page, in the user's language."],
                    "html": ["type": "string", "description": "The complete HTML document."],
                ],
                "required": ["title", "html"],
            ],
            "fire_and_forget": false,
            "timeout_seconds": 60,
        ],
        [
            "name": update,
            "description": "Change an artifact, which adds a version; earlier versions stay. Send only what changes, "
                + "as edits applied in order. Either all of them apply or none. To go back to an earlier version, "
                + "send restore_version instead of edits.",
            "parameters": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "The artifact's id, such as \"a1\"."],
                    "edits": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "old": ["type": "string", "description": "Text to replace. It has to appear exactly once in the page."],
                                "new": ["type": "string", "description": "What to put there; empty to delete."],
                            ],
                            "required": ["old", "new"],
                        ],
                    ],
                    "title": ["type": "string", "description": "A new name, if it changes."],
                    "restore_version": ["type": "integer", "description": "The number of the version to bring back."],
                ],
                "required": ["id"],
            ],
            "fire_and_forget": false,
            "timeout_seconds": 60,
        ],
        [
            "name": read,
            "description": "Read an artifact's HTML, for example before changing one made earlier in the conversation.",
            "parameters": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "The artifact's id."],
                    "version": ["type": "integer", "description": "Which version to read. Defaults to the latest."],
                ],
                "required": ["id"],
            ],
            "fire_and_forget": false,
        ],
    ]
}
