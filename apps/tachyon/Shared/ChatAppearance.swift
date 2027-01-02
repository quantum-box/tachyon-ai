import SwiftUI

/// A shared reading column. Keep the input and the transcript lined up, even
/// when the browser closes or an iPad window is expanded to full screen.
enum ChatLayout {
    static let columnWidth: CGFloat = 760
    #if os(macOS)
    static let sidebarWidth: CGFloat = 244
    static let workspaceWidth: CGFloat = 300
    static let inset: CGFloat = 20
    static let target: CGFloat = 32
    /// The margins of the screens in Workspace, and the symbols on their buttons.
    static let column: CGFloat = 16
    static let symbol: CGFloat = 14
    #else
    static let inset: CGFloat = 14
    static let target: CGFloat = 44
    static let column: CGFloat = 24
    static let symbol: CGFloat = 19
    #endif
    static var placeholder: Text { Text("メッセージを入力").foregroundColor(.primary.opacity(0.56)) }
    static let blue = Color(red: 0.14, green: 0.34, blue: 0.84)
}

struct ChatMark: View {
    let size: CGFloat

    private static let mark: Image = {
        #if SWIFT_PACKAGE
        // SwiftPM cannot reach into an asset catalog on every Xcode. The standalone
        // dev app has a copy of the PNG in its Resources; tests read the source file.
        let url = Bundle.main.url(forResource: "ChatMark", withExtension: "png")
            ?? URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Assets/Assets.xcassets/ChatMark.imageset/ChatMark.png")
        return NSImage(contentsOf: url).map(Image.init(nsImage:)) ?? Image(systemName: "sparkle")
        #else
        return Image(.chatMark)
        #endif
    }()

    var body: some View {
        Self.mark
            .resizable()
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: size * 0.26))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.26)
                    .strokeBorder(.white.opacity(0.16))
            }
            .accessibilityHidden(true)
    }
}

/// Keep the center calm for reading. Only the welcome screen has the stronger
/// wash of color. The four outer edges of the mesh always cover the window.
struct ChatBackdrop: View {
    var welcoming = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var phase

    private var dark: Bool { scheme == .dark }

    var body: some View {
        ZStack {
            if dark {
                Color(red: 0.063, green: 0.078, blue: 0.115)
            } else {
                Color(red: 0.978, green: 0.983, blue: 0.998)
            }
            if !reduceTransparency {
                #if os(macOS)
                if welcoming && !reduceMotion && phase == .active {
                    TimelineView(.animation(minimumInterval: 1 / 15)) { time in
                        mesh(offset: Float(sin(time.date.timeIntervalSinceReferenceDate / 7)) * 0.12)
                    }
                } else {
                    mesh(offset: 0)
                }
                #else
                mesh(offset: 0)
                #endif
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func mesh(offset: Float) -> some View {
        let amount = welcoming ? (dark ? 0.22 : 0.16) : (dark ? 0.06 : 0.045)
        return MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.52 + offset, 0], [1, 0],
                [0, 0.48], [0.5 - offset, 0.52], [1, 0.57],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: [
                .blue.opacity(amount), .indigo.opacity(amount * 0.6), .cyan.opacity(amount),
                .indigo.opacity(amount * 0.2), .clear, .blue.opacity(amount * 0.2),
                .clear, .clear, .indigo.opacity(amount * 0.3),
            ])
    }
}

/// A prompt is a starting point. Picking a different one replaces just the
/// unedited prompt, leaving any notes the user has already entered intact.
enum ChatStarter: CaseIterable, Identifiable {
    case plan, summarize, brainstorm

    var id: Self { self }

    var title: String {
        switch self {
        case .plan: return "今日のタスクを整理する"
        case .summarize: return "文章の要点をまとめる"
        case .brainstorm: return "アイデアを広げる"
        }
    }

    var prompt: String {
        switch self {
        case .plan: return "今日やることを、優先順位と所要時間の目安つきで整理してください。"
        case .summarize: return "次の文章の要点を3つにまとめてください。"
        case .brainstorm: return "次のテーマについて、切り口の違うアイデアを5つ提案してください。"
        }
    }

    func inserting(into draft: String) -> String {
        let previous = Self.allCases.first { draft.hasPrefix($0.prompt + "\n") }
        let notes = previous.map { String(draft.dropFirst($0.prompt.count + 1)) } ?? draft
        return prompt + "\n" + notes
    }

    var symbol: String {
        switch self {
        case .plan: return "checklist"
        case .summarize: return "doc.text"
        case .brainstorm: return "lightbulb"
        }
    }

    var color: Color {
        switch self {
        case .plan: return .blue
        case .summarize: return Color(red: 0.03, green: 0.59, blue: 0.62)
        case .brainstorm: return .indigo
        }
    }
}

struct ChatWelcome: View {
    let choose: (ChatStarter) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { geometry in
            // On a phone the keyboard can take more than half the available
            // height. Keep the editable examples in view before decoration.
            welcome(compact: geometry.size.height < (typeSize.isAccessibilitySize ? 510 : 380))
        }
    }

    private func welcome(compact: Bool) -> some View {
        ScrollView {
            VStack(spacing: typeSize.isAccessibilitySize ? 14 : 24) {
                if !compact {
                    ChatMark(size: typeSize.isAccessibilitySize ? 48 : 68)
                        .shadow(color: .blue.opacity(0.20), radius: 18, y: 8)
                    VStack(spacing: 8) {
                        Text("何から始めますか？")
                            .zoomedFont(.title, weight: .bold)
                            .accessibilityAddTraits(.isHeader)
                        #if os(macOS)
                        Text(Settings.chatOnly
                             ? "サイドバーから Bot を開くか、新しいチャットを始めましょう。"
                             : "fn キーを押しながら話すと、音声で入力できます。")
                            .zoomedFont(.callout)
                            .foregroundStyle(.primary.opacity(0.66))
                        #else
                        if !typeSize.isAccessibilitySize {
                            Text("マイクをタップすると、音声で入力できます。")
                                .font(.subheadline)
                                .foregroundStyle(.primary.opacity(0.66))
                        }
                        #endif
                    }
                    .multilineTextAlignment(.center)
                }
                VStack(spacing: 0) {
                    ForEach(ChatStarter.allCases) { starter in
                        if starter != ChatStarter.allCases.first {
                            Divider().padding(.leading, 60)
                        }
                        Button {
                            choose(starter)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: starter.symbol)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(starter.color)
                                    .frame(width: 32, height: 32)
                                    .background(starter.color.opacity(0.12), in: .rect(cornerRadius: 10))
                                Text(starter.title)
                                    .zoomedFont(.body, weight: .medium)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.down.left")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.primary.opacity(0.66))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(starter.title)
                        .accessibilityHint("入力欄に例文を挿入します。送信前に編集できます。")
                        .help(starter.prompt)
                    }
                }
                .background(.background.opacity(scheme == .dark ? 0.55 : 0.85), in: .rect(cornerRadius: 20))
                .overlay {
                    RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(0.09))
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.035), radius: 14, y: 5)
            }
            .frame(maxWidth: 380)
            .padding(.horizontal, ChatLayout.inset + 4)
            .padding(.vertical, compact || typeSize.isAccessibilitySize ? 12 : 24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(compact ? .always : .basedOnSize)
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
    }
}
