import CryptoKit
import Foundation

/// The two Noise handshakes of pi remote: `XXpsk3` pairs a device, `KK` opens
/// every later connection. Revision 34 of the Noise specification.
struct NoiseHandshake {
    enum Pattern {
        case pairing(secret: Data)
        case paired(peer: Curve25519.KeyAgreement.PublicKey)
    }

    enum Failure: Error { case order, message, ended }

    private enum Token { case e, s, ee, es, se, ss, psk }

    private var symmetric: Symmetric
    private let initiator: Bool
    private let own: Curve25519.KeyAgreement.PrivateKey
    private let ephemeral: Curve25519.KeyAgreement.PrivateKey
    private var peerEphemeral: Curve25519.KeyAgreement.PublicKey?
    private(set) var peer: Curve25519.KeyAgreement.PublicKey?
    private let secret: Data?
    private let messages: [[Token]]
    private var step = 0

    init(_ pattern: Pattern, initiator: Bool, own: Curve25519.KeyAgreement.PrivateKey, prologue: Data,
         ephemeral: Curve25519.KeyAgreement.PrivateKey = .init()) throws {
        self.initiator = initiator
        self.own = own
        self.ephemeral = ephemeral
        switch pattern {
        case .pairing(let value):
            guard value.count == 32 else { throw Failure.message }
            secret = value
            symmetric = Symmetric("Noise_XXpsk3_25519_ChaChaPoly_SHA256")
            symmetric.mix(hash: prologue)
            messages = [[.e], [.e, .ee, .s, .es], [.s, .se, .psk]]
        case .paired(let key):
            secret = nil
            peer = key
            symmetric = Symmetric("Noise_KK_25519_ChaChaPoly_SHA256")
            symmetric.mix(hash: prologue)
            let mine = own.publicKey.rawRepresentation
            symmetric.mix(hash: initiator ? mine : key.rawRepresentation)
            symmetric.mix(hash: initiator ? key.rawRepresentation : mine)
            messages = [[.e, .es, .ss], [.e, .ee, .se]]
        }
    }

    var finished: Bool { step == messages.count }
    private var myTurn: Bool { (step % 2 == 0) == initiator }

    mutating func write(_ payload: Data = Data()) throws -> Data {
        guard !finished, myTurn else { throw Failure.order }
        var out = Data()
        for token in messages[step] {
            switch token {
            case .e:
                let key = ephemeral.publicKey.rawRepresentation
                out += key
                symmetric.mix(hash: key)
                if secret != nil { symmetric.mix(key: key) }
            case .s: out += try symmetric.seal(own.publicKey.rawRepresentation)
            default: try mix(token)
            }
        }
        out += try symmetric.seal(payload)
        step += 1
        return out
    }

    mutating func read(_ message: Data) throws -> Data {
        guard !finished, !myTurn else { throw Failure.order }
        var rest = Data(message)
        func take(_ count: Int) throws -> Data {
            guard rest.count >= count else { throw Failure.message }
            defer { rest = Data(rest.dropFirst(count)) }
            return Data(rest.prefix(count))
        }
        for token in messages[step] {
            switch token {
            case .e:
                let key = try take(32)
                peerEphemeral = try .init(rawRepresentation: key)
                symmetric.mix(hash: key)
                if secret != nil { symmetric.mix(key: key) }
            case .s: peer = try .init(rawRepresentation: symmetric.open(take(symmetric.keyed ? 48 : 32)))
            default: try mix(token)
            }
        }
        let payload = try symmetric.open(rest)
        step += 1
        return payload
    }

    /// The channel and the handshake hash, which both ends show as a number while pairing.
    func finish() throws -> (NoiseChannel, Data) {
        guard finished else { throw Failure.order }
        let (first, second) = symmetric.split()
        return (NoiseChannel(sending: initiator ? first : second, receiving: initiator ? second : first),
                symmetric.hash)
    }

