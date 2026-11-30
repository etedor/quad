import SwiftUI

/// The window itself, for what SwiftUI doesn't reach: a fixed size for the benchmark, and the
/// close, minimize and zoom buttons, which fade with the controls as QuickTime's do.
struct WindowChrome: NSViewRepresentable {
    var controlsVisible: Bool
    var onButtonsFrame: ((CGRect) -> Void)?
    /// Whether any of the window shows on screen: false while it is miniaturised, hidden, covered,
    /// on another Space or closed.
    var onVisible: ((Bool) -> Void)?

    func makeNSView(context _: Context) -> ChromeView {
        let view = ChromeView()
        view.onButtonsFrame = onButtonsFrame
        view.onVisible = onVisible
        return view
    }

    func updateNSView(_ view: ChromeView, context _: Context) {
        view.setButtons(visible: controlsVisible)
        view.onButtonsFrame = onButtonsFrame
        view.onVisible = onVisible
    }
}

final class ChromeView: NSView {
    private var configured = false
    var onButtonsFrame: ((CGRect) -> Void)?
    var onVisible: ((Bool) -> Void)?
    private var watchers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchers.forEach(NotificationCenter.default.removeObserver)
        watchers = []
        if let window {
            let center = NotificationCenter.default
            watchers = [
                center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    self?.onVisible?(window?.occlusionState.contains(.visible) ?? false)
                },
                center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    self?.onVisible?(false)
                },
            ]
        }
        guard let window, !configured else { return }
        configured = true
        // the benchmark needs the same window every run, and SwiftUI's defaultSize yields to a
        // restored frame. It passes `-windowSize 1400x700`, which AppKit files under the defaults;
        // bare numbers would read as files to open, and SwiftUI then opens no window
        let size = UserDefaults.standard.string(forKey: "windowSize")?.split(separator: "x").compactMap { Double($0) }
        if let size, size.count == 2 {
            window.setContentSize(NSSize(width: size[0], height: size[1]))
            window.center()
        }
    }

    override func layout() {
        super.layout()
        reportButtonsFrame()
    }

    // the buttons' container stays anchored to the top-left corner across a resize, so its
    // frame in top-left (wall) points is stable even though the window uses bottom-left origin
    private func reportButtonsFrame() {
        guard let buttons = window?.standardWindowButton(.closeButton)?.superview else { return }
        let inWindow = buttons.convert(buttons.bounds, to: nil)
        let inChrome = convert(inWindow, from: nil)
        onButtonsFrame?(CGRect(x: inChrome.minX, y: bounds.height - inChrome.maxY, width: inChrome.width, height: inChrome.height))
    }

    // SwiftUI has no API to hide or fade the window buttons, so this one stays AppKit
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
