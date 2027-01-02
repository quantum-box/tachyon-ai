import SwiftUI

/// Account quota usage across every connected computer (Antigravity / Google AI, Codex, Claude Code).
struct WorkspaceUsage: View {
    static let title = "AI の利用枠"

    let library: PiRemoteLibrary
    @State private var problems: [String: String] = [:]
    @State private var loading = false

    private var onlineMacs: [(mac: PiRemoteMac, connection: PiRemoteConnection)] {
        library.macs.compactMap { mac in
            library.connections[mac.id].flatMap { $0.online ? (mac, $0) : nil }
        }
    }

    private var supportedMacs: [(mac: PiRemoteMac, connection: PiRemoteConnection)] {
        onlineMacs.filter(\.connection.supportsUsage)
    }

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: Self.title) {
                HomeButton(title: "Workspace に戻る", symbol: "chevron.left") { library.path = [] }
            } trailing: {
                HomeButton(title: "更新", symbol: "arrow.clockwise") { Task { await load() } }
                    .disabled(loading || supportedMacs.isEmpty)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    Text("接続中のコンピュータでサインイン済みの AI プランの利用枠を表示します。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if onlineMacs.isEmpty {
                        PiRemoteEmpty(symbol: "chart.bar", title: "接続中のコンピュータがありません",
                                      text: "コンピュータがつながると、各 AI プランの利用枠を確認できます。")
                            .padding(.top, 24)
                    } else {
                        ForEach(onlineMacs, id: \.mac.id) { entry in
                            computerSection(entry.mac, entry.connection)
                        }
                    }
                }
                .homeColumn().padding(.vertical, 18)
            }
            .refreshable { await load() }
        }
        .piRemotePrivate()
        .task(id: supportedMacs.map(\.mac.id)) { await load() }
    }

    @ViewBuilder
    private func computerSection(_ mac: PiRemoteMac, _ connection: PiRemoteConnection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(mac.label, systemImage: "laptopcomputer").font(.subheadline.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let checked = connection.usage?.checkedDate {
                    Text("更新 \(checked, format: .dateTime.hour().minute())")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !connection.supportsUsage {
                Text("このコンピュータの利用枠を見るには、pi-remote を更新して再接続してください。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if let problem = problems[mac.id] {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if let usage = connection.usage {
                if usage.providers.isEmpty {
                    Text("利用枠を取得できるサインイン済みの AI エージェントが見つかりませんでした。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    ForEach(usage.providers) { provider in
                        ProviderUsageCard(provider: provider)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("利用枠を取得しています…").font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }
        }
    }

    private func load() async {
        guard !supportedMacs.isEmpty else { return }
        loading = true
        defer { loading = false }
        for entry in supportedMacs {
            do {
                try await entry.connection.refreshUsage()
                problems[entry.mac.id] = nil
            } catch {
                if !Task.isCancelled { problems[entry.mac.id] = PiRemoteFailure.text(error) }
            }
        }
    }
}

/// One provider's quota card (e.g. Antigravity / Google AI, Codex, Claude Code).
struct ProviderUsageCard: View {
    let provider: PiRemoteProviderUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let agent = provider.workAgent {
                    Image(agent.icon).resizable().scaledToFit().frame(width: 16, height: 16)
                        .foregroundStyle(.secondary)
                }
                Text(PiRemoteText.line(provider.name)).font(.headline)
                if let plan = provider.plan, !plan.isEmpty {
                    Text(PiRemoteText.line(plan))
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(HomeStyle.fill, in: Capsule())
                }
                Spacer(minLength: 0)
            }
            ForEach(provider.groups) { group in
                VStack(alignment: .leading, spacing: 8) {
                    if provider.groups.count > 1 || group.name != provider.name {
                        Text(PiRemoteText.line(group.name)).font(.subheadline.weight(.semibold))
                    }
                    if let detail = group.detail, !detail.isEmpty {
                        Text(PiRemoteText.line(detail)).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    ForEach(group.windows) { window in
                        UsageWindowRow(window: window)
                    }
                }
            }
            if let summary = provider.credits?.summary {
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            if let note = provider.note, !note.isEmpty {
                Text(PiRemoteText.visible(note)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeStyle.panel, in: .rect(cornerRadius: 12))
    }
}

struct UsageWindowRow: View {
    let window: PiRemoteUsageWindow

    private var remainingFraction: Double {
        min(max(window.remainingPercent / 100.0, 0), 1)
    }

    private var tint: Color {
        if window.remainingPercent <= 0.5 { return .red }
        if window.remainingPercent <= 20 { return .orange }
        return .green
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).font(.subheadline)
                Spacer()
                Text(window.remainingText)
                    .font(.subheadline.monospacedDigit().weight(.medium))
                    .foregroundStyle(window.remainingPercent <= 20 ? tint : .primary)
            }
            ProgressView(value: remainingFraction)
                .tint(tint)
            if let reset = window.resetDate {
                Text("リセット: \(Self.formatReset(reset))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static func formatReset(_ date: Date, now: Date = .now) -> String {
        let seconds = date.timeIntervalSince(now)
        let stamp = date.formatted(.dateTime.month().day().hour().minute())
        guard seconds > 60 else { return stamp }
        let minutes = Int(seconds / 60)
        let days = minutes / 1440
        let hours = (minutes % 1440) / 60
        let mins = minutes % 60
        let relative: String
        if days > 0 {
            relative = hours > 0 ? "あと\(days)日\(hours)時間" : "あと\(days)日"
        } else if hours > 0 {
            relative = mins > 0 ? "あと\(hours)時間\(mins)分" : "あと\(hours)時間"
        } else {
            relative = "あと\(mins)分"
        }
        return "\(relative) (\(stamp))"
    }
}

/// Form sections embedded inside Settings > 使用量 for connected computers.
struct WorkspaceUsageSettingsSection: View {
    let library: PiRemoteLibrary
    @State private var problems: [String: String] = [:]
    @State private var loading = false

    private var onlineMacs: [(mac: PiRemoteMac, connection: PiRemoteConnection)] {
        library.macs.compactMap { mac in
            library.connections[mac.id].flatMap { $0.online && $0.supportsUsage ? (mac, $0) : nil }
        }
    }

    var body: some View {
        Section {
            if onlineMacs.isEmpty {
                Text("Workspace でコンピュータに接続すると、Google AI (Antigravity)・Codex・Claude Code などの利用枠が表示されます。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(onlineMacs, id: \.mac.id) { entry in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label(entry.mac.label, systemImage: "laptopcomputer").font(.subheadline.bold())
                            Spacer()
                            if let checked = entry.connection.usage?.checkedDate {
                                Text(checked, format: .dateTime.hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let problem = problems[entry.mac.id] {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if let usage = entry.connection.usage {
                            if usage.providers.isEmpty {
                                Text("利用枠を取得できるサインイン済みの AI エージェントが見つかりませんでした。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            } else {
                                ForEach(usage.providers) { provider in
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack(spacing: 6) {
                                            if let agent = provider.workAgent {
                                                Image(agent.icon).resizable().scaledToFit().frame(width: 14, height: 14)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Text(PiRemoteText.line(provider.name)).font(.subheadline.weight(.semibold))
                                            if let plan = provider.plan, !plan.isEmpty {
                                                Text(PiRemoteText.line(plan))
                                                    .font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                        ForEach(provider.groups) { group in
                                            if provider.groups.count > 1 || group.name != provider.name {
                                                Text(PiRemoteText.line(group.name)).font(.caption.weight(.medium))
                                                    .foregroundStyle(.secondary)
                                            }
                                            ForEach(group.windows) { window in
                                                UsageWindowRow(window: window)
                                            }
                                        }
                                        if let summary = provider.credits?.summary {
                                            Text(summary).font(.caption).foregroundStyle(.secondary)
                                        }
                                        if let note = provider.note, !note.isEmpty {
                                            Text(PiRemoteText.visible(note)).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        } else {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("利用枠を取得しています…").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                Button {
                    Task { await load() }
                } label: {
                    Label(loading ? "更新中…" : "利用枠を更新", systemImage: "arrow.clockwise")
                }
                .disabled(loading)
            }
        } header: {
            Text("AI プランの利用枠")
        }
        .task(id: onlineMacs.map(\.mac.id)) { await load() }
    }

    private func load() async {
        guard !onlineMacs.isEmpty else { return }
        loading = true
        defer { loading = false }
        for entry in onlineMacs {
            do {
                try await entry.connection.refreshUsage()
                problems[entry.mac.id] = nil
            } catch {
                if !Task.isCancelled { problems[entry.mac.id] = PiRemoteFailure.text(error) }
            }
        }
    }
}
