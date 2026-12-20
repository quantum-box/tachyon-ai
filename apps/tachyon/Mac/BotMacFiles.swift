#if SWIFT_PACKAGE
import Darwin
import Foundation

enum BotWorkError: Error, LocalizedError {
    case badFolder, file, changed, program, generation, response, dataStore, lost, unconfirmed, recovery(String)

    var errorDescription: String? {
        switch self {
        case .badFolder: "専用の作業フォルダを選んでください。ホーム全体や隠しフォルダは使えません。"
        case .file: "親フォルダとファイル名を確認してください。リンクや 12 KB を超えるファイルは扱えません。"
        case .changed: "対象が変更されていたため保存を止めました。最新版を確認してから再度依頼してください。"
        case .program: "この Mac の ~/.cargo/bin/pi に pi-rs が必要です。"
        case .generation: "pi-rs が完了しませんでした。Ollama と qwen2.5:7b が利用できるか確認してください。"
        case .response: "変更を確認できませんでした。依頼を具体的にしてもう一度お試しください。"
        case .dataStore: "Mac に登録情報を保存できませんでした。"
        case .lost: "登録か依頼の状態が変わりました。更新してください。"
        case .unconfirmed: "ファイルに反映しました。完了通知を確認できないため、再依頼の前に Mac のファイルを確認してください。"
        case .recovery(let name): "保存中に別の変更を検出しました。元のファイルが \(name) にあるため確認してください。"
        }
    }
}

private struct BotFileID: Codable, Equatable {
    let device: dev_t
    let inode: ino_t

    init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
}

/// Registered roots are local and bound to the directory itself. A move,
/// replacement, symlink or missing parent requires a new owner decision.
struct BotWorkFolder: Codable, Equatable {
    let path: String
    private let identity: BotFileID

    init(_ url: URL) throws {
        guard url.isFileURL else { throw BotWorkError.badFolder }
        // Foundation shortens /private/var back to /var on macOS. Store the
        // Darwin path so the no-follow walk never traverses that system link.
        func physicalPath(_ directory: URL) throws -> String {
            guard let raw = Darwin.realpath(directory.path, nil) else { throw BotWorkError.badFolder }
            defer { free(raw) }
            guard let value = String(validatingUTF8: raw) else { throw BotWorkError.badFolder }
            return value
        }
        let real = try physicalPath(url)
        let home = try physicalPath(FileManager.default.homeDirectoryForCurrentUser)
        let parts = real.split(separator: "/")
        guard parts.count >= 2, real != home,
              !home.hasPrefix(real + "/"),
              !real.hasPrefix(home + "/Library/"), real != home + "/Library",
              !parts.contains(where: { $0.hasPrefix(".") }),
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false else {
            throw BotWorkError.badFolder
        }
        path = real
        let directory = try BotDescriptor.folder(path)
        identity = BotFileID(try directory.info())
    }

    private func withFile<T>(_ relative: String, _ use: (Int32, String) throws -> T) throws -> T {
        guard BotMacBrief.validFile(relative) else { throw BotWorkError.file }
        var dir = try BotDescriptor.folder(path)
        guard BotFileID(try dir.info()) == identity else { throw BotWorkError.changed }
        let parts = relative.components(separatedBy: "/")
        for name in parts.dropLast() {
            dir = try dir.directory(name)
            guard try dir.info().st_dev == identity.device else { throw BotWorkError.file }
        }
        return try withExtendedLifetime(dir) { try use(dir.fd, parts.last!) }
    }

    func snapshot(_ file: String) throws -> BotFileSnapshot {
        try withFile(file) { parent, name in
            try BotFileSnapshot.read(parent, name, relative: file)
        }
    }

