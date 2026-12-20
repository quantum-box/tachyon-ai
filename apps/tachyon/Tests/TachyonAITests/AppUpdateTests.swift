import XCTest
@testable import TachyonAI

final class AppUpdateTests: XCTestCase {
    private let installed = AppUpdates.Installed(version: "0.1.0", build: "18")
    private let now = ISO8601DateFormatter().date(from: "2026-12-21T00:00:00Z")!

    private func response(_ url: URL, _ json: String, status: Int = 200) -> (Data, URLResponse) {
        (Data(json.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    private func job(_ run: Int, _ platform: String, result: String = "success") -> String {
        """
        {"run_id":\(run),"name":"Build and upload (\(platform))","steps":[
            {"name":"Archive","conclusion":"success","completed_at":"2026-12-20T13:32:00Z"},
            {"name":"Sign and upload to TestFlight","conclusion":"\(result)","completed_at":"2026-12-20T13:34:00Z"}
        ]}
        """
    }

    /// A PR, an in-flight upload, and a newer build for iOS only.
    private func beta(_ platform: AppUpdates.Platform) -> AppUpdates {
        AppUpdates(platform: platform) { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "api.github.com")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            switch url.path {
            case "/repos/quantum-box/tachyon-ai/actions/workflows/testflight.yml/runs":
                return self.response(url, """
                {"workflow_runs":[
                    {"id":22,"run_number":22,"status":"completed","event":"pull_request"},
                    {"id":21,"run_number":21,"status":"in_progress","event":"push"},
                    {"id":18,"run_number":18,"status":"completed","event":"push"},
                    {"id":19,"run_number":19,"status":"completed","event":"workflow_dispatch"}
                ]}
                """)
            case "/repos/quantum-box/tachyon-ai/actions/runs/19/jobs":
                return self.response(url, """
                {"jobs":[\(self.job(19, "iOS")),\(self.job(19, "macOS", result: "failure"))]}
                """)
            case "/repos/quantum-box/tachyon-ai/actions/runs/18/jobs":
                return self.response(url, """
                {"jobs":[\(self.job(18, "macOS"))]}
                """)
            default:
                XCTFail("Unexpected request to \(url.path)")
                throw URLError(.badURL)
            }
        }
    }

    func testSameMarketingVersionDetectsHigherTestFlightBuild() async throws {
        let result = try await beta(.mobile).check(channel: .testFlight, installed: installed, now: now)
        XCTAssertEqual(result, .testFlight(build: 19))
    }

    func testUploadFailureOnMacDoesNotOfferAnIOSBuild() async throws {
        let result = try await beta(.mac).check(channel: .testFlight, installed: installed, now: now)
        XCTAssertEqual(result, .upToDate)
    }

    func testNeverOfferTestFlightDowngrade() async throws {
        for number in ["19", "100"] {
            let local = AppUpdates.Installed(version: "0.1.0", build: number)
            let result = try await beta(.mobile).check(channel: .testFlight, installed: local, now: now)
            XCTAssertEqual(result, .upToDate)
        }
    }

    func testDoNotCompareIndependentDeveloperBuildNumbers() async throws {
        let result = try await beta(.mac).check(channel: .development, installed: installed, now: now)
        XCTAssertEqual(result, .development(testFlightBuild: 18))
    }

    func testExpiredOrMissingUploadsAreNotReportedAsCurrent() async throws {
        do {
            _ = try await beta(.mobile).check(channel: .testFlight, installed: installed,
                                               now: now.addingTimeInterval(90 * 86_400))
            XCTFail("Expired build was counted")
        } catch AppUpdates.CheckError.noUpload {}
    }

    func testLimitedAndIncompleteResponsesFailClosed() async throws {
        for code in [403, 429, 503, 200] {
            let client = AppUpdates { request in self.response(request.url!, "{}", status: code) }
            do {
                _ = try await client.check(channel: .testFlight, installed: installed, now: now)
                XCTFail("Missing information must not report an update or success")
            } catch AppUpdates.CheckError.rateLimited {
                XCTAssertTrue([403, 429].contains(code))
            } catch AppUpdates.CheckError.unavailable {
                XCTAssertEqual(code, 503)
            } catch is DecodingError {
                XCTAssertEqual(code, 200)
            }
        }
    }

    private func store(_ version: String, kind: String = "software",
                       bundle: String = AppUpdates.bundleID, platform: AppUpdates.Platform = .mobile) -> AppUpdates {
        AppUpdates(platform: platform) { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "itunes.apple.com")
            XCTAssertTrue(url.query?.contains("country=JP") == true)
            let entity = platform == .mac ? "macSoftware" : "software"
            XCTAssertTrue(url.query?.contains("entity=" + entity) == true)
            return self.response(url, """
            {"results":[{"trackId":\(AppUpdates.appleID),"bundleId":"\(bundle)","version":"\(version)","kind":"\(kind)"}]}
            """)
        }
    }

    func testStoreVersionUsesNumericComponentsAndIgnoresBuildNumber() async throws {
        let local = AppUpdates.Installed(version: "1.9", build: "999")
        let newer = try await store("1.10.0").storeUpdate(installed: local, storefront: "JPN")
        XCTAssertEqual(newer, .appStore(version: "1.10.0"))
        for version in ["1.9.0", "1.8.12"] {
            let result = try await store(version).storeUpdate(installed: local, storefront: "JPN")
            XCTAssertEqual(result, .upToDate)
        }
    }

    func testMacStoreRejectsMobileVersionEvenWhenTheAppIDMatches() async throws {
        let mac = store("0.2", kind: "mac-software", platform: .mac)
        let result = try await mac.storeUpdate(installed: installed, storefront: "JPN")
        XCTAssertEqual(result, .appStore(version: "0.2"))
        do {
            _ = try await store("0.3", platform: .mac).storeUpdate(installed: installed, storefront: "JPN")
            XCTFail("A universal listing returned the mobile version")
        } catch AppUpdates.CheckError.notListed {}
    }

    func testMissingInstalledBuildIsNotTreatedAsZero() async throws {
        let missing = AppUpdates.Installed(version: "0.1.0", build: "—")
        do {
            _ = try await beta(.mobile).check(channel: .testFlight, installed: missing, now: now)
            XCTFail("Missing build number was accepted")
        } catch AppUpdates.CheckError.invalidVersion {}
    }

    func testRejectUnrelatedListingAndMalformedVersions() async throws {
        for client in [store("9.0", bundle: "com.example.other"), store("9.0", kind: "mac-software")] {
            do {
                _ = try await client.storeUpdate(installed: installed, storefront: "JPN")
                XCTFail("Another app or platform must not be offered")
            } catch AppUpdates.CheckError.notListed {}
        }
        for version in ["", "1.", "1...2", "1.4-beta", "-1", "1.2.3.4"] {
            do {
                _ = try await store(version).storeUpdate(installed: installed, storefront: "JPN")
                XCTFail("Accepted invalid version")
            } catch AppUpdates.CheckError.invalidVersion {}
        }
    }
}
