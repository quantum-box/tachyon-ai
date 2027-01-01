import SwiftUI

/// One line that opens to the list. Nothing where no development was asked for.
struct BotDevelopmentView: View {
    let developments: BotDevelopments
    @State private var open = false

    var body: some View {
        if !developments.items.isEmpty {
            VStack(spacing: 0) {
                Button { withAnimation(.snappy) { open.toggle() } } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right").foregroundStyle(.tint)
                        Text("開発の仕事").zoomedFont(.callout, weight: .medium)
                        Text(summary).zoomedFont(.caption).foregroundStyle(.secondary)
                        if developments.active > 0 { ProgressView().controlSize(.mini) }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("開発の仕事")
                .accessibilityValue("\(summary)、\(open ? "開いています" : "閉じています")")
                if open {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(developments.items) { item in
                                Divider()
                                row(item).padding(.vertical, 8)
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
    }

    private var summary: String {
        developments.active > 0 ? "\(developments.active)件が進行中" : "\(developments.items.count)件"
    }

    private func row(_ item: BotDevelopment) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).zoomedFont(.callout).lineLimit(2)
                Text([developments.label(item), item.place].filter { !$0.isEmpty }.joined(separator: " · "))
                    .zoomedFont(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let url = developments.pullRequest(item) {
                Link("PR #\(url.lastPathComponent)", destination: url)
                    .zoomedFont(.callout, weight: .medium)
                    .frame(minHeight: 32)
                    .help("GitHub で PR を開く")
            }
        }
    }
}
