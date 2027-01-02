import SwiftUI

extension String {
    var mobileModelName: String {
        let name = hasPrefix("Claude ") ? String(dropFirst(7)) : self
        return name.replacingOccurrences(of: "Anthropic: Claude ", with: "")
    }
}

enum HomeTab: Hashable {
    case bot, chat, workspace
}

enum HomeStyle {
    #if os(iOS)
    static let paper = Color(uiColor: .systemBackground)
    static let fill = Color(uiColor: .systemGray6)
    static let panel = Color(light: .init(red: 0.965, green: 0.965, blue: 0.975, alpha: 1), dark: .secondarySystemBackground)
    #else
    static let paper = Color(nsColor: .textBackgroundColor)
    static let fill = Color(nsColor: .quaternarySystemFill)
    static let panel = Color(nsColor: .quinarySystemFill)
    #endif
    #if os(iOS)
    static let ink = Color(light: .init(red: 0.08, green: 0.08, blue: 0.09, alpha: 1), dark: .white)
    /// The color of the button that sends.
    static let send = ink
    /// Whether the controls of a composer stay when nobody writes in it.
    static let controlsStay = false
    #else
    static let ink = Color(nsColor: .labelColor)
    static let send = Color.accentColor
    static let controlsStay = true
    #endif
    #if os(iOS)
    static let chip = Color(uiColor: .systemGray5)
    #else
    static let chip = fill
    #endif
    static let line = Color.primary.opacity(0.085)
    #if os(iOS)
    static let link = Color(uiColor: .link)
    #else
    static let link = Color(nsColor: .linkColor)
    #endif
    #if os(iOS)
    static let muted = Color(light: .init(red: 0.41, green: 0.42, blue: 0.46, alpha: 1), dark: .lightGray)
    #else
    static let muted = Color(nsColor: .secondaryLabelColor)
    #endif
}

#if os(macOS)
/// Where a button of Workspace is. A Mac draws it differently in each place.
enum HomePlace {
    case content, toolbar, sheet
}

extension EnvironmentValues {
    @Entry var homePlace = HomePlace.content
    /// Whether the screen is a sheet, which has no toolbar of a window.
    @Entry var homeSheet = false
}
#endif

extension View {
    func homeColumn(inset: CGFloat = ChatLayout.column) -> some View {
        frame(maxWidth: ChatLayout.columnWidth)
            .padding(.horizontal, inset)
            .frame(maxWidth: .infinity)
    }

    /// Let the system sample the content behind the controls, including its
    /// own response to Increase Contrast and Reduce Transparency.
    func homeSurface(_ radius: CGFloat = 30) -> some View {
        #if os(iOS)
        glassEffect(.regular, in: .rect(cornerRadius: radius))
        #else
        glassEffect(.regular, in: .rect(cornerRadius: 18))
        #endif
    }
}

/// Reflow the same text field and controls so keyboard focus, file pickers
/// and dictation survive the change between one row and two.
struct HomeComposerRows<Field: View, Controls: View>: View {
    let focused: Bool
    let twoActions: Bool
    @ViewBuilder let field: () -> Field
    @ViewBuilder let controls: () -> Controls
    #if os(macOS)
    private static var text: CGFloat { 6 }
    #else
    private static var text: CGFloat { 10 }
    #endif

    var body: some View {
        let focused = focused || HomeStyle.controlsStay
        let layout = focused ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(ZStackLayout())
        layout {
            field()
                .frame(maxWidth: .infinity, minHeight: ChatLayout.target, alignment: .leading)
                .padding(.leading, focused ? Self.text : ChatLayout.target + 4)
                .padding(.trailing, focused ? Self.text : (twoActions ? 2 : 1) * (ChatLayout.target + 2))
            HStack(spacing: 2) { controls() }
        }
        .padding(focused ? 8 : 5)
    }
}

/// Matches the Bot tab and the default Bot avatar at any display scale.
struct BotGlyph: View {
    var filled = false

