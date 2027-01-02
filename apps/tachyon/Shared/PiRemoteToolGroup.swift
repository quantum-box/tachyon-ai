import Foundation

/// Tools that ran one after another, told in one line of the conversation.
struct PiRemoteToolGroup: Equatable, Identifiable, Sendable {
    struct Step: Equatable, Identifiable, Sendable {
        let id: String
        let tool: PiRemoteItem.Tool
    }

    enum Kind: Sendable {
        case command, search, read, change, other

        init(_ name: String) {
            switch name.lowercased() {
            case "bash": self = .command
            case "grep", "find", "ls": self = .search
            case "read": self = .read
            case "edit", "write": self = .change
            default: self = .other
            }
        }

        var symbol: String {
            switch self {
            case .command: "terminal"
            case .search: "magnifyingglass"
            case .read: "doc.text"
            case .change: "pencil"
            case .other: "wrench.and.screwdriver"
            }
        }

        func text(_ count: Int) -> String {
            switch self {
            case .command: "\(count)件のコマンドを実行"
            case .search: "\(count)件を検索"
            case .read: "\(count)件のファイルを確認"
            case .change: "\(count)件のファイルを変更"
            case .other: "ツールを\(count)件呼び出し"
            }
        }

        /// Next to other kinds, where the whole sentence would not fit on a phone.
        func short(_ count: Int) -> String {
            switch self {
            case .command: "コマンド\(count)件"
            case .search: "検索\(count)件"
            case .read: "確認\(count)件"
            case .change: "変更\(count)件"
            case .other: "その他\(count)件"
            }
        }
    }

    private(set) var steps: [Step]
    /// Whether the work goes on here: a tool runs, or pi thinks about the next one.
    private(set) var live = false

    /// The first step's, so that a group keeps its place while more steps join it.
    var id: String { steps[0].id }
    var symbol: String { Kind(steps[0].tool.name).symbol }
    var running: Bool { count(.running) > 0 }

    /// What was done. What did not happen is left to `problems`.
    var summary: String {
        var order: [Kind] = []
        var counts: [Kind: Int] = [:]
        var files: [Kind: Set<String>] = [:]
        for tool in steps.map(\.tool) where tool.status != .denied {
            let kind = Kind(tool.name)
            if kind == .change && tool.status == .failed { continue }
            // Reading or changing one file again is still one file.
            if kind == .read || kind == .change, !files[kind, default: []].insert(tool.title).inserted { continue }
            if counts[kind] == nil { order.append(kind) }
            counts[kind, default: 0] += 1
        }
        if order.count == 1 { return order[0].text(counts[order[0]] ?? 0) }
        return order.map { $0.short(counts[$0] ?? 0) }.joined(separator: " · ")
    }

    /// Keep the disclosure short even for mixed, interrupted or rejected runs.
    var compactTitle: String {
        let running = running || live
        let kind = Kind(steps[0].tool.name)
        guard steps.allSatisfy({ Kind($0.tool.name) == kind }) else {
            return "\(steps.count)件の操作" + (running ? "を実行中" : "")
        }
        if running, steps.count == 1 {
            switch kind {
            case .command: return "コマンドを実行中"
            case .search: return "検索中"
            case .read: return "ファイルを確認中"
            case .change: return "ファイルを変更中"
            case .other: return "ツールを実行中"
            }
        }
        let title = summary
        if title.isEmpty { return "\(steps.count)件の操作" }
        return title + (running ? "中" : "")
    }

    /// Results that an MCP server shows on a page of its own.
    var apps: [McpAppView] {
        steps.compactMap { step in step.tool.app.map { McpAppView(appId: step.id, serverName: $0) } }
    }

    static func newestApp(_ items: [PiRemoteItem]) -> String? {
        items.last { item in
            if case .tool(let tool) = item.content { tool.app != nil } else { false }
        }?.id
    }

    var problems: String? {
        let parts = [(count(.failed), "失敗"), (count(.denied), "拒否")].filter { $0.0 > 0 }
        return parts.isEmpty ? nil : parts.map { "\($0.0)件\($0.1)" }.joined(separator: " · ")
    }

    private func count(_ status: PiRemoteItem.Tool.Status) -> Int { steps.count { $0.tool.status == status } }

    /// One line for a tool. pi starts most commands by going to the session's own
    /// folder, which would leave no room for the command itself.
    static func title(_ tool: PiRemoteItem.Tool, folder: String) -> String {
        let line = PiRemoteText.line(tool.title.isEmpty ? tool.name : tool.title, limit: 400)
        guard Kind(tool.name) == .command, !folder.isEmpty else { return line }
        for path in [folder, "\"\(folder)\"", "'\(folder)'"] where line.hasPrefix("cd \(path)") {
            let rest = line.dropFirst("cd \(path)".count).drop(while: \.isWhitespace)
            guard rest.hasPrefix("&&") else { continue }
            let command = rest.dropFirst(2).drop(while: \.isWhitespace)
            if !command.isEmpty { return String(command) }
        }
        return line
    }

    enum Row: Equatable, Identifiable, Sendable {
        case item(PiRemoteItem)
        case tools(PiRemoteToolGroup)

        var id: String {
            switch self {
            case .item(let item): item.id
            case .tools(let group): group.id
            }
        }

        var live: Bool {
            if case .tools(let group) = self { group.live } else { false }
        }
    }

    /// Items that show nothing do not come between two tools. While the session is `working`, a group
    /// with a tool that runs is live, and so is one at the end.
    static func rows(_ items: [PiRemoteItem], working: Bool = false) -> [Row] {
        var rows: [Row] = []
        for item in items {
            switch item.content {
            case .unknown, .assistant("", _): continue
            case .tool(let tool):
                let step = Step(id: item.id, tool: tool)
                if case .tools(var group) = rows.last {
                    group.steps.append(step)
                    rows[rows.count - 1] = .tools(group)
                } else {
                    rows.append(.tools(PiRemoteToolGroup(steps: [step])))
                }
            default: rows.append(.item(item))
            }
        }
        guard working else { return rows }
        for index in rows.indices {
            guard case .tools(var group) = rows[index], group.running || index == rows.count - 1 else { continue }
            group.live = true
            rows[index] = .tools(group)
        }
        return rows
    }
}
