import Foundation
import Testing
@testable import QuadlinkCore

// the contract's own fixture, read in place so the two never drift apart
private func fixture() throws -> WallState {
    let url = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "../api/fixtures/state.json")
    return try WallState.decode(Data(contentsOf: url))
}

@Test func decodesTheFixture() throws {
    let s = try fixture()
    #expect(s.v == 3)
    #expect(s.slots.map(\.slot) == [1, 2, 3, 4])
    #expect(s.slots[0] == .init(slot: 1, channel: "alpha", displayName: "Alpha", category: "Valorant"))
    #expect(s.slots[2].channel == nil)
    #expect(s.channels.count == 9)
}

@Test func candidatesFollowTheContractRule() throws {
    #expect(try fixture().candidates.map(\.channel) == ["echo", "delta", "hotel"])
}

@Test func swapEntriesListTheOtherSlotsInSlotOrder() throws {
    let s = try fixture()
    for slot in WallModel.slots {
        #expect(WallState.swapEntries(for: slot, in: s).map(\.slot) == WallModel.slots.filter { $0 != slot })
    }
    #expect(WallState.swapEntries(for: 1, in: s) == [
        .init(slot: 2, title: "Bravo", subtitle: nil),
        .init(slot: 3, title: "Slot 3", subtitle: nil),
        .init(slot: 4, title: "Charlie", subtitle: "Counter-Strike"),
    ])
    #expect(WallState.swapEntries(for: 3, in: s).map(\.title) == ["Alpha", "Bravo", "Charlie"])
}

@Test func swapEntriesWithoutStateAreSlotNumbers() {
    #expect(WallState.swapEntries(for: 2, in: nil) == [
        .init(slot: 1, title: "Slot 1", subtitle: nil),
        .init(slot: 3, title: "Slot 3", subtitle: nil),
        .init(slot: 4, title: "Slot 4", subtitle: nil),
    ])
}
