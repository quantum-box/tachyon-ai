import SwiftUI

/// The commands that run without asking, on every connected computer.
struct WorkspaceAllowed: View {
    static let title = "常に許可したコマンド"

    let library: PiRemoteLibrary
    @State private var problems: [String: String] = [:]
    @State private var removing: Set<String> = []

    private var macs: [(mac: PiRemoteMac, connection: PiRemoteConnection)] {
        library.macs.compactMap { mac in
            library.connections[mac.id].flatMap { $0.online && $0.supportsAllowAlways ? (mac, $0) : nil }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: Self.title) {
                HomeButton(title: "Workspace に戻る", symbol: "chevron.left") { library.path = [] }
            } trailing: { EmptyView() }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 15) {
                    Text("同じフォルダの一字一句同じコマンドだけを、確認なしで実行します。取り消すと、次からまた確認します。")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(macs, id: \.mac.id) { entry in
                        let rules = entry.connection.allowed ?? []
                        if !rules.isEmpty {
                            Label(entry.mac.label, systemImage: "laptopcomputer").font(.subheadline.bold()).padding(.top, 12)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(rules) { row($0, entry.mac, entry.connection) }
                        if let problem = problems[entry.mac.id] {
                            Label(problem, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if macs.contains(where: { $0.connection.allowed == nil && problems[$0.mac.id] == nil }) {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 24)
                    } else if problems.isEmpty, macs.allSatisfy({ $0.connection.allowed?.isEmpty != false }) {
                        PiRemoteEmpty(symbol: "checkmark.shield", title: "常に許可したコマンドはありません",
                                      text: "コマンドの確認で「常に許可」を選ぶと、ここに並びます。")
                            .padding(.top, 24)
                    }
                }
                .homeColumn().padding(.vertical, 18)
            }
            .refreshable { await load() }
        }
        .piRemotePrivate()
        .task(id: macs.map(\.mac.id)) { await load() }
    }

    private func load() async {
        for entry in macs {
            do {
                try await entry.connection.refreshAllowed()
                problems[entry.mac.id] = nil
            } catch {
                if !Task.isCancelled { problems[entry.mac.id] = PiRemoteFailure.text(error) }
            }
        }
    }

    private func row(_ rule: PiRemoteAllowed, _ mac: PiRemoteMac, _ connection: PiRemoteConnection) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(PiRemoteText.visible(rule.command)).font(.footnote.monospaced()).textSelection(.enabled)
                Text(PiRemoteText.visible(rule.folder)).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            Button("取り消す") {
                removing.insert(rule.id)
                Task {
                    defer { removing.remove(rule.id) }
                    do {
                        try await connection.forget(rule)
                        problems[mac.id] = nil
                    } catch { problems[mac.id] = PiRemoteFailure.text(error) }
                }
            }
            .font(.subheadline.weight(.medium)).buttonStyle(.bordered)
            .frame(minWidth: ChatLayout.target, minHeight: ChatLayout.target)
            .disabled(removing.contains(rule.id) || !connection.online)
            .accessibilityLabel("\(PiRemoteText.line(rule.command)) の常に許可を取り消す")
        }
    }
}