    /// No new directories, shell, deletion, chmod of an existing file or
    /// in-place writes. Reopen relative to the pinned root at approval time.
    func apply(_ proposal: BotProposal) throws {
        let before = proposal.before
        try withFile(before.file) { parent, name in
            let current = try BotFileSnapshot.read(parent, name, relative: before.file)
            guard current == before else { throw BotWorkError.changed }
            let temp = ".tachyon-\(UUID().uuidString).tmp"
            let output = openat(parent, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard output >= 0 else { throw BotWorkError.file }
            var cleanup = true
            defer {
                close(output)
                if cleanup { unlinkat(parent, temp, 0) }
            }
            try FileHandle(fileDescriptor: output, closeOnDealloc: false).write(contentsOf: proposal.content)
            guard fchmod(output, before.mode) == 0, fsync(output) == 0 else { throw BotWorkError.file }
            guard try BotFileSnapshot.read(parent, name, relative: before.file) == before else {
                throw BotWorkError.changed
            }
            if !before.existed {
                guard renameatx_np(parent, temp, parent, name, UInt32(RENAME_EXCL)) == 0 else {
                    throw BotWorkError.changed
                }
                cleanup = false
                return
            }
            // Preserve a competing edit that won the race between the last
            // read and the atomic exchange, including a newly placed link.
            guard renameatx_np(parent, temp, parent, name, UInt32(RENAME_SWAP)) == 0 else {
                throw BotWorkError.changed
            }
            if (try? BotFileSnapshot.read(parent, temp, relative: before.file)) != before {
                var installed = stat()
                var ours = stat()
                guard fstatat(parent, name, &installed, AT_SYMLINK_NOFOLLOW) == 0,
                      fstat(output, &ours) == 0, BotFileID(installed) == BotFileID(ours),
                      renameatx_np(parent, temp, parent, name, UInt32(RENAME_SWAP)) == 0 else {
                    cleanup = false
                    throw BotWorkError.recovery(temp)
                }
                throw BotWorkError.changed
            }
        }
    }
}

private final class BotDescriptor {
    let fd: Int32

    private init(_ fd: Int32) throws {
        guard fd >= 0 else { throw BotWorkError.file }
        self.fd = fd
    }

    deinit { close(fd) }

    func info() throws -> stat {
        var result = stat()
        guard fstat(fd, &result) == 0 else { throw BotWorkError.file }
        return result
    }

    func directory(_ name: String) throws -> BotDescriptor {
        try BotDescriptor(openat(fd, name, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC))
    }

    static func folder(_ path: String) throws -> BotDescriptor {
        guard path.hasPrefix("/") else { throw BotWorkError.badFolder }
        return try BotDescriptor(open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC))
    }
}

struct BotFileSnapshot: Equatable, Codable {
    let file: String
    let original: Data?
    private let id: BotFileID?
    fileprivate let mode: mode_t

    var existed: Bool { original != nil }
    var source: String { String(decoding: original ?? Data(), as: UTF8.self) }

    fileprivate static func read(_ parent: Int32, _ name: String, relative: String) throws -> Self {
        let fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT {
            return Self(file: relative, original: nil, id: nil, mode: 0o600)
        }
        guard fd >= 0 else { throw BotWorkError.file }
        defer { close(fd) }
        var info = stat()
        let limit = 12 * 1024
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_size <= limit, info.st_uid == getuid(),
              info.st_mode & 0o7000 == 0 else { throw BotWorkError.file }
        let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: limit + 1) ?? Data()
        guard data.count == info.st_size, data.count <= limit,
              let text = String(data: data, encoding: .utf8), BotProposal.displayable(text) else {
            throw BotWorkError.file
        }
        return Self(file: relative, original: data, id: BotFileID(info), mode: info.st_mode & 0o777)
    }
}

struct BotProposal: Equatable, Codable {
    let request: String
    let before: BotFileSnapshot
    let content: Data

    var after: String { String(decoding: content, as: UTF8.self) }

    static func displayable(_ text: String) -> Bool {
        !text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 9, 10, 13: return false
            case 0...31, 127...159, 0x202a...0x202e, 0x2066...0x2069: return true
            default: return false
            }
        }
    }

    init(request: String, before: BotFileSnapshot, completion: String) throws {
        // A complete fence is the end marker. Truncation or prose cannot
        // silently turn into a replacement, or erase the whole file.
        let lines = completion.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n")
        guard lines.count >= 3, let opening = lines.first, opening.hasPrefix("```"),
              opening.dropFirst(3).allSatisfy({ $0.isLetter || $0.isNumber || "+#_-".contains($0) }),
              lines.last == "```", !lines.dropFirst().dropLast().contains("```") else {
            throw BotWorkError.response
        }
        let body = lines.dropFirst().dropLast().joined(separator: "\n")
        var result = body + "\n"
        if before.source.contains("\r\n") { result = result.replacingOccurrences(of: "\n", with: "\r\n") }
        let data = Data(result.utf8)
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, Self.displayable(body),
              data.count <= 12 * 1024, data != before.original else { throw BotWorkError.response }
        self.request = request
        self.before = before
        content = data
    }
}
#endif
