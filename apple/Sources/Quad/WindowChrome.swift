import QuadCore
import SwiftUI

/// The window itself, for what SwiftUI doesn't reach: a black background behind the title bar,
/// a fixed size for the benchmark, and the close, minimize and zoom buttons, which fade with the
/// controls as QuickTime's do.
struct WindowChrome: NSViewRepresentable {
    var controlsVisible: Bool
    // SwiftUI's hover tracking reports only while the window is key, so an always-active
    // tracking area also covers an inactive window
    var onPointer: ((CGPoint?) -> Void)?
    var onButtonsFrame: ((CGRect) -> Void)?

    func makeNSView(context _: Context) -> ChromeView {
        let view = ChromeView()
        view.onPointer = onPointer
        view.onButtonsFrame = onButtonsFrame
        return view
    }

    func updateNSView(_ view: ChromeView, context _: Context) {
        view.setButtons(visible: controlsVisible)
        view.onPointer = onPointer
        view.onButtonsFrame = onButtonsFrame
    }
}

final class ChromeView: NSView {
    private var configured = false
    var onPointer: ((CGPoint?) -> Void)?
    var onButtonsFrame: ((CGRect) -> Void)?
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

    override func layout() {
        super.layout()
        reportButtonsFrame()
    }

    override func mouseMoved(with event: NSEvent) { reportPointer(event) }
    override func mouseEntered(with event: NSEvent) { reportPointer(event) }
    override func mouseExited(with event: NSEvent) {
        debugLog.notice("pointer exit at \(event.timestamp) stale \(event.timestamp < self.staleBefore)")
        guard event.timestamp >= staleBefore else { return }
        onPointer?(nil)
    }

    private func reportPointer(_ event: NSEvent) {
        let stale = event.timestamp < staleBefore
        if event.type != .mouseMoved || stale {
            debugLog.notice("pointer \(event.type == .mouseEntered ? "enter" : "move", privacy: .public) at \(event.timestamp) stale \(stale)")
        }
        guard !stale else { return }
        let p = convert(event.locationInWindow, from: nil)
        onPointer?(CGPoint(x: p.x, y: bounds.height - p.y))
    }

    /// An open menu holds back this view's tracking events, then delivers them all at once when
    /// it closes: every crossing between the menu and the window arrives as an exit and an enter
    /// in the same instant, and the controls blink. Those events are dropped, and the pointer's
    /// place now is reported in their stead.
    private func menuEnded() {
        staleBefore = ProcessInfo.processInfo.systemUptime
        guard let window else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        debugLog.notice("menu ended at \(self.staleBefore), pointer inside \(self.bounds.contains(p))")
        onPointer?(bounds.contains(p) ? CGPoint(x: p.x, y: bounds.height - p.y) : nil)
    }

    // the buttons' container stays anchored to the top-left corner across a resize, so its
    // frame in top-left (wall) points is stable even though the window uses bottom-left origin
    private func reportButtonsFrame() {
        guard let buttons = window?.standardWindowButton(.closeButton)?.superview else { return }
        let inWindow = buttons.convert(buttons.bounds, to: nil)
        let inChrome = convert(inWindow, from: nil)
        onButtonsFrame?(CGRect(x: inChrome.minX, y: bounds.height - inChrome.maxY, width: inChrome.width, height: inChrome.height))
    }

    func setButtons(visible: Bool) {
        guard let buttons = window?.standardWindowButton(.closeButton)?.superview,
              (buttons.alphaValue > 0.5) != visible else { return }
        if visible { buttons.isHidden = false }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = visible ? 0.15 : 0.4
            buttons.animator().alphaValue = visible ? 1 : 0
        }, completionHandler: {
            // faded buttons mustn't keep taking clicks
            if !visible, buttons.alphaValue == 0 { buttons.isHidden = true }
        })
    }

    override func hitTest(_: NSPoint) -> NSView? { nil }
}
