import SwiftUI

@main
struct TachyonAIApp: App {
    @StateObject private var app = AppState()
    @UIApplicationDelegateAdaptor private var system: PiRemoteAppDelegate

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let demo = PiRemoteDemo.shared {
                PiRemoteDemoView(demo: demo)
                    .onAppear { system.attach(demo.library) }
            } else {
                RootView(app: app, account: app.account)
                    .onAppear { system.attach(app.remote) }
            }
            #else
            RootView(app: app, account: app.account)
                .onAppear { system.attach(app.remote) }
            #endif
        }
    }
}

/// Everything the iOS app shares between screens.
@MainActor
final class AppState: ObservableObject {
    let account: Account
    let api: TachyonAPI
    let chat: ChatModel
    let dictation: Dictation
    let remote: PiRemoteLibrary

    init() {
        let auth = AuthService()
        let api = TachyonAPI(auth: auth)
        let chat = ChatModel(api: api)
        let account = Account(auth: auth)
        let remote = PiRemoteLibrary(api: api.piRemoteAPI)
        self.account = account
        self.api = api
        self.chat = chat
        self.remote = remote
        dictation = Dictation(auth: auth, api: api)
        account.onTenantChange = { [weak chat, weak remote] in
            // History and models belong to the previous tenant.
            chat?.resetForAccountChange()
            remote?.switchAccount()
            Task {
                await remote?.refresh()
                await chat?.refreshSessions()
                await chat?.refreshModels()
            }
        }
        account.onChange = { [weak chat, weak remote] in
            // A Bot library is bound to the credentials present at creation.
            chat?.resetForAccountChange()
            remote?.switchAccount()
        }
    }
}

private struct RootView: View {
    let app: AppState
    @ObservedObject var account: Account
    @State private var showingUpdates = false

    var body: some View {
        if account.isLoggedIn {
            ChatScreen(app: app, model: app.chat, dictation: app.dictation, remote: app.remote)
                .id(account.auth.contextID)
        } else {
            LoginView(account: account) { showingUpdates = true }
                .sheet(isPresented: $showingUpdates) {
                    NavigationStack {
                        AppUpdateView()
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("完了") { showingUpdates = false }
                                }
                            }
                    }
                }
        }
    }
}
