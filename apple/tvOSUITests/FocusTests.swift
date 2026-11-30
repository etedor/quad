import XCTest

/// Swipes between the tile labels and the bar with the Siri Remote, in the simulator, in the
/// layouts with four tiles.
final class FocusTests: XCTestCase {
    let app = XCUIApplication()
    let remote = XCUIRemote.shared
    let bar = ["layouts", "speaker", "server"]
    let named = ["layouts", "speaker", "server", "listen"]

    private func launch(kind: String) {
        continueAfterFailure = false
        app.launchArguments = ["-sig", "none", "-kind", kind]
        app.launch()
        remote.press(.up)  // shows the controls if they hid; nothing sits above the first label
    }

    /// The focused element: a bar or Listen button's identifier, or "label" for a tile label.
    private func focused() -> String {
        let focus = NSPredicate(format: "hasFocus == true")
        let e = app.descendants(matching: .any).element(matching: focus)
        guard e.exists else { return "none" }
        // focus can sit on a button's inner view, which carries no identifier
        let button = app.buttons.containing(focus).firstMatch
        let id = named.contains(e.identifier) ? e.identifier : button.exists ? button.identifier : ""
        return named.contains(id) ? id : "label"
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

    /// From a label, right reaches its Listen button; from the button, down reaches the bar, and up
    /// returns to the item focus left the tiles from.
    private func listenThenBar(kind: String) {
        launch(kind: kind)
        XCTAssertEqual(focused(), "label", "\(kind): start")
        remote.press(.right)
        XCTAssertEqual(focused(), "listen", "\(kind): right from a label")
        var left = "listen"
        for _ in 0..<3 where !bar.contains(focused()) {
            left = focused()
            remote.press(.down)
        }
        XCTAssertTrue(bar.contains(focused()), "\(kind): down from the Listen buttons ends on \(focused())")
        remote.press(.up)
        XCTAssertEqual(focused(), left, "\(kind): up from the bar returns to the item it left")
    }

    /// As on a television left alone: the controls hide, then a click wakes them, focus lands on
    /// a control, and a swipe moves it on.
    private func wakeFromHidden(kind: String, press: XCUIRemote.Button) {
        continueAfterFailure = false
        app.launchArguments = ["-sig", "none", "-kind", kind]
        app.launch()
        sleep(5)  // past the 3 s idle hide
        remote.press(press)
        let first = focused()
        XCTAssertTrue(first == "label" || named.contains(first), "\(kind): after waking, focus is on \(first)")
        for _ in 0..<3 where !bar.contains(focused()) { remote.press(.down) }
        XCTAssertTrue(bar.contains(focused()), "\(kind): down after waking ends on \(focused())")
        remote.press(.up)
        XCTAssertNotEqual(focused(), "none", "\(kind): up from the bar after waking")
    }

    func testFourEqual() { crossBothWays(kind: "4 streams, 4 large") }
    func testOneLargeThreeSmall() { crossBothWays(kind: "4 streams, 1 large") }
    func testFourEqualListen() { listenThenBar(kind: "4 streams, 4 large") }
    func testOneLargeThreeSmallListen() { listenThenBar(kind: "4 streams, 1 large") }
    func testWakeWithSelect() { wakeFromHidden(kind: "4 streams, 4 large", press: .select) }
    func testWakeWithSwipe() { wakeFromHidden(kind: "4 streams, 4 large", press: .right) }
}
