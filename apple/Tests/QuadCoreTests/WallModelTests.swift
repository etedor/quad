import CoreGraphics
import Foundation
import Testing
@testable import QuadCore

// an absolute suite name keeps the plist in the temporary folder, not ~/Library/Preferences
private func fresh() -> UserDefaults {
    UserDefaults(suiteName: NSTemporaryDirectory() + "quad-test-\(UUID().uuidString)")!
}

@Test func startsSilent() {
    let m = WallModel(defaults: fresh())
    #expect(m.audible == nil)
    #expect(m.lastAudible == 1)
}

@Test func restoresSavedState() {
    let d = fresh()
    d.set(3, forKey: "audible")
    let m = WallModel(defaults: d)
    #expect(m.audible == 3)
}

@Test func chooseAudioTogglesAndMuteRemembers() {
    let m = WallModel(defaults: fresh())
    m.chooseAudio(3)
    #expect(m.audible == 3)
    m.chooseAudio(3)
    #expect(m.audible == nil)
    m.toggleMute()
    #expect(m.audible == 3)
    m.toggleMute()
    #expect(m.audible == nil)
}

@Test func placementsPutSlotOneInTheLargestTile() {
    let m = WallModel(defaults: fresh())
    m.resize(to: CGSize(width: 1600, height: 900))
    let p = m.placements
    #expect(!p.isEmpty)
    #expect(p.first?.slot == 1)
    let largest = p.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    #expect(largest?.slot == p.first?.slot)
    #expect(p.map(\.slot) == Array(WallModel.slots.prefix(p.count)))
}

@Test func chosenLayoutSurvivesAResize() {
    let m = WallModel(defaults: fresh())
    m.resize(to: CGSize(width: 1600, height: 900))
    m.choose(index: m.layouts.count - 1)
    let picked = m.layout!
    m.resize(to: CGSize(width: 1680, height: 945))
    let now = m.layout!
    #expect(now.sig == picked.sig || now.kind == picked.kind)
}

@Test func aLayoutWithFewerTilesShowsTheFirstSlots() throws {
    let m = WallModel(defaults: fresh())
    m.resize(to: CGSize(width: 1600, height: 900))
    let one = try #require(m.layouts.firstIndex { $0.count == 1 })
    m.choose(index: one)
    #expect(m.placements.map(\.slot) == [1])
}

@Test func audioItemIsMuteOnlyOnTheHeardTile() {
    let m = WallModel(defaults: fresh())
    let listen = WallModel.AudioItem(title: "Listen", symbol: "speaker.wave.2")
    let mute = WallModel.AudioItem(title: "Mute", symbol: "speaker.slash")
    #expect(WallModel.slots.map(m.audioItem(for:)) == [listen, listen, listen, listen])
    m.chooseAudio(3)
    #expect(WallModel.slots.map(m.audioItem(for:)) == [listen, listen, mute, listen])
    m.chooseAudio(3)
    #expect(m.audible == nil)
    #expect(m.audioItem(for: 3) == listen)
}

@Test func speakerButtonMutesAndUnmutesTheLastTile() {
    let m = WallModel(defaults: fresh())
    #expect(m.muteItem == .init(title: "Unmute", symbol: "speaker.slash"))
    m.toggleMute()
    #expect(m.audible == 1)
    #expect(m.muteItem == .init(title: "Mute", symbol: "speaker.wave.2"))
    m.chooseAudio(3)
    m.toggleMute()
    #expect(m.audible == nil)
    #expect(m.audioItem(for: 3).title == "Listen")
    m.toggleMute()
    #expect(m.audible == 3)
    #expect(m.audioItem(for: 3).title == "Mute")
}
