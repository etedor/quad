import XCTest

/// Swipes between the tile labels and the bar with the Siri Remote, in the simulator, in the
/// layouts with four tiles.
final class FocusTests: XCTestCase {
    let app = XCUIApplication()
    let remote = XCUIRemote.shared
    let bar = ["layouts", "speaker", "server"]

    private func launch(kind: String) {
        continueAfterFailure = false
        app.launchArguments = ["-sig", "none", "-kind", kind]
        app.launch()
        remote.press(.right)  // shows the controls if they hid
    }

    /// The focused element: a bar button's identifier, or "label" for a tile label.
    private func focused() -> String {
        let e = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        guard e.exists else { return "none" }
        // the label menus expose no identifier of their own to UI tests, so anything else is one
        return bar.contains(e.identifier) ? e.identifier : "label"
    }

    /// From a label, down reaches the bar; from the bar, up reaches a label.
    private func crossBothWays(kind: String) {
        launch(kind: kind)
        XCTAssertEqual(focused(), "label", "\(kind): start")
        for _ in 0..<3 where !bar.contains(focused()) { remote.press(.down) }
        XCTAssertTrue(bar.contains(focused()), "\(kind): down from the labels ends on \(focused())")
        remote.press(.up)
        XCTAssertEqual(focused(), "label", "\(kind): up from the bar")
    }

    func testFourEqual() { crossBothWays(kind: "4 streams, 4 large") }
    func testOneLargeThreeSmall() { crossBothWays(kind: "4 streams, 1 large") }
}
