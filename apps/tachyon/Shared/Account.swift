import SwiftUI

/// Who is signed in, and the sign-in flow, as something views can observe.
@MainActor
final class Account: ObservableObject {
    let auth: AuthService

    @Published private(set) var isLoggedIn: Bool
    @Published private(set) var isLoggingIn = false
    @Published var loginError: String?

    /// The tenants the signed-in user belongs to.
    @Published private(set) var tenants: [Tenant] = []
    @Published private(set) var tenantID: String?

    /// Called after signing in or out.
    var onChange: (() -> Void)?
    /// Called after switching to another tenant: everything on screen belongs to the old one.
    var onTenantChange: (() -> Void)?

    /// False when config.json pins the tenant.
    var canChooseTenant: Bool { !auth.tenantIsPinned }

    func refreshTenants() async {
        tenantID = auth.tenantID
        guard isLoggedIn, let list = try? await auth.tenants() else { return }
        tenants = list
    }

    func selectTenant(_ id: String) {
        guard id != tenantID, canChooseTenant else { return }
        auth.selectTenant(id)
        tenantID = auth.tenantID
        onTenantChange?()
    }

    init(auth: AuthService) {
        self.auth = auth
        isLoggedIn = auth.isLoggedIn
        tenantID = auth.tenantID
    }

    /// Opens the sign-in window. Only ever started by the user pressing a button.
    func login() {
        guard !isLoggingIn else { return }
        isLoggingIn = true
        loginError = nil
        Task {
            do {
                try await auth.login()
            } catch AuthService.AuthError.cancelled {
                // The user closed the sign-in window; nothing to report.
            } catch {
                loginError = error.localizedDescription
            }
            isLoggingIn = false
            isLoggedIn = auth.isLoggedIn
            tenantID = auth.tenantID
            onChange?()
            await refreshTenants()
        }
    }

    func logout() {
        auth.logout()
        isLoggedIn = false
        tenants = []
        tenantID = nil
        onChange?()
    }
}

/// The screen shown while signed out: what the app is, and a button to sign in.
struct LoginView: View {
    @ObservedObject var account: Account
    let checkForUpdates: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                ChatMark(size: 80)
                    #if os(iOS)
                    .shadow(color: .blue.opacity(0.2), radius: 16, y: 8)
                    #endif
                VStack(spacing: 8) {
                    Text("Tachyon AI")
                        .font(.largeTitle.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("チャットを始めるには、Tachyon にログインしてください。")
                        .foregroundStyle(.primary.opacity(0.68))
                }
                if let error = account.loginError {
                    ComposerNotice(text: error) { account.loginError = nil }
                }

                Button(action: account.login) {
                    HStack {
                        if account.isLoggingIn { ProgressView().controlSize(.small) }
                        Text(account.isLoggingIn ? "ログイン中…" : "ログイン")
                            .fontWeight(.semibold)
                    }
                    #if os(iOS)
                    .frame(maxWidth: .infinity, minHeight: 30)
                    #else
                    .frame(minWidth: 120)
                    #endif
                }
                #if os(iOS)
                .buttonStyle(.glassProminent)
                #else
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                #endif
                .controlSize(.large)
                .disabled(account.isLoggingIn)

                Button(action: checkForUpdates) {
                    Text("アップデートを確認")
                        .frame(minHeight: ChatLayout.target)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(.tint)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 320)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .background { ChatBackdrop(welcoming: true) }
    }
}
