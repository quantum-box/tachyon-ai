import Foundation

/// Separate workspace connections, provider definitions and the Agent
/// marketplace. None of these listings is a grant to run tools in a Bot.
enum BotDirectory: String, CaseIterable, Identifiable {
    case integrations = "連携"
    case providers = "プロバイダー"
    case marketplace = "Marketplace"

    var id: String { rawValue }
    var path: String {
        switch self {
        case .integrations: return "integrations"
        case .providers: return "integrations/providers"
        case .marketplace: return "ai/marketplace"
        }
    }
}

struct BotConsole {
    let base: URL
    let tenant: String

    init?(endpoint: URL, tenant: String?) {
        guard let tenant, tenant.hasPrefix("tn_"),
              tenant.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { return nil }
        switch (endpoint.scheme, endpoint.host) {
        case ("https", "api.n1.tachy.one"), ("https", "api.txcloud.app"):
            base = URL(string: "https://platform-ui.txcloud.app")!
        case ("http", "127.0.0.1"), ("http", "localhost"):
            base = URL(string: "http://localhost:1430")!
        default:
            return nil
        }
        self.tenant = tenant
    }

    func url(for directory: BotDirectory) -> URL {
        base.appendingPathComponent(directory.path).appending(queryItems: [URLQueryItem(name: "tenant", value: tenant)])
    }
}

struct BotConnection: Identifiable, Equatable {
    let id: String
    let name: String
    let detail: String
    let state: String
    let active: Bool
}

/// The mailbox connection is shared across the tenant. It is never a
/// per-Bot setting, and the app never needs its address or message list.
enum BotGmailConnection: Equatable {
    case unavailable, unknown, disconnected, anotherOwner, expired, needsConsent, ready

    var label: String {
        switch self {
        case .unavailable: return "この環境では受信連携を利用できません。"
        case .unknown: return "受信連携を確認する権限がありません。"
        case .disconnected: return "Gmail の受信連携が未接続です。"
        case .anotherOwner: return "別の人が連携しています。この Bot はその人のメールを読めません。"
        case .expired: return "Gmail の受信連携を再認証してください。"
        case .needsConsent: return "受信連携は接続済みです。受信連携側で Bot の利用を許可してください。"
        case .ready: return "受信連携で Bot の利用が許可されています。この Bot の設定が適用されます。"
        }
    }
}

private struct MailboxStatus: Decodable {
    let connectedByCaller: Bool
    let reauthorizationRequired: Bool
    let agentEventsSince: String?
}

// Intentionally omit account names, settings, credential values, server URLs,
// skill contents and error details from the models used for display.
private struct ServiceList: Decodable {
    struct Service: Decodable {
        let id: String
        let name: String
        let description: String?
        let provider: String?
        let isEnabled: Bool
        let requiresSetup: Bool?
        let connectionMethod: String?
    }
    let integrations: [Service]?
}

private struct ConnectionList: Decodable {
    struct Connection: Decodable {
        let integrationId: String
        let status: String
        let provider: String
    }
    let connections: [Connection]?
}

private struct Provider: Decodable {
    struct Status: Decodable { let status: String }
    let key: String
    let name: String
    let description: String?
    let authMethods: [String]?
    let connection: Status?
}

private struct Marketplace: Decodable {
    struct Item: Decodable {
        struct Installation: Decodable { let hasApiKey: Bool? }
        struct Server: Decodable {
            struct Auth: Decodable { let kind: String; let provider: String? }
            let auth: Auth
            let availableWhenConnected: Bool?
        }
        let kind: String
        let slug: String
        let displayName: String
        let summary: String?
        let availability: String
        let installation: Installation?
        let bundledByPlugins: [String]?
        let mcpServer: Server?
    }
    let items: [Item]?
}

private func connectionStatus(_ statuses: [String]?) -> String {
    guard let statuses else { return "状態不明" }
    if statuses.contains("active") { return "接続済み" }
    if statuses.contains("expired") || statuses.contains("error") { return "再接続が必要" }
    if statuses.contains("paused") { return "一時停止中" }
    if !statuses.isEmpty && !statuses.allSatisfy({ ["revoked", "disconnected", "inactive"].contains($0) }) {
        return "状態を確認"
    }
    return "未接続"
}

private func connectionDetail(_ description: String?, methods: [String]) -> String {
    let names: [String] = methods.compactMap {
        switch $0 {
        case "api_key": return "API キー"
        case "oauth", "oauth2": return "OAuth"
        default: return nil
        }
    }
    return [description ?? "", names.joined(separator: " / ")].filter { !$0.isEmpty }.joined(separator: "\n")
}

