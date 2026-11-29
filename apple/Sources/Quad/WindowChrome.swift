import SwiftUI

/// The window itself, for what SwiftUI doesn't reach: a fixed size for the benchmark, the
/// title-bar strip's height, and the close, minimize and zoom buttons, which fade with the
/// controls as QuickTime's do.
struct WindowChrome: NSViewRepresentable {
    var controlsVisible: Bool
    var onButtonsFrame: ((CGRect) -> Void)?
    /// The title-bar strip's height over the content, in points; 0 when the window has none.
    var onTopInset: ((CGFloat) -> Void)? = nil

    func makeNSView(context _: Context) -> ChromeView {
        let view = ChromeView()
        view.onButtonsFrame = onButtonsFrame
        view.onTopInset = onTopInset
        return view
    }

    func updateNSView(_ view: ChromeView, context _: Context) {
        view.setButtons(visible: controlsVisible)
        view.onButtonsFrame = onButtonsFrame
        view.onTopInset = onTopInset
    }
}

final class ChromeView: NSView {
    private var configured = false
    var onButtonsFrame: ((CGRect) -> Void)?
    var onTopInset: ((CGFloat) -> Void)?
    private var topInset: CGFloat?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !configured else { return }
        configured = true
        // the benchmark needs the same window every run, not the one restored from use. It passes
        // `-windowSize 1400x700`, which AppKit files under the defaults; bare numbers would read
        // as files to open, and SwiftUI then opens no window
        let size = UserDefaults.standard.string(forKey: "windowSize")?.split(separator: "x").compactMap { Double($0) }
        if let size, size.count == 2 {
            window.setContentSize(NSSize(width: size[0], height: size[1]))
            window.center()
        }
    }

    override func layout() {
        super.layout()
        reportButtonsFrame()
        reportTopInset()
    }

    // the buttons' container stays anchored to the top-left corner across a resize, so its
    // frame in top-left (wall) points is stable even though the window uses bottom-left origin
    private func reportButtonsFrame() {
        guard let buttons = window?.standardWindowButton(.closeButton)?.superview else { return }
        let inWindow = buttons.convert(buttons.bounds, to: nil)
        let inChrome = convert(inWindow, from: nil)
        onButtonsFrame?(CGRect(x: inChrome.minX, y: bounds.height - inChrome.maxY, width: inChrome.width, height: inChrome.height))
    }

    // the content runs under the hidden title bar; contentLayoutRect is the part it doesn't cover,
    // and in full screen, with the title bar away, it is the whole content
    private func reportTopInset() {
        guard let window, let content = window.contentView else { return }
        let inset = max(0, content.bounds.maxY - window.contentLayoutRect.maxY)
        guard inset != topInset else { return }
        topInset = inset
        // layout runs inside SwiftUI's own pass, so the state change waits for the next turn
        DispatchQueue.main.async { [onTopInset] in onTopInset?(inset) }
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