    #if os(iOS)
    // A system tab item needs a template image. Cache the two vector variants
    // so tab changes don't rasterize a new icon.
    static let outline = tabIcon(filled: false)
    static let selected = tabIcon(filled: true)

    private static func tabIcon(filled: Bool) -> UIImage {
        let renderer = ImageRenderer(content: BotGlyph(filled: filled).frame(width: 30, height: 24))
        renderer.scale = 3
        return (renderer.uiImage ?? UIImage(systemName: "bubble.left") ?? UIImage()).withRenderingMode(.alwaysTemplate)
    }
    #endif

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 30, size.height / 24)
            context.scaleBy(x: scale, y: scale)
            let head = Path(roundedRect: CGRect(x: 5, y: 6, width: 20, height: 14), cornerRadius: 5)
            let color = GraphicsContext.Shading.foreground
            if filled { context.fill(head, with: color) }
            context.stroke(head, with: color, lineWidth: 2)
            var lines = Path()
            for (x, y, length): (CGFloat, CGFloat, CGFloat) in [(15, 2, 4), (1, 11, 4), (29, 11, 4)] {
                lines.move(to: CGPoint(x: x, y: y))
                lines.addLine(to: CGPoint(x: x, y: y + length))
            }
            context.stroke(lines, with: color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            context.fill(Path(ellipseIn: CGRect(x: 13, y: 0, width: 4, height: 4)), with: color)
            if filled { context.blendMode = .destinationOut }
            for x: CGFloat in [10, 17] {
                context.fill(Path(ellipseIn: CGRect(x: x, y: 11.5, width: 3, height: 3)),
                             with: color)
            }
        }
    }
}

struct HomeIcon: View {
    let symbol: String
    var size: CGFloat = ChatLayout.symbol
    var surrounded = true

    #if os(macOS)
    @Environment(\.homePlace) private var place

    var body: some View {
        if place == .toolbar { Image(systemName: symbol) } else {
            Image(systemName: symbol).font(.system(size: ChatLayout.symbol))
                .frame(width: ChatLayout.target, height: ChatLayout.target)
                .contentShape(Rectangle())
        }
    }
    #else
    var body: some View {
        Group {
            if symbol == "line.3.horizontal" {
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().frame(width: 21, height: 2.3)
                    Capsule().frame(width: 14, height: 2.3)
                }
            } else {
                Image(systemName: symbol).font(.system(size: size, weight: .medium))
            }
        }
        .frame(width: ChatLayout.target, height: ChatLayout.target)
        .contentShape(Circle())
        .glassEffect(surrounded ? .regular.interactive() : .identity, in: .circle)
    }
    #endif
}

/// Leads from a conversation to the list. A window shows both next to each other.
struct HomeBack: View {
    let action: () -> Void

    var body: some View {
        #if os(iOS)
        HomeButton(title: "Workspace に戻る", symbol: "chevron.left", action: action)
        #else
        EmptyView()
        #endif
    }
}

struct HomeButton: View {
    let title: String
    let symbol: String
    var surrounded = true
    let action: () -> Void

    #if os(macOS)
    @Environment(\.homePlace) private var place

    var body: some View {
        switch place {
        case .toolbar: Button(title, systemImage: symbol, action: action).help(title)
        case .sheet: Button(title, action: action)
        case .content:
            Button(action: action) { HomeIcon(symbol: symbol) }
                .buttonStyle(.borderless).help(title).accessibilityLabel(title)
        }
    }
    #else
    var body: some View {
        Button(action: action) { HomeIcon(symbol: symbol, surrounded: surrounded) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
    }
    #endif
}

/// The title stays centered even without an action, and makes room for a second one.
struct HomeHeader<Leading: View, Trailing: View>: View {
    let title: String
    var subtitle: String?
    /// Work in a worktree, marked as in the list.
    var worktree = false
    var openSubtitle: (() -> Void)?
    var trailingButtons = 1
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing
    #if os(macOS)
    @Environment(\.homeSheet) private var inSheet

