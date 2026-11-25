import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!

    func applicationDidFinishLaunching(_: Notification) {
        let wall = PlayerWall(frame: NSRect(x: 0, y: 0, width: 1280, height: 720))
        window = NSWindow(
            contentRect: wall.frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Quadlink"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .black
        window.contentView = wall
        // the benchmark needs the same window every run, not the one saved from use
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--size"), i + 2 < args.count,
           let w = Double(args[i + 1]), let h = Double(args[i + 2]) {
            window.setContentSize(NSSize(width: w, height: h))
            window.center()
        } else {
            window.setFrameAutosaveName("Quadlink")
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(wall)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
