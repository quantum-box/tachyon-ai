import Foundation

extension URL {
    /// The person's own home folder. The app's sandbox has another one.
    static var ownHome: URL {
        let home = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true)
    }
}

extension PiRemoteOffer {
    /// What `pi-remote` on this Mac leaves for this app. Only the person who is logged in
    /// at this Mac can read it, and the entitlements let the app read that folder alone.
    static func ofThisMac() -> PiRemoteOffer? {
        let file = URL.ownHome.appendingPathComponent(".pi-rs/remote/app/link.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        return PiRemoteOffer(data)
    }
}
