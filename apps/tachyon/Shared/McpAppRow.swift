import SwiftUI
import WebKit

extension EnvironmentValues {
    /// The newest page opens by itself; older ones wait for a press, as each asks a server.
    @Entry var newestMcpApp: String?
}

/// The page of a connected service in a transcript.
struct McpAppRow: View {
    let page: McpAppPage
    @Environment(\.newestMcpApp) private var newest
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if let web = page.web {
                VStack(alignment: .leading, spacing: 0) {
                    McpAppWeb(web: web)
                        .frame(maxWidth: .infinity)
                        .frame(height: page.height)
                        .accessibilityLabel("\(page.view.service) の画面")
                    if let question = page.questions.first { confirm(question) }
                    Divider()
                    Text("\(page.view.service) が提供する画面")
                        .zoomedFont(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                }
                .clipShape(.rect(cornerRadius: page.bordered ? 14 : 0))
                .overlay {
                    if page.bordered {
                        RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.14))
                            .allowsHitTesting(false)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Button { Task { await open() } } label: {
                        Label(page.state == .opening ? "\(page.view.service) の画面を開いています…"
                              : "\(page.view.service) の画面を開く", systemImage: "macwindow")
                            .frame(minHeight: ChatLayout.target - 12)
                    }
                    .buttonStyle(.bordered)
                    .disabled(page.state == .opening)
                    if case .failed(let reason) = page.state {
                        Text(reason).zoomedFont(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task { if newest == page.view.id, page.state == .closed { await open() } }
        .onChange(of: scheme) { page.show(dark: scheme == .dark) }
    }

    private func open() async {
        page.openLink = { openURL($0) }
        await page.open(dark: scheme == .dark)
    }

    private func confirm(_ question: McpAppPage.Question) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(question.text).zoomedFont(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("やめる") { page.decide(question, false) }.buttonStyle(.bordered)
                Button(question.accept) { page.decide(question, true) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5))
    }
}

#if os(macOS)
private struct McpAppWeb: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
private struct McpAppWeb: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
