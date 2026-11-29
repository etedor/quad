import SwiftUI

/// The window itself, for what SwiftUI doesn't reach: a black background, a fixed size for the
/// benchmark, and the pointer over the wall.
struct WindowChrome: NSViewRepresentable {
    // SwiftUI's hover tracking reports only while the window is key, so an always-active
    // tracking area also covers an inactive window
    var onPointer: ((CGPoint?) -> Void)?

    func makeNSView(context _: Context) -> ChromeView {
        let view = ChromeView()
        view.onPointer = onPointer
        return view
    }

    func updateNSView(_ view: ChromeView, context _: Context) {
        view.onPointer = onPointer
    }
}

final class ChromeView: NSView {
    private var configured = false
    var onPointer: ((CGPoint?) -> Void)?
    private var pointerArea: NSTrackingArea?
    // pointer events that happened before the last menu closed; see `menuEnded`
    private var staleBefore: TimeInterval = 0
    private var menuEnd: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !configured else { return }
        configured = true
        menuEnd = NotificationCenter.default.addObserver(
            forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.menuEnded() }
        window.backgroundColor = .black
        window.acceptsMouseMovedEvents = true
        // the benchmark needs the same window every run, not the one saved from use. It passes
        // `-windowSize 1400x700`, which AppKit files under the defaults; bare numbers would read
        // as files to open, and SwiftUI then opens no window
        let size = UserDefaults.standard.string(forKey: "windowSize")?.split(separator: "x").compactMap { Double($0) }
        if let size, size.count == 2 {
            window.setContentSize(NSSize(width: size[0], height: size[1]))
            window.center()
        } else {
            // SwiftUI's frame save is off with `.restorationBehavior(.disabled)`, which the scene needs
            window.setFrameAutosaveName("Quad")
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseMoved(with event: NSEvent) { reportPointer(event) }
    override func mouseEntered(with event: NSEvent) { reportPointer(event) }
    override func mouseExited(with event: NSEvent) {
        guard event.timestamp >= staleBefore else { return }
        onPointer?(nil)
    }

    private func reportPointer(_ event: NSEvent) {
        guard event.timestamp >= staleBefore else { return }
        let p = convert(event.locationInWindow, from: nil)
        onPointer?(CGPoint(x: p.x, y: bounds.height - p.y))
    }

    /// An open menu holds back this view's tracking events, then delivers them all at once when
    /// it closes: every crossing between the menu and the window arrives as an exit and an enter
    /// in the same instant, and the tile labels blink. Those events are dropped, and the pointer's
    /// place now is reported in their stead.
    private func menuEnded() {
        staleBefore = ProcessInfo.processInfo.systemUptime
        guard let window else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        onPointer?(bounds.contains(p) ? CGPoint(x: p.x, y: bounds.height - p.y) : nil)
    }

    override func hitTest(_: NSPoint) -> NSView? { nil }
}
