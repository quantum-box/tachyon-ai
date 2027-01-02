import SwiftUI

struct SettingsScreen: View {
    let app: AppState
    @ObservedObject var model: ChatModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Preferences.cleanupModeKey) private var cleanupMode = CleanupMode.fast
    @State private var choosing = false
    @State private var logout = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HomeHeader(title: "設定") {
                    HomeButton(title: "閉じる", symbol: "xmark") { dismiss() }
                } trailing: { EmptyView() }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        TenantMenu(account: app.account).padding(.top, 32)
                        section("チャット")
                        Button { choosing = true } label: {
                            HomeRow(symbol: "sparkle", title: "チャットのモデル", detail: model.selectedModelName.mobileModelName)
                        }
                        Divider().padding(.leading, 44)
                        NavigationLink { Form { UsagePane(model: model) }.navigationTitle("使用量") } label: {
                            HomeRow(symbol: "chart.bar", title: "使用量")
                        }
                        section("音声入力")
                        NavigationLink {
                            Form {
                                Section {
                                    Picker("文字起こしの整形", selection: $cleanupMode) {
                                        ForEach(CleanupMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                                    }.pickerStyle(.inline)
                                } footer: {
                                    Text("高速では「えーと」「あのー」などを端末内で取り除きます。高精度では AI が言い直しや句読点も直します。処理に時間がかかり、利用料が発生します。")
                                }
                            }.navigationTitle("文字起こしの整形")
                        } label: {
                            HomeRow(symbol: "waveform", title: "文字起こしの整形", detail: cleanupMode.title)
                        }
                        Divider().padding(.leading, 44)
                        NavigationLink { Form { HistoryPane() }.navigationTitle("音声入力の履歴") } label: {
                            HomeRow(symbol: "clock.arrow.circlepath", title: "音声入力の履歴")
                        }
                        Divider().padding(.leading, 44)
                        NavigationLink { Form { VocabularyPane() }.navigationTitle("用語辞書") } label: {
                            HomeRow(symbol: "book", title: "用語辞書")
                        }
                        Divider().padding(.leading, 44)
                        NavigationLink { Form { BackgroundPane() }.navigationTitle("背景情報") } label: {
                            HomeRow(symbol: "note.text", title: "背景情報")
                        }
                        if app.remote.signedIn {
                            section("Workspace")
                            NavigationLink { WorkspaceLockPane(library: app.remote) } label: {
                                HomeRow(symbol: "faceid", title: "開く時の本人確認",
                                        detail: app.remote.asksOwner ? "8時間に1回" : "オフ")
                            }
                            Divider().padding(.leading, 44)
                            NavigationLink { PiRemoteModelsPane(shelf: app.remote.modelShelf) } label: {
                                HomeRow(symbol: "eye", title: "表示するモデル")
                            }
                        }
                        section("アプリ")
                        NavigationLink { AppUpdateView().navigationBarTitleDisplayMode(.inline) } label: {
                            HomeRow(symbol: "arrow.clockwise", title: "アップデートを確認", detail: AppUpdates.Installed.current.version)
                        }
                        Button("ログアウト", role: .destructive) { logout = true }
                            .foregroundStyle(.red).frame(minHeight: 50).padding(.top, 18)
                    }
                    .buttonStyle(.plain).homeColumn().padding(.bottom, 16)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .homeSwipeBack { dismiss() }
            .sheet(isPresented: $choosing) { MobileModelPicker(model: model) }
            .confirmationDialog("ログアウトしますか？", isPresented: $logout, titleVisibility: .visible) {
                Button("ログアウト", role: .destructive) { dismiss(); app.account.logout() }
                Button("キャンセル", role: .cancel) {}
            } message: { Text("送信していない下書きは失われます。") }
            .task { await model.refreshModels() }
        }
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.subheadline.bold()).padding(.top, 40).padding(.bottom, 12)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct WorkspaceLockPane: View {
    let library: PiRemoteLibrary

    var body: some View {
        Form {
            Section {
                Toggle("Workspaceを開く時に確認", isOn: Binding(
                    get: { library.asksOwner }, set: { asks in Task { await library.setAsksOwner(asks) } }))
            } footer: {
                Text("オンでは、8時間に1回、Face IDなどで本人か確かめます。オフでは、ロックを解除したこの iPhone を持つ人なら、会話を読んで作業を依頼できます。\n\nオフでも、コンピュータでの操作の許可と、全自動への切り替えでは本人確認をします。")
            }
        }.navigationTitle("開く時の本人確認")
    }
}

private struct TenantMenu: View {
    @ObservedObject var account: Account
    @State private var selected: Tenant?

    var body: some View {
        let choices = account.canChooseTenant && account.tenants.count > 1
        Group {
            // A disabled menu would dim the name as if it was unavailable.
            if choices { menu } else { label(choices: false) }
        }
        .task { await account.refreshTenants() }
        .confirmationDialog("「\(selected?.name ?? "")」に切り替えますか？", isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), titleVisibility: .visible, presenting: selected) { tenant in
            Button("切り替える") { account.selectTenant(tenant.id) }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("履歴とモデルが切り替わり、送信していない下書きは失われます。")
        }
    }

    private var menu: some View {
        Menu {
            ForEach(account.tenants) { tenant in
                Button { if tenant.id != account.tenantID { selected = tenant } } label: {
                    Label(tenant.name, systemImage: tenant.id == account.tenantID ? "checkmark" : "building.2")
                }
            }
        } label: { label(choices: true) }
    }

    private func label(choices: Bool) -> some View {
        let current = account.tenants.first { $0.id == account.tenantID }
        return HStack(spacing: 16) {
            Image(systemName: "person").font(.title2)
                .frame(width: 60, height: 60).background(HomeStyle.panel, in: Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(current?.name ?? account.tenantID ?? "アカウント").font(.title3.bold()).lineLimit(2)
                Text("現在のテナント").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if choices { Image(systemName: "chevron.down").font(.footnote).foregroundStyle(.secondary) }
        }
        .foregroundStyle(HomeStyle.ink).contentShape(Rectangle())
    }
}