    private mutating func mix(_ token: Token) throws {
        if token == .psk { return symmetric.mix(secret: secret!) }
        // The first letter is the initiator's key, the second the responder's.
        let (mine, theirs): (Curve25519.KeyAgreement.PrivateKey, Curve25519.KeyAgreement.PublicKey?)
        switch token {
        case .ee: (mine, theirs) = (ephemeral, peerEphemeral)
        case .es: (mine, theirs) = initiator ? (ephemeral, peer) : (own, peerEphemeral)
        case .se: (mine, theirs) = initiator ? (own, peerEphemeral) : (ephemeral, peer)
        default: (mine, theirs) = (own, peer)
        }
        guard let theirs else { throw Failure.order }
        symmetric.mix(key: try mine.sharedSecretFromKeyAgreement(with: theirs).withUnsafeBytes { Data($0) })
    }

    private struct Symmetric {
        private(set) var hash: Data
        private var chaining: Data
        private var cipher: NoiseCipher?
        var keyed: Bool { cipher != nil }

        init(_ name: String) {
            let name = Data(name.utf8)
            hash = name.count <= 32 ? name + Data(count: 32 - name.count) : Data(SHA256.hash(data: name))
            chaining = hash
        }

        mutating func mix(hash data: Data) { hash = Data(SHA256.hash(data: hash + data)) }

        mutating func mix(key: Data) {
            let keys = Self.derive(chaining, key, 2)
            chaining = keys[0]
            cipher = NoiseCipher(key: keys[1])
        }

        mutating func mix(secret: Data) {
            let keys = Self.derive(chaining, secret, 3)
            chaining = keys[0]
            mix(hash: keys[1])
            cipher = NoiseCipher(key: keys[2])
        }

        mutating func seal(_ text: Data) throws -> Data {
            let out = try cipher?.seal(text, hash) ?? text
            mix(hash: out)
            return out
        }

        mutating func open(_ data: Data) throws -> Data {
            let text = try cipher?.open(data, hash) ?? data
            mix(hash: data)
            return text
        }

        func split() -> (NoiseCipher, NoiseCipher) {
            let keys = Self.derive(chaining, Data(), 2)
            return (NoiseCipher(key: keys[0]), NoiseCipher(key: keys[1]))
        }

        private static func derive(_ chaining: Data, _ input: Data, _ count: Int) -> [Data] {
            func mac(_ key: Data, _ data: Data) -> Data {
                Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
            }
            let base = mac(chaining, input)
            var keys: [Data] = []
            for index in 1...count { keys.append(mac(base, (keys.last ?? Data()) + [UInt8(index)])) }
            return keys
        }
    }
}

struct NoiseCipher {
    private let key: SymmetricKey
    private var counter: UInt64 = 0

    init(key: Data) { self.key = SymmetricKey(data: key) }

    private func nonce() throws -> ChaChaPoly.Nonce {
        // The last value is reserved by the specification.
        guard counter < .max else { throw NoiseHandshake.Failure.ended }
        return try .init(data: Data(count: 4) + withUnsafeBytes(of: counter.littleEndian) { Data($0) })
    }

    mutating func seal(_ text: Data, _ extra: Data = Data()) throws -> Data {
        let box = try ChaChaPoly.seal(text, using: key, nonce: nonce(), authenticating: extra)
        counter += 1
        return box.ciphertext + box.tag
    }

    mutating func open(_ data: Data, _ extra: Data = Data()) throws -> Data {
        guard data.count >= 16 else { throw NoiseHandshake.Failure.message }
        let box = try ChaChaPoly.SealedBox(nonce: nonce(), ciphertext: data.dropLast(16), tag: data.suffix(16))
        let text = try ChaChaPoly.open(box, using: key, authenticating: extra)
        counter += 1
        return text
    }
}

/// Each direction has its own key and counter, so a repeated, dropped or
/// reordered frame fails to open and ends the connection.
struct NoiseChannel {
    var sending: NoiseCipher
    var receiving: NoiseCipher
}
