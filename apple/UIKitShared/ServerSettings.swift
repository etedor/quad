import QuadCore
import SwiftUI

/// The server this device uses, one found by discovery or a typed base URL, and the video's
/// Crop Black Bars and Glow in Bars.
struct ServerSettings: View {
    let address: ServerAddress
    let browser: ServerBrowser
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var error: String?
    @AppStorage(cropBarsKey) private var cropBars = true
    @AppStorage(barGlowKey) private var barGlow = CroppedVideoDefaults.barGlow

    var body: some View {
        NavigationStack {
            Form {
                Section("Found on this network") {
                    if browser.found.isEmpty {
                        Text("No servers found").foregroundStyle(.secondary)
                    }
                    ForEach(browser.found) { s in
                        Button {
                            address.use(s.url)
                            dismiss()
                        } label: {
                            LabeledContent(s.name, value: s.url.absoluteString)
                        }
                    }
                }
                Section {
                    TextField("URL", text: $typed, prompt: Text("https://quad.example.net/"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .onSubmit(useTyped)
                    if let error {
                        Text(error).foregroundStyle(.red)
                    }
                    Button("Use This Server", action: useTyped)
                } header: {
                    Text("Other server")
                } footer: {
                    Text("Now: \(address.base.absoluteString)")
                }
                Section("Video") {
                    Toggle("Crop Black Bars", isOn: $cropBars)
                    // tvOS has no slider; tenths are as fine as the dim needs
                    Picker("Glow in Bars", selection: $barGlow) {
                        ForEach(0...10, id: \.self) { tenth in
                            Text(Double(tenth) / 10, format: .percent).tag(Double(tenth) / 10)
                        }
                    }
                    .disabled(!cropBars)
                }
            }
            .navigationTitle("Settings")
        }
        .onAppear {
            typed = address.base.absoluteString
            browser.start()
        }
        .onDisappear { browser.stop() }
    }

    private func useTyped() {
        switch ServerURL.parse(typed) {
        case let .success(url):
            error = nil
            address.use(url)
            dismiss()
        case let .failure(e):
            error = e.message
        }
    }
}
