import SwiftUI

enum BotSymbol: String, CaseIterable {
    case calendar, code, search, pen, support, stack, note, bot

    var icon: String {
        switch self {
        case .calendar: "calendar.badge.checkmark"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .search: "magnifyingglass"
        case .pen: "pencil"
        case .support: "headphones"
        case .stack: "square.3.layers.3d"
        case .note: "note.text"
        case .bot: "bubble.left"
        }
    }

    var label: String {
        switch self {
        case .calendar: "カレンダー"
        case .code: "開発"
        case .search: "検索"
        case .pen: "執筆"
        case .support: "サポート"
        case .stack: "チーム"
        case .note: "ノート"
        case .bot: "Bot"
        }
    }

    var color: Color {
        switch self {
        case .calendar: Self.tint(0x235FD6)
        case .code: Self.tint(0x107559)
        case .search, .note: Self.tint(0x7854CD)
        case .pen: Self.tint(0xB26010)
        case .support: Self.tint(0x116886)
        case .stack: Self.tint(0xC44B54)
        case .bot: .secondary
        }
    }

    private static func tint(_ value: Int) -> Color {
        func color(_ dark: Bool) -> (CGFloat, CGFloat, CGFloat) {
            func channel(_ shift: Int) -> CGFloat {
                let base = CGFloat((value >> shift) & 255) / 255
                return dark ? 0.52 + 0.48 * base : base
            }
            return (channel(16), channel(8), channel(0))
        }
        let (light, dark) = (color(false), color(true))
        return Color(light: .init(red: light.0, green: light.1, blue: light.2, alpha: 1),
                     dark: .init(red: dark.0, green: dark.1, blue: dark.2, alpha: 1))
    }

    static func suggested(_ title: String) -> Self {
        if title.contains("秘書") || title.contains("予定") { return .calendar }
        if title.contains("開発") || title.contains("コード") { return .code }
        if title.contains("検索") || title.contains("リサーチ") { return .search }
        if title.contains("文章") || title.contains("ライティング") { return .pen }
        if title.contains("ヘルプ") || title.contains("サポート") { return .support }
        if title.contains("チーム") { return .stack }
        if title.contains("議事録") || title.contains("メモ") { return .note }
        return .bot
    }
}

/// The Bot definition API has no avatar field. Store only the chosen glyph
/// under the signed-in account's opaque scope, never the name or instructions.
@Observable @MainActor
final class BotIcons {
    private let key: String?
    private var icons: [String: String]
    var created: String?

    init(scope: String?) {
        key = scope.map { "mobileBotIcons." + $0 }
        icons = key.flatMap { UserDefaults.standard.dictionary(forKey: $0) as? [String: String] } ?? [:]
    }

    func value(_ bot: BotInfo) -> BotSymbol {
        icons[bot.id].flatMap(BotSymbol.init) ?? .suggested(bot.name)
    }

    func set(_ icon: BotSymbol?, for id: String) {
        icons[id] = icon?.rawValue
        if let key { UserDefaults.standard.set(icons, forKey: key) }
    }
}

struct BotAvatar: View {
    let icon: BotSymbol
    var size: CGFloat = 52

    var body: some View {
        Group {
            if icon == .bot { BotGlyph().frame(width: min(size * 0.60, 35), height: min(size * 0.48, 28)) }
            else { Image(systemName: icon.icon).font(.system(size: min(size * 0.47, 26), weight: .medium)) }
        }
        .foregroundStyle(icon.color)
        .frame(width: size, height: size)
        .background(icon.color.opacity(0.12), in: Circle())
        .accessibilityHidden(true)
    }
}