    /// The title and the buttons go to the toolbar of the window.
    var body: some View {
        if inSheet {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                leading().keyboardShortcut(.cancelAction)
                trailing()
            }
            .environment(\.homePlace, .sheet)
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
        } else {
            Color.clear.frame(height: 0).accessibilityHidden(true)
                .navigationTitle(title)
                .navigationSubtitle((subtitle ?? "") + (worktree ? " · worktree" : ""))
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) { leading().environment(\.homePlace, .toolbar) }
                    ToolbarItemGroup(placement: .primaryAction) { trailing().environment(\.homePlace, .toolbar) }
                }
        }
    }
    #else
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            header
        }
        .homeColumn(inset: 20)
        .padding(.bottom, 8)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: ChatLayout.target, height: ChatLayout.target).overlay { leading() }
            VStack(spacing: 3) {
                Text(title).font(.system(subtitle == nil ? .headline : .callout, weight: .bold))
                    .lineLimit(1).truncationMode(.tail).accessibilityAddTraits(.isHeader)
                    .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.7 : 1)
                if let subtitle {
                    HStack(spacing: 4) {
                        Text(subtitle).lineLimit(1)
                        if worktree { WorktreeMark() }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            // Between two buttons the largest sizes would leave a few letters, so they stop here as in a system bar.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .frame(maxWidth: .infinity, minHeight: ChatLayout.target)
            .contentShape(Rectangle())
            .onTapGesture { openSubtitle?() }
            .accessibilityAddTraits(openSubtitle == nil ? [] : .isButton)
            HStack(spacing: 8) { trailing() }
                .frame(width: CGFloat(trailingButtons) * (ChatLayout.target + 8) - 8, height: ChatLayout.target)
        }
    }
    #endif
}

extension View {
    /// Keeps a title readable over text that scrolls beneath it. The system's
    /// soft edge alone leaves that text legible behind the title.
    func homeTitleBackdrop() -> some View {
        #if os(macOS)
        self
        #else
        background {
            LinearGradient(stops: [.init(color: HomeStyle.paper.opacity(0.94), location: 0),
                                   .init(color: HomeStyle.paper.opacity(0.94), location: 0.78),
                                   .init(color: HomeStyle.paper.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .padding(.bottom, -14)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        }
        #endif
    }
}

/// Says that a session works in a worktree, whose own name would say nothing.
struct WorktreeMark: View {
    var body: some View {
        Image(systemName: "arrow.triangle.branch").imageScale(.small).foregroundStyle(.secondary)
            .accessibilityLabel("worktree")
    }
}

struct HomeSearch: View {
    let placeholder: String
    @Binding var query: String
    var focus: FocusState<Bool>.Binding? = nil
    @FocusState private var localFocus: Bool

    #if os(macOS)
    var body: some View {
        TextField(placeholder, text: $query, prompt: Text(placeholder))
            .textFieldStyle(.roundedBorder)
            .focused(focus ?? $localFocus)
            .literalInput()
    }
    #else
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(placeholder, text: $query, prompt: Text(placeholder).foregroundColor(HomeStyle.muted))
                .textFieldStyle(.plain)
                .focused(focus ?? $localFocus)
                .submitLabel(.search)
                .literalInput()
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 32, height: ChatLayout.target)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("検索をクリア")
            }
        }
        .padding(.leading, 15)
        .padding(.trailing, 8)
        .frame(minHeight: ChatLayout.target)
        .background(HomeStyle.fill, in: .capsule)
    }
    #endif
}

struct HomeAction: View {
    let title: String
    var symbol: String?
    var color: Color = HomeStyle.ink
    var foreground: Color = HomeStyle.paper
    var busy = false
    let action: () -> Void
    #if os(macOS)
    /// A push button of the system, as wide as its title needs.
    var body: some View {
        Group {
            if color == HomeStyle.ink || color == .blue {
                Button(action: action) { label }.buttonStyle(.borderedProminent)
            } else {
                Button(role: foreground == .red ? .destructive : nil, action: action) { label }.buttonStyle(.bordered)
            }
        }
        .controlSize(.large)
        .disabled(busy)
    }