extension BotAPI {
    private func directoryRead<T: Decodable>(_ path: String) async throws -> T {
        let req = try await request("GET", path, [:], nil)
        let (data, response) = try await session.data(for: req)
        try Task.checkCancellation()
        try TachyonAPI.check(response, data)
        return try Self.decode(data)
    }

    func gmailConnection() async throws -> BotGmailConnection {
        do {
            let status: MailboxStatus? = try await directoryRead("v1/integrations/gmail-receive/connection")
            guard let status else { return .disconnected }
            guard status.connectedByCaller else { return .anotherOwner }
            if status.reauthorizationRequired { return .expired }
            return status.agentEventsSince?.isEmpty == false ? .ready : .needsConsent
        } catch TachyonAPI.APIError.http(403, _, _) {
            return .unknown
        } catch TachyonAPI.APIError.http(let status, _, _) where [404, 503].contains(status) {
            return .unavailable
        }
    }

    private func connectionStates() async throws -> [ConnectionList.Connection]? {
        do {
            let list: ConnectionList = try await directoryRead("v1/integrations/connections")
            return list.connections ?? []
        } catch TachyonAPI.APIError.http(let status, _, _) where [403, 404].contains(status) {
            // Access to the catalog does not imply access to the connections.
            return nil
        }
    }

    func connections(_ directory: BotDirectory) async throws -> [BotConnection] {
        let entries: [BotConnection]
        switch directory {
        case .integrations:
            let list: ServiceList = try await directoryRead("v1/integrations")
            let states = try await connectionStates()
            entries = (list.integrations ?? []).map { service in
                let connections = states?.filter { $0.integrationId == service.id }.map(\.status)
                var status = connectionStatus(connections)
                if !service.isEnabled { status = "利用停止中" }
                else if service.requiresSetup == true { status = "初期設定が必要" }
                // This catalog's Gmail is send-only. The separate receive
                // connection can already be active when this one is absent.
                let sendsMail = service.provider == "gmail"
                let description = sendsMail
                    ? "メール送信用の連携です。Bot の受信連携は「予定と自動実行」で確認できます。"
                    : service.description
                return BotConnection(id: service.id, name: sendsMail ? "Gmail（送信専用）" : service.name,
                                     detail: connectionDetail(description, methods: [service.connectionMethod ?? ""]),
                                     state: status, active: service.isEnabled && service.requiresSetup != true
                                        && connections?.contains("active") == true)
            }
        case .providers:
            let list: [Provider] = try await directoryRead("v1/integrations/providers")
            entries = list.map { provider in
                BotConnection(id: provider.key, name: provider.name,
                              detail: connectionDetail(provider.description, methods: provider.authMethods ?? []),
                              state: connectionStatus(provider.connection.map { [$0.status] } ?? []),
                              active: provider.connection?.status == "active")
            }
        case .marketplace:
            let market: Marketplace = try await directoryRead("v1/ai/marketplace/items")
            let items = market.items ?? []
            let needsConnections = items.contains { $0.mcpServer?.auth.kind == "integration" }
            let states = needsConnections ? try await connectionStates() : nil
            entries = items.map { item in
                let installed = item.installation != nil || item.bundledByPlugins?.isEmpty == false
                var active = installed
                var status = installed ? "導入済み" : "未導入"
                var details = [item.summary ?? ""]
                if item.availability == "coming_soon" {
                    status = "提供予定"
                    active = false
                } else if let auth = item.mcpServer?.auth {
                    if auth.kind == "integration", let key = auth.provider {
                        let matches = states?.filter { $0.provider == key }.map(\.status)
                        details.append("連携　" + connectionStatus(matches))
                        if !installed, item.mcpServer?.availableWhenConnected == true, matches?.contains("active") == true {
                            status = "連携で利用可能"
                            active = true
                        }
                    } else if auth.kind == "api_key" {
                        details.append(item.installation?.hasApiKey == true ? "API キー登録済み" : "API キーが必要")
                    }
                }
                return BotConnection(id: item.kind + "/" + item.slug, name: item.displayName,
                                     detail: details.filter { !$0.isEmpty }.joined(separator: "\n"),
                                     state: status, active: active)
            }
        }
        return entries.sorted {
            if $0.active != $1.active { return $0.active }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
