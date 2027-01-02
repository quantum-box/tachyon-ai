import AppKit
import SwiftUI

/// Workspace in the chat window. It uses the screens and the connection of the iPhone app:
/// this Mac adds itself, and another computer is added with a link of `pi-remote pair`.
@MainActor @Observable
final class MacWorkspace {
    let library: PiRemoteLibrary
    private(set) var state: WorkspaceState
    let dictation: Dictation?
    /// A scripted computer for looking at the screens.
    let scripted: Bool
    private(set) var phase = ScenePhase.active
    @ObservationIgnored private let api: TachyonAPI
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private weak var window: NSWindow?

    /// Whether the person can see Workspace now: not minimized, covered, or behind another app.
    var inView: Bool {
        shown && phase == .active && NSApp.isActive && window?.occlusionState.contains(.visible) == true
    }

    /// Whether the window shows Workspace instead of the chats.
    var shown = false {
        didSet {
            guard shown != oldValue else { return }
            library.presented = shown
            // The open conversation is still there when the person comes back.
            library.follow()
        }
    }

    init(auth: AuthService, api: TachyonAPI, dictates: Bool) {
        self.api = api
        dictation = dictates ? Dictation(auth: auth, api: api) : nil
        #if DEBUG
        if let demo = PiRemoteDemo.shared {
            library = demo.library
            scripted = true
            state = WorkspaceState()
            shown = true
            Task { await demo.start() }
            return
        }
        #endif
        scripted = false
        library = PiRemoteLibrary(offer: PiRemoteOffer.ofThisMac, api: api.piRemoteAPI)
        state = WorkspaceState(api: api.workspaceCloudAPI())
    }

    func switchAccount() {
        guard !scripted else { return }
        dictation?.cancel()
        library.switchAccount()
        state = WorkspaceState(api: api.workspaceCloudAPI())
        library.presented = shown
        Task { await library.refresh() }
    }

    func startSession() {
        guard library.unlocked else { return }
        state.prepare(library)
    }

    /// Nothing stays connected without the window, or while nobody can look at it.
    func watch(_ window: NSWindow) {
        self.window = window
        func follow(_ center: NotificationCenter, _ name: Notification.Name, _ object: Any?,
                    _ change: @escaping @MainActor (MacWorkspace) -> Void) {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { change(self) } }
            })
        }
        let system = NSWorkspace.shared.notificationCenter
        follow(.default, NSWindow.willCloseNotification, window) { $0.phase = .background }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            follow(system, name, nil) { $0.phase = .background }
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            follow(system, name, nil) { [weak window] in if window?.isVisible == true { $0.phase = .active } }
        }
    }

    func windowOpened() { phase = .active }
}

/// The list of Workspace in place of the conversation list.
struct WorkspaceSidebar: View {
    let workspace: MacWorkspace

    var body: some View {
        Group {
            if workspace.library.signedIn && workspace.library.unlocked {
                WorkspaceHome(library: workspace.library, workspace: workspace.state, voiceEnabled: workspace.dictation != nil)
            } else {
                Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(HomeStyle.ink)
        .piRemotePrivate()
    }
}

/// The open conversation of Workspace. It also does what Workspace does as a whole.
struct WorkspacePane: View {
    let workspace: MacWorkspace

    private var library: PiRemoteLibrary { workspace.library }

    var body: some View {
        Group {
            if !library.signedIn { WorkspaceSignedOut() }
            else if !library.unlocked { PiRemoteLock(library: library) }
            else {
                switch library.path.last {
                case nil, .mac: start
                default: WorkspaceDetail(library: library, workspace: workspace.state, dictation: workspace.dictation)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(HomeStyle.ink)
        .background { HomeStyle.paper.ignoresSafeArea() }
        .piRemotePrivate()
        .navigationTitle("Workspace")
        .navigationSubtitle("")
        .workspaceLife(library, workspace.state, workspace.dictation)
        // Drafts and the cloud belong to an account.
        .id(ObjectIdentifier(workspace.state))
    }

    @ViewBuilder private var start: some View {
        if library.macs.isEmpty && library.enabled {
            ContentUnavailableView {
                Label("コンピュータを追加", systemImage: "laptopcomputer")
            } description: {
                Text("この Mac を登録すると、Claude Code・Codex・pi などの会話がここに並びます。")
            } actions: {
                Button("コンピュータを追加") { workspace.state.pairing = true }.buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView {
                Label("何を頼みますか？", systemImage: "terminal")
            } description: {
                Text("左の一覧から会話を選ぶか、新しく作業を依頼してください。")
            } actions: {
                Button("作業を依頼する", action: workspace.startSession).buttonStyle(.borderedProminent)
            }
        }
    }
}
