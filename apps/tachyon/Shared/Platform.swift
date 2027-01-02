import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// What the texts of Workspace call the device that the app runs on.
enum ThisDevice {
    #if os(iOS)
    static let word = "iPhone"
    static let passcode = "パスコード"
    static let proof = "Face IDなど"
    /// How a computer is added here.
    static let code = " QR コード"
    static let readCode = "読み取って"
    static let readAgain = "もう一度読み取る"
    /// How to open the menu of a row.
    static let hold = "長押し"
    static var notificationSettings: URL? { URL(string: UIApplication.openNotificationSettingsURLString) }
    @MainActor static var name: String { UIDevice.current.name }
    #else
    static let word = "Mac"
    static let passcode = "パスワード"
    static let proof = "Touch IDかパスワード"
    static let code = "リンク"
    static let readCode = "貼り付けて"
    static let readAgain = "リンクを貼り直す"
    static let hold = "右クリック"
    static var notificationSettings: URL? { URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") }
    @MainActor static var name: String { Host.current().localizedName ?? word }
    #endif
}

/// The screens of Workspace are the same on every device. What only one system has is named here.
extension View {
    @ViewBuilder func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// For names of branches, links and folders.
    func literalInput() -> some View {
        #if os(iOS)
        autocorrectionDisabled().textInputAutocapitalization(.never)
        #else
        autocorrectionDisabled()
        #endif
    }

    /// Covers the screen of a phone. A window has a sheet for that.
    func homeCover<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                  @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented, onDismiss: onDismiss, content: content)
        #else
        sheet(isPresented: isPresented, onDismiss: onDismiss) { content().homeSheetSize() }
        #endif
    }

    func homeCover<Item: Identifiable, Content: View>(item: Binding<Item?>,
                                                      @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        #if os(iOS)
        fullScreenCover(item: item, content: content)
        #else
        sheet(item: item) { content($0).homeSheetSize() }
        #endif
    }

    /// A sheet of a window takes the size of its content, which would be a few lines here.
    @ViewBuilder func homeSheetSize() -> some View {
        #if os(iOS)
        self
        #else
        frame(minWidth: 480, idealWidth: 640, minHeight: 440, idealHeight: 620)
            .padding(.top, 12)
            .environment(\.homeSheet, true)
        #endif
    }
}

extension View {
    /// Draws the label of a menu as it is. A menu of a window shows a system button instead.
    @ViewBuilder func plainMenu() -> some View {
        #if os(iOS)
        self
        #else
        modifier(PlainMenu())
        #endif
    }

    /// A row of a list that can be chosen. In a window it would be drawn as a button.
    @ViewBuilder func rowButton() -> some View {
        #if os(iOS)
        self
        #else
        buttonStyle(.plain)
        #endif
    }

    /// Return sends with a keyboard of a Mac, and Option-Return makes a new line.
    @ViewBuilder func sendsOnReturn(_ send: @escaping () -> Void) -> some View {
        #if os(iOS)
        self
        #else
        onSubmit(send)
        #endif
    }
}

#if os(macOS)
private struct PlainMenu: ViewModifier {
    @Environment(\.homePlace) private var place

    func body(content: Content) -> some View {
        // A toolbar draws its own buttons.
        if place == .toolbar { content.menuIndicator(.hidden) }
        else { content.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden) }
    }
}

extension Color {
    /// A color for each appearance.
    init(light: NSColor, dark: NSColor) {
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
}
#else
extension Color {
    init(light: UIColor, dark: UIColor) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}
#endif
