import CryptoKit
import Foundation
import Security

/// A Mac this device is paired with. The private key never leaves the device,
/// and the Mac's key is the one read from its QR code, not the server's copy.
struct PiRemoteMac: Codable, Equatable, Identifiable {
    let id: String
    let label: String
    let macKey: Data
    let privateKey: Data

    func own() throws -> Curve25519.KeyAgreement.PrivateKey { try .init(rawRepresentation: privateKey) }
    func peer() throws -> Curve25519.KeyAgreement.PublicKey { try .init(rawRepresentation: macKey) }
    var publicKey: String? { try? own().publicKey.hex }
}

/// One value per account and tenant.
protocol PiRemoteVault {
    func read(_ scope: String) throws -> Data?
    func write(_ data: Data?, _ scope: String) throws
}

struct PiRemoteKeychain: PiRemoteVault {
    struct Failure: Error { let status: OSStatus }

    static func query(_ scope: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: "com.quantumbox.tachyonai.pi-remote",
         kSecAttrAccount: scope,
         kSecAttrSynchronizable: false,
         kSecUseDataProtectionKeychain: true]
    }

    /// Neither iCloud Keychain nor a backup restored on another device carries it.
    static func contents(_ data: Data) -> [CFString: Any] {
        [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
    }

    func read(_ scope: String) throws -> Data? {
        var query = Self.query(scope)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return data
    }

    func write(_ data: Data?, _ scope: String) throws {
        let query = Self.query(scope)
        guard let data else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
            return
        }
        var status = SecItemUpdate(query as CFDictionary, Self.contents(data) as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(Self.contents(data)) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}

struct PiRemoteStore {
    let vault: PiRemoteVault
    let scope: String

    func load() throws -> [PiRemoteMac] {
        guard let data = try vault.read(scope) else { return [] }
        return try JSONDecoder().decode([PiRemoteMac].self, from: data)
    }

    func save(_ mac: PiRemoteMac) throws {
        try write(load().filter { $0.id != mac.id } + [mac])
    }

    func remove(_ id: String) throws {
        try write(load().filter { $0.id != id })
    }

    private func write(_ macs: [PiRemoteMac]) throws {
        try vault.write(macs.isEmpty ? nil : JSONEncoder().encode(macs), scope)
    }
}
