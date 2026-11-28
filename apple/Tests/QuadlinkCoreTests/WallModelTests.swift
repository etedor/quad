import CoreGraphics
import Foundation
import Testing
@testable import QuadlinkCore

// an absolute suite name keeps the plist in the temporary folder, not ~/Library/Preferences
private func fresh() -> UserDefaults {
    UserDefaults(suiteName: NSTemporaryDirectory() + "quadlink-test-\(UUID().uuidString)")!
}

@Test func startsInSlotOrderAndSilent() {
    let m = WallModel(defaults: fresh())
    #expect(m.visible == [1, 2, 3, 4])
    #expect(m.hidden.isEmpty)
    #expect(m.audible == nil)
    #expect(m.lastAudible == 1)
}

@Test func restoresSavedState() {
    let d = fresh()
    d.set([2], forKey: "hidden")
    d.set(3, forKey: "audible")
    let m = WallModel(defaults: d)
    #expect(m.hidden == [2])
    #expect(m.audible == 3)
}

@Test func hiddenSlotIsNotHeard() {
    let m = WallModel(defaults: fresh())
    m.setAudible(2)
    m.toggleHidden(2)
    #expect(m.heard == nil)
    m.toggleHidden(2)
    #expect(m.heard == 2)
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

@Test func placementsPutTheFirstVisibleSlotInTheLargestTile() {
    let m = WallModel(defaults: fresh())
    m.resize(to: CGSize(width: 1600, height: 900))
    let p = m.placements
    #expect(!p.isEmpty)
    #expect(p.first?.slot == m.visible.first)
    let largest = p.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    #expect(largest?.slot == p.first?.slot)
    #expect(Set(p.map(\.slot)).isSubset(of: Set(m.visible)))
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
