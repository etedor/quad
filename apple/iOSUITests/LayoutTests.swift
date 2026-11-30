import XCTest

/// After a rotation and a change of layout, each tile's video fills its slot, the tiles use the
/// whole screen, and the labels and the bar stay in the safe area.
final class LayoutTests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = true
        app.launch()
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private func choose(_ title: String) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let layouts = app.buttons["Layouts"]
        XCTAssertTrue(layouts.waitForExistence(timeout: 3))
        layouts.tap()
        let item = app.buttons[title]
        XCTAssertTrue(item.waitForExistence(timeout: 3), "the Layouts menu offers \(title)")
        item.tap()
    }

    /// The safe area, as the wall reports it.
    private var safe: CGRect {
        let v = (app.otherElements["wall"].value as? String ?? "").split(separator: " ").compactMap { Double($0) }
        return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : .null
    }

    /// Every shown tile's video, as AVKit reports it, has the tile's frame, inside the screen;
    /// every label and the bar lie in the safe area. Returns the tiles' frames.
    @discardableResult
    private func videosFillTiles(_ name: String) -> [CGRect] {
        sleep(4)
        let screen = app.windows.firstMatch.frame, safe = safe
        XCTAssertFalse(safe.isNull, "\(name): the wall reports its safe area")
        print("SAFE \(name) screen \(screen) safe \(safe)")
        func inside(_ r: CGRect, _ box: CGRect) -> Bool { box.insetBy(dx: -1, dy: -1).contains(r) }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let bar = app.buttons["Layouts"].frame
        XCTAssertTrue(inside(bar, safe), "\(name): the bar \(bar) in the safe area \(safe)")
        var frames: [CGRect] = []
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        for n in 1...4 {
            let tile = app.otherElements["tile-\(n)"]
            guard tile.exists else { continue }
            let video = tile.descendants(matching: .any).matching(NSPredicate(format: "label == 'Video'")).firstMatch
            XCTAssertTrue(video.exists, "\(name): tile \(n) has a video")
            let t = tile.frame, v = video.frame
            print("TILE \(name) \(n) tile \(t) video \(v)")
            frames.append(t)
            XCTAssertTrue(inside(t, screen), "\(name): tile \(n) \(t) on the screen \(screen)")
            let label = app.descendants(matching: .any)["label-\(n)"].frame
            XCTAssertTrue(inside(label, safe), "\(name): label \(n) \(label) in the safe area \(safe)")
            XCTAssertEqual(v.minX, t.minX, accuracy: 1, "\(name): tile \(n) video \(v) in \(t)")
            XCTAssertEqual(v.minY, t.minY, accuracy: 1, "\(name): tile \(n) video \(v) in \(t)")
            XCTAssertEqual(v.width, t.width, accuracy: 1, "\(name): tile \(n) video \(v) in \(t)")
            XCTAssertEqual(v.height, t.height, accuracy: 1, "\(name): tile \(n) video \(v) in \(t)")
        }
        return frames
    }

    func testLandscapeOneLargeThreeSmall() {
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        choose("1 large, 3 small")
        let tiles = videosFillTiles("landscape 1 large, 3 small")
        // the large tile and the column beside it span the whole screen, notch side included
        let screen = app.windows.firstMatch.frame
        XCTAssertEqual(tiles.map(\.minX).min() ?? -1, screen.minX, accuracy: 1, "tiles reach the screen's left edge")
        XCTAssertEqual(tiles.map(\.maxX).max() ?? -1, screen.maxX, accuracy: 1, "tiles reach the screen's right edge")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        choose("2 large, 2 small")
        videosFillTiles("portrait 2 large, 2 small")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        videosFillTiles("landscape again")
    }
}
