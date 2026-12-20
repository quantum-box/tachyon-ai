import SwiftUI

/// A manual check. Nothing is downloaded or installed on the user's behalf.
struct AppUpdateView: View {
    private enum Phase {
        case checking
        case finished(AppUpdates.Status, Date)
        case failed(String, AppUpdates.Channel?)
    }

    private let installed = AppUpdates.Installed.current
    @State private var phase = Phase.checking
    @State private var retry = 0
    @State private var openFailed = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    ChatMark(size: 64)
                        .shadow(color: .blue.opacity(0.14), radius: 14, y: 5)
                        .padding(.bottom, 6)
                    Text("Tachyon AI").font(.title2.bold())
                    Text("バージョン \(installed.version)（ビルド \(installed.build)）")
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(0.7))
                }
                .accessibilityElement(children: .combine)
                VStack(spacing: 16) {
                    switch phase {
                    case .checking:
                        ProgressView()
                            .controlSize(.regular)
                        Text("アップデートを確認中…").font(.headline)
                    case .finished(let status, _):
                        result(status)
                    case .failed(let message, let channel):
                        summary("確認できませんでした", message, icon: "exclamationmark.triangle", color: .orange)
                        if let channel {
                            openStore(for: channel)
                        }
                        retryButton("もう一度確認")
                    }
                }
                .padding(22)
                .frame(maxWidth: .infinity)
                .background(.background, in: .rect(cornerRadius: 20))
                .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(0.09)) }
                .shadow(color: .black.opacity(0.035), radius: 12, y: 4)

                if case .finished(_, let date) = phase {
                    VStack(spacing: 8) {
                        Text("最終確認 \(date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote)
                            .foregroundStyle(.primary.opacity(0.65))
                        retryButton("アップデートを再確認")
                    }
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
        .background { ChatBackdrop() }
        .navigationTitle("アップデート")
        .task(id: retry) { await check() }
        .alert("アプリを開けませんでした", isPresented: $openFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("配信元のアプリで「Tachyon AI」を検索してください。")
        }
    }

    @ViewBuilder
    private func result(_ status: AppUpdates.Status) -> some View {
        switch status {
        case .upToDate:
            summary("最新のバージョンです", nil, icon: "checkmark.circle.fill", color: .green)
        case .testFlight(let build):
            summary("新しいビルドがあります",
                    "ビルド \(String(build)) が TestFlight に送信されました。利用できる時期は、Apple の処理状況やテスターのグループによって異なります。",
                    icon: "arrow.down.circle.fill", color: ChatLayout.blue)
            openStore(for: .testFlight)
        case .appStore(let version):
            summary("アップデートがあります", "App Store でバージョン \(version) に更新できます。",
                    icon: "arrow.down.circle.fill", color: ChatLayout.blue)
            openStore(for: .appStore)
        case .development(let build):
            summary("開発版を使用中です",
                    "TestFlight に送信された最新のビルドは \(String(build)) です。開発版とはビルド番号の付け方が異なります。",
                    icon: "hammer.fill", color: .secondary)
            openStore(for: .testFlight)
        }
    }

    private func summary(_ title: String, _ detail: String?, icon: String, color: Color) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.primary.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func retryButton(_ title: String) -> some View {
        Button {
            phase = .checking
            retry += 1
        } label: {
            Label(title, systemImage: "arrow.clockwise")
                .frame(minHeight: ChatLayout.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
    }

    @ViewBuilder
    private func openStore(for channel: AppUpdates.Channel) -> some View {
        switch channel {
        case .appStore:
            storeButton("App Store で表示", url: URL(string: "https://apps.apple.com/app/id\(AppUpdates.appleID)")!)
        case .testFlight, .development:
            storeButton("TestFlight を開く", url: URL(string: "itms-beta://testflight.apple.com/v1/app/\(AppUpdates.appleID)")!,
                        fallback: URL(string: "https://apps.apple.com/app/id899247664"))
        }
    }

    private func storeButton(_ title: String, url: URL, fallback: URL? = nil) -> some View {
        Button {
            openURL(url) { opened in
                guard !opened else { return }
                if let fallback {
                    openURL(fallback) { if !$0 { openFailed = true } }
                } else {
                    openFailed = true
                }
            }
        } label: {
            Label(title, systemImage: "arrow.up.forward.app")
                .fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.borderedProminent)
        .tint(ChatLayout.blue)
        .controlSize(.large)
    }

    @MainActor
    private func check() async {
        phase = .checking
        var channel: AppUpdates.Channel?
        do {
            let source = try await AppUpdates.Channel.installed()
            channel = source
            let result = try await AppUpdates().check(channel: source, installed: installed)
            guard !Task.isCancelled else { return }
            phase = .finished(result, .now)
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(Self.message(for: error), channel)
        }
    }

    private static func message(for error: Error) -> String {
        switch error {
        case AppUpdates.CheckError.rateLimited:
            return "確認できる回数の上限に達しました。しばらくしてからお試しください。"
        case AppUpdates.CheckError.notListed:
            return "この端末向けのバージョン情報が見つかりませんでした。App Store でご確認ください。"
        case AppUpdates.CheckError.unknownChannel, AppUpdates.CheckError.invalidVersion:
            return "このアプリの配信元またはバージョンを判別できませんでした。"
        case AppUpdates.CheckError.noUpload:
            return "最近のビルドを取得できませんでした。TestFlight で配信状況をご確認ください。"
        case let network as URLError:
            return ChatErrorMessage.describe(network)
        default:
            return "更新情報を取得できませんでした。しばらくしてからお試しください。"
        }
    }
}
