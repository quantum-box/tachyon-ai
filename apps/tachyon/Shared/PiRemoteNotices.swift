import CryptoKit
import Foundation

/// Asks the system for notifications. The iPhone and the Mac app have one; tests use their own.
@MainActor
protocol PiRemotePush: AnyObject {
    /// Whether the person allows notifications. Asks once.
    func authorize() async -> Bool
    /// The address arrives through `PiRemoteLibrary.receivedPushToken`.
    func register()
    /// The address stops working, so nothing arrives any more.
    func unregister()
}

/// What a tapped notification says. It names no conversation.
struct PiRemoteNotice: Equatable {
    let host: String
    let session: String

    init?(_ values: [AnyHashable: Any]) {
        guard let host = values["pi_host"] as? String, let session = values["pi_session"] as? String else { return nil }
        self.host = host
        self.session = session
    }

    /// The Mac and this app compute the same value from the ID, which the server never sees.
    static func reference(host: String, session: String) -> String {
        SHA256.hash(data: Data("pi-remote-notice\n\(host)\n\(session)".utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }

    func names(_ session: String) -> Bool { Self.reference(host: host, session: session) == self.session }
}
