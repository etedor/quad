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
        NSApp.mainMenu = mainMenu(wall: wall)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(wall)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }

    // the View menu's items act on the player view through the responder chain; the Layouts
    // submenu is filled by the view as it opens, since the layouts change with the window
    private func mainMenu(wall: PlayerWall) -> NSMenu {
        let main = NSMenu()

        let app = NSMenu(title: "Quadlink")
        app.addItem(withTitle: "About Quadlink", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Quadlink", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Quadlink", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let view = NSMenu(title: "View")
        let layouts = NSMenu(title: "Layouts")
        layouts.delegate = wall
        view.addItem(withTitle: "Layouts", action: nil, keyEquivalent: "").submenu = layouts
        view.addItem(.separator())
        for slot in 1...4 {
            let item = view.addItem(withTitle: "Show Slot \(slot)", action: #selector(PlayerWall.toggleSlot(_:)), keyEquivalent: "\(slot)")
            item.keyEquivalentModifierMask = []
            item.tag = slot
        }
        view.addItem(.separator())
        let mute = view.addItem(withTitle: "Mute", action: #selector(PlayerWall.toggleMute(_:)), keyEquivalent: "m")
        mute.keyEquivalentModifierMask = []
        let widths = NSMenu(title: "Minimum Width")
        for w in PlayerWall.widths {
            widths.addItem(withTitle: "\(Int(w)) pt", action: #selector(PlayerWall.setMinimumWidth(_:)), keyEquivalent: "")
                .tag = Int(w)
        }
        widths.addItem(.separator())
        widths.addItem(withTitle: "Smaller", action: #selector(PlayerWall.narrowerMinimum(_:)), keyEquivalent: "[")
            .keyEquivalentModifierMask = []
        widths.addItem(withTitle: "Larger", action: #selector(PlayerWall.widerMinimum(_:)), keyEquivalent: "]")
            .keyEquivalentModifierMask = []
        view.addItem(withTitle: "Minimum Width", action: nil, keyEquivalent: "").submenu = widths
        view.addItem(.separator())
        let full = view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        full.keyEquivalentModifierMask = [.command, .control]

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window

        for menu in [app, view, window] {
            main.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
        }
        return main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
