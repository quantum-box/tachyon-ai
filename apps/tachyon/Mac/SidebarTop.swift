import SwiftUI

/// Switches what the sidebar lists: as wide as the lines under it and without a color of
/// its own, so that only the open conversation stands out.
struct SidebarTabs: View {
    @Binding var workspace: Bool
    @Environment(\.colorScheme) private var scheme
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            tab("チャット", false)
            tab("Workspace", true)
        }
        .padding(2)
        .background(.quaternary.opacity(0.7), in: Capsule())
        .accessibilityRepresentation {
            Picker("表示", selection: $workspace) {
                Text("チャット").tag(false)
                Text("Workspace").tag(true)
            }
            .pickerStyle(.segmented)
        }
    }

    private func tab(_ title: String, _ value: Bool) -> some View {
        let selected = workspace == value
        return Button { withAnimation(.snappy(duration: 0.2)) { workspace = value } } label: {
            Text(title).lineLimit(1)
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? .primary : .secondary)
                .frame(maxWidth: .infinity, minHeight: 24)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background {
            if selected {
                Capsule().fill(scheme == .dark ? Color.white.opacity(0.18) : .white)
                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.12), radius: 1.5, y: 0.5)
                    .matchedGeometryEffect(id: "selected", in: space)
            }
        }
    }
}

extension View {
    /// The search field of a sidebar. `searchable` would put it above the tabs, which
    /// choose what it searches.
    func sidebarSearch(_ text: Binding<String>, prompt: String) -> some View {
        safeAreaBar(edge: .top, spacing: 0) {
            SystemSearchField(text: text, prompt: prompt)
                .padding(.horizontal, 10).padding(.bottom, 8)
        }
    }
}

private struct SystemSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSearchField {
        let field = QuietSearchField()
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.changed = { text = $0 }
        field.placeholderString = prompt
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var changed: (String) -> Void = { _ in }

        // Also sent by the field's own clear button and by Escape.
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            // Text that an input method still composes is not replaced while it is typed,
            // because what comes back equals what the field shows.
            changed(field.stringValue)
        }
    }
}

/// Does not take the keyboard by itself when a window or a tab opens: that belongs to
/// the message field or the list. A click or Tab reaches it as usual.
private final class QuietSearchField: NSSearchField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        refusesFirstResponder = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.refusesFirstResponder = false
        }
    }
}
