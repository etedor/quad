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
        // the benchmark needs the same window every run, not the one saved from use
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--size"), i + 2 < args.count,
           let w = Double(args[i + 1]), let h = Double(args[i + 2]) {
            window.setContentSize(NSSize(width: w, height: h))
            window.center()
        }
    }

    override func hitTest(_: NSPoint) -> NSView? { nil }
}
