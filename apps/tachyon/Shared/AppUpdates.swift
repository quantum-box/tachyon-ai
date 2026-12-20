import Foundation
import StoreKit

/// TestFlight builds use the workflow run number. Store releases use the
/// marketing version, which may be shared by many different beta builds.
struct AppUpdates {
    static let appleID = 6837968918
    static let bundleID = "com.quantumbox.tachyonai"

    struct Installed: Equatable {
        let version: String
        let build: String

        static let current = Installed(
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—")
    }

    enum Channel {
        case testFlight, appStore, development

        static func installed() async throws -> Channel {
            #if SWIFT_PACKAGE || DEBUG || targetEnvironment(simulator)
            return .development
            #else
            let transaction = try await AppTransaction.shared
            guard case .verified(let app) = transaction, app.bundleID == AppUpdates.bundleID else {
                throw CheckError.unknownChannel
            }
            switch app.environment {
            case .production: return .appStore
            case .sandbox: return .testFlight
            case .xcode: return .development
            default: throw CheckError.unknownChannel
            }
            #endif
        }
    }

    enum Platform: String {
        case mac = "macOS", mobile = "iOS"

        #if os(macOS)
        static let current = Platform.mac
        #else
        static let current = Platform.mobile
        #endif
    }

    enum Status: Equatable {
        case upToDate
        case testFlight(build: Int)
        case appStore(version: String)
        case development(testFlightBuild: Int)
    }

    enum CheckError: Error {
        case unknownChannel, invalidVersion, rateLimited, unavailable, noUpload, notListed
    }

    private let platform: Platform
    private let load: (URLRequest) async throws -> (Data, URLResponse)

    init(platform: Platform = .current,
         load: @escaping (URLRequest) async throws -> (Data, URLResponse) = { try await session.data(for: $0) }) {
        self.platform = platform
        self.load = load
    }

    // This request must not carry Tachyon credentials, cookies or chat content.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        try Task.checkCancellation()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("TachyonAI", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await load(request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw CheckError.unavailable }
        switch http.statusCode {
        case 403, 429: throw CheckError.rateLimited
        case 200: break
        default: throw CheckError.unavailable
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }

    func check(channel: Channel, installed: Installed, now: Date = .now) async throws -> Status {
        switch channel {
        case .testFlight, .development:
            let latest = try await latestUpload(now: now)
            // A local build has an independent build counter (usually 1).
            if channel == .development { return .development(testFlightBuild: latest) }
            guard let build = Int(installed.build), build > 0 else { throw CheckError.invalidVersion }
            return latest > build ? .testFlight(build: latest) : .upToDate
        case .appStore:
            let country = await Storefront.current?.countryCode
            return try await storeUpdate(installed: installed, storefront: country)
        }
    }

    private struct Runs: Decodable {
        struct Run: Decodable {
            let id: Int64
            let runNumber: Int
            let event: String
            let status: String
        }
        let workflowRuns: [Run]
    }

    private struct Jobs: Decodable {
        struct Job: Decodable {
            struct Step: Decodable {
                let name: String
                let conclusion: String?
                let completedAt: Date?
            }
            let name: String
            let runId: Int64
            let steps: [Step]?
        }
        let jobs: [Job]
    }

    /// Check the actual platform upload, not the overall workflow conclusion.
    /// One platform can fail while the other is already on its way to testers.
    private func latestUpload(now: Date) async throws -> Int {
        let base = "https://api.github.com/repos/quantum-box/tachyon-ai/actions"
        let runs: Runs = try await get(URL(string: base + "/workflows/testflight.yml/runs?per_page=10&exclude_pull_requests=true")!)
        let candidates = runs.workflowRuns.filter {
            $0.id > 0 && $0.runNumber > 0 && $0.status == "completed"
                && ($0.event == "push" || $0.event == "workflow_dispatch")
        }.sorted { $0.runNumber > $1.runNumber }

        // Bound requests on a shared network, even after many failed runs.
        for run in candidates.prefix(3) {
            let response: Jobs = try await get(URL(string: base + "/runs/")!.appending(path: "\(run.id)/jobs"))
            let job = response.jobs.first {
                $0.runId == run.id && $0.name == "Build and upload (\(platform.rawValue))"
            }
            if let upload = job?.steps?.first(where: { $0.name == "Sign and upload to TestFlight" }),
               upload.conclusion == "success", let date = upload.completedAt,
               now.timeIntervalSince(date) < 90 * 24 * 60 * 60 {
                return run.runNumber
            }
        }
        throw CheckError.noUpload
    }

    private struct Lookup: Decodable {
        struct App: Decodable {
            let trackId: Int64
            let bundleId: String
            let kind: String
            let version: String
        }
        let results: [App]
    }

    func storeUpdate(installed: Installed, storefront: String?) async throws -> Status {
        // StoreKit uses ISO alpha-3. The public lookup API accepts alpha-2.
        let region = storefront.flatMap { Locale(identifier: "en_\($0)").region } ?? Locale.current.region
        guard let country = region?.identifier, country.count == 2 else { throw CheckError.notListed }
        let url = URL(string: "https://itunes.apple.com/lookup")!.appending(queryItems: [
            URLQueryItem(name: "id", value: String(Self.appleID)),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "entity", value: platform == .mac ? "macSoftware" : "software")
        ])
        let lookup: Lookup = try await get(url)
        // A universal listing can still return the iOS version when asked for
        // macSoftware. In that case, let the user check the store directly.
        guard let app = lookup.results.first(where: {
            $0.trackId == Self.appleID && $0.bundleId == Self.bundleID &&
                $0.kind == (platform == .mac ? "mac-software" : "software")
        }) else { throw CheckError.notListed }
        let current = try Self.components(installed.version)
        let available = try Self.components(app.version)
        return current.lexicographicallyPrecedes(available) ? .appStore(version: app.version) : .upToDate
    }

    private static func components(_ version: String) throws -> [Int] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { throw CheckError.invalidVersion }
        var result = [0, 0, 0]
        for (index, part) in parts.enumerated() {
            guard part.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(part) else {
                throw CheckError.invalidVersion
            }
            result[index] = n
        }
        return result
    }
}
