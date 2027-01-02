import XCTest

final class LookTests: XCTestCase {
    func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    func testLook() {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["--pi-remote-demo", "busy"]
        app.launch()
        let line = app.staticTexts["3件のコマンドを実行中"]
        let button = app.buttons.matching(NSPredicate(format: "label CONTAINS '3件のコマンドを実行中'")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 20) || line.exists)
        sleep(1)
        for i in 0..<8 { shot("shine-\(i)"); usleep(150_000) }
        let jump = app.buttons["最新のメッセージへ移動"]
        XCTAssertFalse(jump.exists)
        func drag(_ from: Double, _ to: Double) {
            app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: from))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: to)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        drag(0.4, 0.55); sleep(1); shot("near"); XCTAssertFalse(jump.exists)
        drag(0.25, 0.85); drag(0.25, 0.85); sleep(1); shot("far"); print("FAR", jump.exists)
        XCTAssertTrue(jump.exists)
        if jump.exists { jump.tap(); sleep(2) }
        shot("back"); XCTAssertFalse(jump.exists)
        print("LINKS", app.links.allElementsBoundByIndex.map(\.label), app.debugDescription)
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        for (i, text) in ["tachyon-ai/pull/79", "pi-rs/pull/30"].enumerated() {
            let link = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).allElementsBoundByIndex.last
            guard let link else { XCTFail("none \(text)"); continue }
            link.coordinate(withNormalizedOffset: .init(dx: 0.4, dy: 0.5)).tap()
            XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 10), text)
            shot("opened-\(i)")
            app.activate(); sleep(1)
        }
        shot("end")
    }
}
