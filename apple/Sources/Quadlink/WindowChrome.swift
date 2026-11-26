import SwiftUI

/// The window itself, for what SwiftUI doesn't reach: a black background behind the title bar,
/// and a fixed size for the benchmark.
struct WindowChrome: NSViewRepresentable {
    func makeNSView(context _: Context) -> ChromeView { ChromeView() }
    func updateNSView(_: ChromeView, context _: Context) {}
}

final class ChromeView: NSView {
    private var configured = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !configured else { return }
        configured = true
        window.backgroundColor = .black
        // the benchmark needs the same window every run, not the one saved from use. It passes
        // `-windowSize 1400x700`, which AppKit files under the defaults; bare numbers would read
        // as files to open, and SwiftUI then opens no window
        let size = UserDefaults.standard.string(forKey: "windowSize")?.split(separator: "x").compactMap { Double($0) }
        if let size, size.count == 2 {
            window.setContentSize(NSSize(width: size[0], height: size[1]))
            window.center()
        }
    }

    override func hitTest(_: NSPoint) -> NSView? { nil }
}
