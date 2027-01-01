import Foundation

enum WorkspaceFolder {
    /// Folders that the system clears by itself. Scripts and checks leave sessions there.
    static func temporary(_ path: String) -> Bool {
        let path = path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
        return ["/tmp", "/var/tmp", "/var/folders"].contains { path == $0 || path.hasPrefix($0 + "/") }
    }
}
