import CryptoKit
import Foundation
import os

enum PiRemoteFrame: Equatable, Sendable {
    case text(String)
    case data(Data)
}

/// One connection to the relay. Tests and previews replace it with a pipe.
protocol PiRemoteSocket: AnyObject, Sendable {
    func send(_ frame: PiRemoteFrame) async throws
    /// Throws `PiRemoteClosed` once the connection is gone.
    func receive() async throws -> PiRemoteFrame
    func close()
}

struct PiRemoteClosed: Error, Equatable {
    /// The relay's close code.
    var code: Int?
    /// The HTTP status, when the relay refused the connection.
    var status: Int?
}

final class PiRemoteWebSocket: PiRemoteSocket, @unchecked Sendable {
    static let endpoint = URL(string: "wss://tachyon-realtime.txcloud.app/v1/realtime/channels/connect")!

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 90
        return URLSession(configuration: configuration)
    }()

    private let task: URLSessionWebSocketTask

    init(ticket: String, endpoint: URL = PiRemoteWebSocket.endpoint) {
        var request = URLRequest(url: endpoint)
        request.setValue(ticket, forHTTPHeaderField: "x-realtime-ticket")
        task = Self.session.webSocketTask(with: request)
        task.maximumMessageSize = PiRemoteFraming.maxFrame
        // The ticket must not follow a redirect to another place.
        task.delegate = BotMacRedirectGuard()
        task.resume()
    }

    func send(_ frame: PiRemoteFrame) async throws {
        do {
            switch frame {
            case .text(let text): try await task.send(.string(text))
            case .data(let data): try await task.send(.data(data))
            }
        } catch { throw closed }
    }

    func receive() async throws -> PiRemoteFrame {
        do {
            switch try await task.receive() {
            case .string(let text): return .text(text)
            case .data(let data): return .data(data)
            @unknown default: throw PiRemoteClosed()
            }
        } catch { throw closed }
    }

    func close() { task.cancel(with: .normalClosure, reason: nil) }

    private var closed: PiRemoteClosed {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        return PiRemoteClosed(code: task.closeCode == .invalid ? nil : task.closeCode.rawValue,
                              status: status == 101 ? nil : status)
    }
}

/// Cuts one JSON message into chunks that each fit a Noise message, and back.
struct PiRemoteFraming {
    enum Failure: Error { case tooLarge, invalid }

    static let maxFrame = 65_535
    static let maxChunk = 65_000
    static let maxMessage = 8 * 1024 * 1024

    private var message = Data()

    static func split(_ message: Data) throws -> [Data] {
        guard message.count <= maxMessage else { throw Failure.tooLarge }
        var chunks: [Data] = []
        var rest = message[...]
        repeat {
            let chunk = rest.prefix(maxChunk)
            rest = rest.dropFirst(maxChunk)
            chunks.append(Data([rest.isEmpty ? 0 : 1]) + chunk)
        } while !rest.isEmpty
        return chunks
    }

    /// The whole message once its last chunk is in.
    mutating func join(_ chunk: Data) throws -> Data? {
        guard let flag = chunk.first, flag <= 1, chunk.count <= Self.maxChunk + 1,
              flag == 0 || chunk.count > 1 else { throw Failure.invalid }
        guard message.count + chunk.count - 1 <= Self.maxMessage else { throw Failure.tooLarge }
        message += chunk.dropFirst()
        guard flag == 0 else { return nil }
        defer { message = Data() }
        return message
    }
}

struct PiRemoteTiming: Sendable {
    var ping: Duration = .seconds(25)
    var silence: Duration = .seconds(60)
    var handshake: Duration = .seconds(20)
    /// How long a connected Mac may take to answer a request.
    var answer: Duration = .seconds(60)
    /// The same where it first fetches and writes out a repository.
    var worktree: Duration = .seconds(180)
    /// The first delay after a failure. It doubles up to `slowest`.
    var retry: Duration = .seconds(1)
    var slowest: Duration = .seconds(30)
    var offline: Duration = .seconds(20)
    /// How long the owner has to agree on the Mac.
    var pairing: Duration = .seconds(300)
    /// How long the computer that the app runs on may take to let it in.
    var joining: Duration = .seconds(30)
}

