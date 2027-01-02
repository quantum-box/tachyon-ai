import SwiftUI

/// Shared shape and spacing, with a platform-specific editor and controls.
struct ChatComposer<Editor: View, Controls: View>: View {
    @ObservedObject var model: ChatModel
    let focused: Bool
    @ViewBuilder let editor: () -> Editor
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AttachmentChips(model: model)
            editor()
                .padding(.horizontal, 6)
                .padding(.top, 4)
            HStack(spacing: 6) {
                AttachmentButton(model: model)
                controls()
            }
        }
        .modifier(ComposerPanel(focused: focused))
    }
}

/// The glass panel around a message field, at the bottom of the reading column.
struct ComposerPanel: ViewModifier {
    let focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    #if os(macOS)
    private let panel = RoundedRectangle(cornerRadius: 18)
    private static let margin: CGFloat = 8
    #else
    private let panel = RoundedRectangle(cornerRadius: 24)
    private static let margin: CGFloat = 12
    #endif

    func body(content: Content) -> some View {
        content
            .padding(Self.margin)
            #if os(macOS)
            .glassEffect(.regular, in: panel)
            #else
            .background {
                if reduceTransparency {
                    panel.fill(.background)
                } else {
                    panel.fill(.background.opacity(scheme == .dark ? 0.4 : 0.78))
                        .glassEffect(.regular, in: panel)
                }
            }
            .overlay {
                panel.strokeBorder(focused ? Color.accentColor.opacity(0.56) : .primary.opacity(0.09),
                                   lineWidth: focused ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.06), radius: 14, y: 4)
            #endif
            .frame(maxWidth: ChatLayout.columnWidth)
            .padding(.horizontal, ChatLayout.inset)
            .padding(.top, 6)
            #if os(macOS)
            .padding(.bottom, 14)
            #else
            .padding(.bottom, 8)
            #endif
            .frame(maxWidth: .infinity)
    }
}

struct SendButton: View {
    @ObservedObject var model: ChatModel
    var inputReady = true
    var didSend: () -> Void = {}

    private var enabled: Bool { model.isRunning || (model.canSend && inputReady) }
    private var title: String {
        if model.sending { return "送信を中止" }
        return model.isRunning ? "生成を停止" : "送信"
    }

    var body: some View {
        Button {
            if model.isRunning {
                model.stop()
            } else {
                model.send()
                didSend()
            }
        } label: {
            Image(systemName: model.isRunning ? "stop.fill" : "arrow.up")
                .font(.system(size: ChatLayout.target * 0.45, weight: .bold))
                .foregroundStyle(enabled ? Color.white : .primary.opacity(0.68))
                .frame(width: ChatLayout.target, height: ChatLayout.target)
                .background(enabled ? (model.isRunning ? Color.red : ChatLayout.blue) : Color.primary.opacity(0.1),
                            in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
        .help(title)
    }
}

/// Keep recoverable problems by the input that can fix them.
struct ComposerNotice: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(text)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.callout)
                    .frame(width: ChatLayout.target, height: ChatLayout.target)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("エラーを閉じる")
        }
        .padding(.leading, 10)
        .background(.orange.opacity(0.1), in: .rect(cornerRadius: 12))
    }
}
