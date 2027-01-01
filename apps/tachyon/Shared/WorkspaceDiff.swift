import Foundation

/// The same line classifier and invisible-character escaping used by Mac
/// approvals. Keep all headers, even for a rename or a binary-only change.
struct WorkspaceDiff: Equatable {
    struct File: Identifiable, Equatable {
        var id: Int
        var path = ""
        var lines: [PiRemoteLine] = []
        var numbers: [Int: Int] = [:]
        var additions = 0
        var deletions = 0
    }

    private(set) var files: [File] = []
    var additions: Int { files.reduce(0) { $0 + $1.additions } }
    var deletions: Int { files.reduce(0) { $0 + $1.deletions } }
    let truncated: Bool

    /// Abbreviate only in the compact summary. The diff and VoiceOver keep exact counts.
    static func compactCount(_ count: Int) -> String {
        let locale = Locale(identifier: "ja_JP")
        if count < 10_000 { return count.formatted(.number.locale(locale)) }
        return (Double(count) / 10_000).formatted(.number.precision(.fractionLength(0...1)).locale(locale)) + "万"
    }

    init(_ result: PiRemoteDiff) {
        self.init(lines: result.diff.isEmpty ? [] : PiRemoteLine.diff(result.diff), truncated: result.truncated)
    }

    init(lines: [PiRemoteLine], truncated: Bool = false) {
        self.truncated = truncated
        var file = File(id: 0)
        var old = 0, new = 0
        var hasHeaders = false
        for line in lines {
            let text = line.text
            if line.kind == .header {
                let git = text.hasPrefix("diff --git ")
                if !file.lines.isEmpty && (git || (hasHeaders && text.hasPrefix("--- "))) {
                    files.append(file)
                    file = File(id: line.id)
                    hasHeaders = false
                }
                old = 0
                new = 0
                if git, let start = text.range(of: " b/", options: .backwards) {
                    file.path = String(text[start.upperBound...])
                } else if text.hasPrefix("+++ ") || text.hasPrefix("--- ") {
                    hasHeaders = true
                    var path = String(text.dropFirst(4).prefix { $0 != "\t" })
                    if path.hasPrefix("a/") || path.hasPrefix("b/") { path.removeFirst(2) }
                    if path != "/dev/null" { file.path = path }
                }
            } else if line.kind == .hunk,
                      let hunk = text.prefixMatch(of: #/@@ -(\d+)(?:,\d+)? \+(\d+)/#) {
                old = Int(hunk.1) ?? 0
                new = Int(hunk.2) ?? 0
            } else if !text.hasPrefix("\\") {
                if line.kind == .added { file.additions += 1 }
                if line.kind == .removed { file.deletions += 1 }
                let number = line.kind == .removed ? old : new
                if number > 0 { file.numbers[line.id] = number }
                if line.kind != .added && old > 0 && old < Int.max { old += 1 }
                if line.kind != .removed && new > 0 && new < Int.max { new += 1 }
            }
            file.lines.append(line)
        }
        if !file.lines.isEmpty { files.append(file) }
    }
}
