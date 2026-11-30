import AVFoundation
import QuadCore
import SwiftUI

@main
struct QuadApp: App {
    @State private var model = WallModel()
    @State private var address: ServerAddress
    @State private var client: WallClient
    @State private var tiles: [TileModel]
    @State private var browser = ServerBrowser()

    init() {
        // the heard tile plays with the silent switch on, as a video app's sound does
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let address = ServerAddress()
        _address = State(initialValue: address)
        _client = State(initialValue: WallClient(base: address.base))
        _tiles = State(initialValue: WallModel.slots.map { TileModel(slot: $0, base: address.base) })
    }

    var body: some Scene {
        WindowGroup {
            PhoneWall(model: model, client: client, tiles: tiles, address: address, browser: browser)
                .onChange(of: address.base) { _, base in
                    client.setBase(base)
                    tiles.forEach { $0.setBase(base) }
                }
        }
    }
}