/// A connection after its handshake: sealed messages in both directions.
final class PiRemoteWire: Sendable {
    enum Failure: Error {
        case handshake, wrongMac
        /// The computer does not let devices in without a code yet.
        case outdated
    }

    static let prologue = Data("pi-remote-v1".utf8)

    private let socket: PiRemoteSocket
    private let channel: NoiseChannel
    /// The handshake hash. Both devices show it as digits while pairing.
    let hash: Data
    private let outbox = AsyncStream<Data>.makeStream()

    private init(socket: PiRemoteSocket, channel: NoiseChannel, hash: Data) {
        self.socket = socket
        self.channel = channel
        self.hash = hash
    }

    /// `key` is the Mac's. While pairing the handshake only learns a key, so it is
    /// compared before the message that tells this phone's key and name.
    static func open(_ socket: PiRemoteSocket, _ pattern: NoiseHandshake.Pattern,
                     own: Curve25519.KeyAgreement.PrivateKey, expecting key: Data,
                     introduction: Data = Data(), joining: Bool = false, timing: PiRemoteTiming) async throws -> PiRemoteWire {
        let timer = Task {
            try await Task.sleep(for: timing.handshake)
            socket.close()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            do {
                guard case .text(let greeting) = try await socket.receive(),
                      let ready = try? JSONSerialization.jsonObject(with: Data(greeting.utf8)) as? [String: Any],
                      ready["type"] as? String == "ready" else { throw Failure.handshake }
                var noise = try NoiseHandshake(pattern, initiator: true, own: own, prologue: prologue)
                try await socket.send(.data(noise.write(joining ? PiRemoteJoin.greeting : Data())))
                while !noise.finished {
                    guard case .data(let message) = try await socket.receive() else { continue }
                    let said = try noise.read(message)
                    guard noise.peer?.rawRepresentation == key else { throw Failure.wrongMac }
                    guard !joining || PiRemoteJoin.greets(said) else { throw Failure.outdated }
                    if !noise.finished { try await socket.send(.data(noise.write(introduction))) }
                }
                let (channel, hash) = try noise.finish()
                return PiRemoteWire(socket: socket, channel: channel, hash: hash)
            } catch {
                socket.close()
                try Task.checkCancellation()
                if error is PiRemoteClosed || error is Failure { throw error }
                throw Failure.handshake
            }
        } onCancel: { socket.close() }
    }

    /// Messages leave in the order of the calls.
    func send(_ message: Data) { outbox.continuation.yield(message) }

    func close() { socket.close() }

    /// Runs the connection until it ends, which is always an error.
    func run(_ timing: PiRemoteTiming, receive: @escaping @Sendable (Data) async throws -> Void) async throws {
        let heard = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let (socket, channel, messages) = (socket, channel, outbox.stream)
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                // A `receive` that is still waiting ends only with its socket.
                defer { socket.close() }
                group.addTask {
                    var cipher = channel.sending
                    for await message in messages {
                        for chunk in try PiRemoteFraming.split(message) {
                            try await socket.send(.data(cipher.seal(chunk)))
                        }
                    }
                    throw CancellationError()
                }
                group.addTask {
                    var cipher = channel.receiving
                    var framing = PiRemoteFraming()
                    while true {
                        let frame = try await socket.receive()
                        heard.withLock { $0 = .now }
                        guard case .data(let sealed) = frame else { continue }
                        if let message = try framing.join(cipher.open(sealed)) { try await receive(message) }
                    }
                }
                group.addTask {
                    while true {
                        try await Task.sleep(for: timing.ping)
                        guard heard.withLock({ $0 }).duration(to: .now) < timing.silence else { throw PiRemoteClosed() }
                        try await socket.send(.text("ping"))
                    }
                }
                try await group.next()
            }
        } onCancel: { socket.close() }
    }
}
