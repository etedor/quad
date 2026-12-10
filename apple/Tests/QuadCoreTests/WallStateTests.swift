import Foundation
import Testing
@testable import QuadCore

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
    #expect(s.slots.map(\.slot) == [0, 1, 2, 3])
    #expect(s.slots[0] == .init(slot: 0, channel: "alpha", displayName: "Alpha", category: "Valorant", hold: nil))
    #expect(s.slots[1].hold == "hard")
    #expect(s.slots[2].channel == nil)
    #expect(s.channels.count == 8)
}

@Test func candidatesFollowTheContractRule() throws {
    #expect(try fixture().candidates.map(\.channel) == ["echo", "delta", "hotel"])
}

@Test func swapEntriesListTheOtherTilesInOrder() throws {
    let s = try fixture()
    for tile in WallModel.slots {
        #expect(WallState.swapEntries(for: tile, in: s).map(\.tile) == WallModel.slots.filter { $0 != tile })
    }
    #expect(WallState.swapEntries(for: 1, in: s) == [
        .init(tile: 2, title: "Bravo", subtitle: nil),
        .init(tile: 3, title: "Slot 3", subtitle: nil),
        .init(tile: 4, title: "Charlie", subtitle: "Counter-Strike"),
    ])
    #expect(WallState.swapEntries(for: 3, in: s).map(\.title) == ["Alpha", "Bravo", "Charlie"])
}

@Test func swapEntriesWithoutStateAreSlotNumbers() {
    #expect(WallState.swapEntries(for: 2, in: nil) == [
        .init(tile: 1, title: "Slot 1", subtitle: nil),
        .init(tile: 3, title: "Slot 3", subtitle: nil),
        .init(tile: 4, title: "Slot 4", subtitle: nil),
    ])
}

@Test func actionBodiesUseZeroBasedSlots() {
    #expect(String(decoding: WallState.Action.swap(tile: 1, with: 4).body, as: UTF8.self)
        == #"{"a":0,"action":"swap","b":3}"#)
    #expect(String(decoding: WallState.Action.place(channel: "echo", tile: 2).body, as: UTF8.self)
        == #"{"action":"place","channel":"echo","slot":1}"#)
}

@Test func entryNamesTheStreamInATile() throws {
    let s = try fixture()
    #expect(WallState.entry(for: 4, in: s) == .init(tile: 4, title: "Charlie", subtitle: "Counter-Strike"))
    #expect(WallState.entry(for: 2, in: s) == .init(tile: 2, title: "Bravo", subtitle: nil))
    #expect(WallState.entry(for: 3, in: s) == .init(tile: 3, title: "Slot 3", subtitle: nil))
    #expect(WallState.entry(for: 1, in: nil) == .init(tile: 1, title: "Slot 1", subtitle: nil))
}

@Test func lockItemsFollowTheSlotsHold() throws {
    // the fixture with tile 4 (slot 3) soft-locked; tile 2 (slot 1) is hard-locked
    let url = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "../api/fixtures/state.json")
    let text = try String(contentsOf: url, encoding: .utf8)
    let held = #""reserved_for": null, "hold": null, "still": "/api/slots/3/"#
    #expect(text.contains(held))
    let s = try WallState.decode(Data(text.replacingOccurrences(of: held, with: #""reserved_for": null, "hold": "soft", "still": "/api/slots/3/"#).utf8))
    let lock = { (t: Int) in WallState.LockItem(title: "Lock", symbol: "lock.fill", action: .lock(tile: t)) }
    let unlock = { (t: Int) in WallState.LockItem(title: "Unlock", symbol: "lock.open", action: .unpin(tile: t)) }
    // no hold: Lock alone, a hard lock
    #expect(WallState.lockItems(for: 1, in: s) == [lock(1)])
    #expect(WallState.lockItems(for: 3, in: s) == [lock(3)])
    // hard: Unlock alone
    #expect(WallState.lockItems(for: 2, in: s) == [unlock(2)])
    // soft: Lock makes it hard, Unlock ends it
    #expect(WallState.lockItems(for: 4, in: s) == [lock(4), unlock(4)])
    #expect(WallState.lockItems(for: 1, in: nil) == [.init(title: "Lock", symbol: "lock.fill", action: nil)])
}

@Test func lockAndUnpinBodiesUseZeroBasedSlots() {
    #expect(String(decoding: WallState.Action.lock(tile: 2).body, as: UTF8.self)
        == #"{"action":"lock","slot":1,"soft":false}"#)
    #expect(String(decoding: WallState.Action.unpin(tile: 4).body, as: UTF8.self)
        == #"{"action":"unpin","slot":3}"#)
}

@Test func baseURLFromSRVAndTXT() {
    #expect(ServerURL.from(host: "quadlink.et42.net.", port: 443, scheme: "https", path: "/")?.absoluteString
        == "https://quadlink.et42.net/")
    #expect(ServerURL.from(host: "quad.lan.", port: 80, scheme: "http", path: "/")?.absoluteString
        == "http://quad.lan/")
    #expect(ServerURL.from(host: "quad.lan", port: 8080, scheme: "http", path: "/quad")?.absoluteString
        == "http://quad.lan:8080/quad/")
    #expect(ServerURL.from(host: "quad.lan", port: 8443, scheme: nil, path: nil)?.absoluteString
        == "https://quad.lan:8443/")
}

@Test func typedURLsAreValidated() throws {
    #expect(try ServerURL.parse("  https://quadlink.et42.net ").get().absoluteString == "https://quadlink.et42.net/")
    #expect(try ServerURL.parse("HTTP://quad.lan:8080/quad?x=1").get().absoluteString == "http://quad.lan:8080/quad/")
    #expect(ServerURL.parse("ftp://quad.lan/") == .failure(.scheme))
    #expect(ServerURL.parse("quad.lan") == .failure(.scheme))
    #expect(ServerURL.parse("https:///streams") == .failure(.host))
}

@Test func streamAndAPIURLsFollowTheBase() throws {
    let base = try ServerURL.parse("http://quad.lan:8080/quad/").get()
    #expect(ServerURL.stream(base, tile: 3).absoluteString == "http://quad.lan:8080/quad/streams/ll/3")
    #expect(ServerURL.api(base, "api/events").absoluteString == "http://quad.lan:8080/quad/api/events")
    #expect(ServerURL.stream(ServerURL.fallback, tile: 1).absoluteString == "https://quadlink.et42.net/streams/ll/1")
}

@MainActor @Test func addressDefaultsToTheFallbackAndPersists() {
    let d = UserDefaults(suiteName: NSTemporaryDirectory() + "quad-test-\(UUID().uuidString)")!
    let a = ServerAddress(defaults: d)
    #expect(a.base == ServerURL.fallback)
    a.use(URL(string: "http://quad.lan/")!)
    #expect(ServerAddress(defaults: d).base.absoluteString == "http://quad.lan/")
}