    private var label: some View {
        HStack(spacing: 6) {
            if busy { ProgressView().controlSize(.small) }
            else if let symbol { Image(systemName: symbol) }
            Text(title)
        }
        .padding(.horizontal, 8)
    }
    #else
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let showIcon = busy || (symbol != nil && !typeSize.isAccessibilitySize)
        Button(action: action) {
            Text(title)
                .font(.callout.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, showIcon ? 44 : 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 54)
                .overlay(alignment: .leading) {
                    Group {
                        if busy { ProgressView().tint(foreground) }
                        else if let symbol, showIcon { Image(systemName: symbol).font(.title3) }
                    }
                    .padding(.leading, 17)
                }
                .foregroundStyle(foreground)
                .contentShape(Capsule())
                .glassEffect(color == HomeStyle.fill ? .regular.interactive() : .regular.tint(color).interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .opacity(enabled || busy ? 1 : 0.58)
    }
    #endif
}

struct HomeRow: View {
    let symbol: String
    let title: String
    var detail: String?
    var chevron = true
    #if os(macOS)
    private static let height: CGFloat = 36
    #else
    private static let height: CGFloat = 60
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: symbol).font(Self.height < 60 ? .body : .title3)
                .foregroundStyle(.primary.opacity(0.75))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 30)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.body)
                    if let detail { Text(detail).font(.subheadline).foregroundStyle(HomeStyle.muted) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
            } else {
                Text(title).font(.body).layoutPriority(1)
                Spacer(minLength: 0)
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(HomeStyle.muted)
                        .lineLimit(2).multilineTextAlignment(.trailing)
                }
            }
            if chevron {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(HomeStyle.ink)
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct HomeBubble: View {
    let text: String

    var body: some View {
        Text(MarkdownInline.linked(text)).textSelection(.enabled)
            #if os(macOS)
            .lineSpacing(3)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(HomeStyle.fill, in: .rect(cornerRadius: 15))
            #else
            .lineSpacing(5)
            .padding(.horizontal, 17)
            .padding(.vertical, 13)
            .background(HomeStyle.fill, in: .rect(cornerRadius: 23))
            #endif
            .padding(.leading, 36)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct HomeChoice: View {
    let title: String
    var filled = true
    #if os(macOS)
    var body: some View {
        HStack(spacing: 4) {
            Text(title).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, ChatLayout.choice)
        .frame(minHeight: ChatLayout.target)
        .contentShape(Rectangle())
    }
    #else
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 6) {
            if typeSize.isAccessibilitySize && filled {
                Image(systemName: "sparkles").font(.system(size: 21)).accessibilityLabel("モデル \(title)")
            } else {
                Text(title).lineLimit(1).minimumScaleFactor(0.82).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .font(.subheadline.weight(.medium))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(HomeStyle.ink)
        .padding(.horizontal, filled ? 11 : 5)
        .frame(minHeight: 38)
        .background(filled ? HomeStyle.fill : .clear, in: Capsule())
        .frame(minHeight: ChatLayout.target)
        .contentShape(Rectangle())
    }
    #endif
}

/// Light that runs through gray text again and again, to say that something is being worked on.
struct Shine: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let period = 2.0
    private static let band = 0.7

    func body(content: Content) -> some View {
        let moves = active && !reduceMotion
        // Darker than it stands, so that the light is easy to see.
        content.foregroundStyle(.secondary).opacity(moves ? 0.7 : 1).overlay {
            if moves {
                // The clock moves it, and not an animation that repeats: that one would also
                // take along the row whenever the list lays it out again.
                TimelineView(.animation(minimumInterval: 1 / 30)) { time in
                    let phase = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period
                    let start = phase * (1 + Self.band) - Self.band
                    LinearGradient(colors: [HomeStyle.ink.opacity(0), HomeStyle.ink, HomeStyle.ink.opacity(0)],
                                   startPoint: UnitPoint(x: start, y: 0.5), endPoint: UnitPoint(x: start + Self.band, y: 0.5))
                }
                .mask { content.foregroundStyle(.black) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}
