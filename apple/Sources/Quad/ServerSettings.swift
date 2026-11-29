import QuadCore
import SwiftUI

/// The server this Mac uses: one found by discovery, or a typed base URL.
struct ServerSettings: View {
    let address: ServerAddress
    let browser: ServerBrowser

    private enum Choice: Hashable {
        case found(URL)
        case other
    }

    @State private var choice = Choice.other
    @State private var typed = ""
    @State private var error: String?

    var body: some View {
        Form {
            Picker("Server", selection: $choice) {
                ForEach(browser.found) { s in
                    Text(s.name).tag(Choice.found(s.url))
                }
                Text("Other…").tag(Choice.other)
            }
            if choice == .other {
                TextField("URL", text: $typed, prompt: Text("https://quad.example.net/"))
                    .onSubmit(useTyped)
                if let error {
                    Text(error).foregroundStyle(.red)
                }
                Button("Use This Server", action: useTyped)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .onAppear {
            browser.start()
            typed = address.base.absoluteString
            choice = browser.found.first { $0.url == address.base }.map { .found($0.url) } ?? .other
        }
        .onDisappear { browser.stop() }
        .onChange(of: choice) { _, c in
            if case let .found(url) = c { address.use(url) }
        }
    }

    private func useTyped() {
        switch ServerURL.parse(typed) {
        case let .success(url):
            error = nil
            typed = url.absoluteString
            address.use(url)
        case let .failure(e):
            error = e.message
        }
    }
}
