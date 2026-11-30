import XCTest

/// Taps on the wall in the simulator: a tap shows the controls after they fade, and a tap on a
/// label opens its tile's menu, in portrait and landscape.
final class WallTests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        app.launch()
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    /// The bar's Layouts button; Speaker's symbol reads as not hittable even while it shows.
    private var bar: XCUIElement { app.buttons["Layouts"] }

    /// Waits for the controls to fade, taps the wall, and opens the first tile's menu.
    private func tapWakesAndLabelOpensMenu(_ name: String) {
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "\(name): the bar shows at launch")
        XCTAssertTrue(bar.isHittable, "\(name): the bar can be tapped at launch")
        sleep(5)  // past the 3 s idle hide
        XCTAssertFalse(bar.isHittable, "\(name): the bar fades")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        let shown = expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: bar)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 2), .completed, "\(name): a tap shows the bar")
        let label = app.descendants(matching: .any)["label-1"]
        XCTAssertTrue(label.waitForExistence(timeout: 2), "\(name): tile 1's label")
        label.tap()
        XCTAssertTrue(app.buttons["Swap"].waitForExistence(timeout: 3), "\(name): the label opens its menu")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testPortrait() {
        XCUIDevice.shared.orientation = .portrait
        tapWakesAndLabelOpensMenu("portrait")
    }

    func testLandscape() {
        XCUIDevice.shared.orientation = .landscapeLeft
        tapWakesAndLabelOpensMenu("landscape")
    }
}
