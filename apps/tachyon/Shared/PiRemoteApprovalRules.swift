import Foundation
import LocalAuthentication

/// Which answers a person can give to one approval. Refusing is always possible.
struct PiRemoteApprovalRules: Equatable {
    enum Button: Equatable { case absent, disabled, enabled }

    let allowOnce: Button
    let allowSession: Button
    let allowAlways: Button
    let deny: Button

    /// `complete`, `canAllowSession` and `canAllowAlways` are the Mac's. `seenAll` is whether the
    /// end of the command and the diff has been on screen.
    init(complete: Bool, canAllowSession: Bool, canAllowAlways: Bool, seenAll: Bool, expired: Bool,
         connected: Bool, answering: Bool) {
        let ready = connected && !answering
        let allow: Button = !complete ? .absent : seenAll && !expired && ready ? .enabled : .disabled
        allowOnce = allow
        allowSession = canAllowSession ? allow : .absent
        allowAlways = canAllowAlways ? allow : .absent
        deny = ready ? .enabled : .disabled
    }

    func allows(_ decision: PiRemoteDecision) -> Bool {
        switch decision {
        case .allowOnce: allowOnce == .enabled
        case .allowSession: allowSession == .enabled
        case .allowAlways: allowAlways == .enabled
        case .deny: deny == .enabled
        }
    }
}

/// Remembers for 5 minutes that the owner of this device was here.
@MainActor
final class PiRemoteVerifier {
    enum Failure: Error { case cancelled, noPasscode }

    static let lifetime: Duration = .seconds(300)
    static let needsPasscode = "コンピュータを操作するには、この \(ThisDevice.word) に\(ThisDevice.passcode)を設定してください。"

    private let now: () -> ContinuousClock.Instant
    private let authenticate: () async throws -> Void
    /// This clock also runs while the device sleeps, and changing the date does not move it.
    private var until: ContinuousClock.Instant?
    private var leftAt: ContinuousClock.Instant?
    private var account = 0

    init(now: @escaping () -> ContinuousClock.Instant = { .now },
         authenticate: @escaping () async throws -> Void = PiRemoteVerifier.device) {
        self.now = now
        self.authenticate = authenticate
    }

    /// Until when an answer may say that the person was verified.
    func verify(fresh: Bool = false) async throws -> ContinuousClock.Instant {
        if !fresh, let until, now() < until { return until }
        until = nil
        let current = account
        try await authenticate()
        guard current == account else { throw Failure.cancelled }
        let limit = now().advanced(by: Self.lifetime)
        until = limit
        return limit
    }

    func clear() {
        account += 1
        until = nil
    }

    func enteredBackground() { leftAt = now() }

    /// Whether the person was away long enough to be asked again.
    @discardableResult
    func enteredForeground() -> Bool {
        let long = leftAt.map { $0.duration(to: now()) >= Self.lifetime } ?? false
        if long { until = nil }
        leftAt = nil
        return long
    }

    static func device() async throws {
        let context = LAContext()
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                   localizedReason: "コンピュータでの操作を許可します") else {
                throw Failure.cancelled
            }
        } catch let error as LAError where error.code == .passcodeNotSet {
            throw Failure.noPasscode
        } catch {
            throw Failure.cancelled
        }
    }
}

/// One line of a command, an output or a unified diff, ready to be shown.
struct PiRemoteLine: Equatable, Identifiable {
    enum Kind { case plain, added, removed, hunk, header }

    let id: Int
    let kind: Kind
    let text: String

    static func plain(_ text: String) -> [PiRemoteLine] {
        split(text).enumerated().map { PiRemoteLine(id: $0.offset, kind: .plain, text: $0.element) }
    }

    /// Counts the lines of each hunk, because a removed `-- comment` looks like a file header.
    static func diff(_ text: String) -> [PiRemoteLine] {
        var (old, new) = (0, 0)
        return split(text).enumerated().map { index, line in
            let kind: Kind
            if old > 0 || new > 0 {
                switch line.first {
                case "+": (kind, new) = (.added, new - 1)
                case "-": (kind, old) = (.removed, old - 1)
                case "\\": kind = .plain
                default: (kind, old, new) = (.plain, old - 1, new - 1)
                }
            } else if let match = line.prefixMatch(of: #/@@ -\d+(?:,(\d{1,9}))? \+\d+(?:,(\d{1,9}))? @@/#) {
                old = match.1.flatMap { Int($0) } ?? 1
                new = match.2.flatMap { Int($0) } ?? 1
                kind = .hunk
            } else {
                switch line.first {
                case "+" where !line.hasPrefix("+++ "): kind = .added
                case "-" where !line.hasPrefix("--- "): kind = .removed
                case "\\", " ", nil: kind = .plain
                default: kind = .header
                }
            }
            return PiRemoteLine(id: index, kind: kind, text: line)
        }
    }

    private static func split(_ text: String) -> [String] {
        var lines = PiRemoteText.visible(text).components(separatedBy: "\n")
        if lines.count > 1, lines.last == "" { lines.removeLast() }
        return lines
    }
}

enum PiRemoteText {
    /// Shows characters that would hide or reorder part of a command. A person
    /// can only agree to what they can see.
    static func visible(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            let hidden: Bool
            switch scalar.properties.generalCategory {
            case .control: hidden = scalar != "\n" && scalar != "\t"
            // The joiner inside an emoji is harmless, but it can hide in a command too.
            case .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned: hidden = true
            case .spaceSeparator: hidden = scalar != " " && scalar != "\u{3000}"
            default: hidden = scalar.properties.isDefaultIgnorableCodePoint && scalar != "\u{FE0F}"
            }
            if hidden { out.append(contentsOf: "⟨U+\(String(format: "%04X", scalar.value))⟩".unicodeScalars) }
            else { out.append(scalar) }
        }
        return String(out)
    }

    /// One line for a list or a title.
    static func line(_ text: String, limit: Int = 200) -> String {
        let line = visible(text).split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > limit ? line.prefix(limit) + "…" : line
    }
}
