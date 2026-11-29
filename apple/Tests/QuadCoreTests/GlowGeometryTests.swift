import CoreGraphics
import Testing
@testable import QuadCore

@Test func tilesThatFillTheViewLightNothing() {
    let size = CGSize(width: 1600, height: 900)
    let placed = [
        (slot: 1, frame: CGRect(x: 0, y: 0, width: 800, height: 450)),
        (slot: 2, frame: CGRect(x: 800, y: 0, width: 800, height: 450)),
        (slot: 3, frame: CGRect(x: 0, y: 450, width: 800, height: 450)),
        (slot: 4, frame: CGRect(x: 800, y: 450, width: 800, height: 450)),
    ]
    #expect(GlowGeometry.lit(placed, in: size).isEmpty)
}

@Test func onlyTilesBesideABarAreLit() {
    // a tall window: one wide tile on top of another, a row of two below, bars above and below
    let size = CGSize(width: 1265, height: 2110)
    let th = 1265.0 * 9 / 16, sh = 632.5 * 9 / 16
    let bar = (2110 - 2 * th - sh) / 2
    let placed = [
        (slot: 1, frame: CGRect(x: 0, y: bar, width: 1265, height: th)),
        (slot: 4, frame: CGRect(x: 0, y: bar + th, width: 1265, height: th)),
        (slot: 2, frame: CGRect(x: 0, y: bar + 2 * th, width: 632.5, height: sh)),
        (slot: 3, frame: CGRect(x: 632.5, y: bar + 2 * th, width: 632.5, height: sh)),
    ]
    #expect(GlowGeometry.lit(placed, in: size).map(\.slot) == [1, 2, 3])
}

@Test func canvasRectsAreYUpPixelsWithTheMargin() {
    let size = CGSize(width: 1000, height: 800)
    let r = GlowGeometry.rects(for: CGRect(x: 0, y: 0, width: 400, height: 225), in: size)
    let k = GlowGeometry.pxPerPt, m = GlowGeometry.margin
    // a tile at the top sits high on a y-up canvas
    #expect(abs(r.spill.maxY - (800 + m + 225 * 0.15) * k) < 0.001)
    #expect(abs(r.wash.width - 400 * GlowGeometry.washScale * k) < 0.001)
    #expect(GlowGeometry.canvas(for: size) == CGSize(width: ((1000 + 2 * m) * k).rounded(), height: ((800 + 2 * m) * k).rounded()))
}

private func sides(_ placed: [(slot: Int, frame: CGRect)], _ size: CGSize) -> [Int: Set<GlowGeometry.Side>] {
    Dictionary(uniqueKeysWithValues: GlowGeometry.edges(placed, in: size).map { ($0.slot, $0.sides) })
}

@Test func fourEqualTilesGiveNoEdgeLight() {
    let size = CGSize(width: 1600, height: 900)
    let placed = [
        (slot: 1, frame: CGRect(x: 0, y: 0, width: 800, height: 450)),
        (slot: 2, frame: CGRect(x: 800, y: 0, width: 800, height: 450)),
        (slot: 3, frame: CGRect(x: 0, y: 450, width: 800, height: 450)),
        (slot: 4, frame: CGRect(x: 800, y: 450, width: 800, height: 450)),
    ]
    #expect(sides(placed, size).isEmpty)
}

@Test func oneLargeBesideThreeSmallLightsOnlyTheStripsAboveAndBelow() {
    // the TV's 1 large, 3 small: the group centred, with 135 pt strips above and below
    let size = CGSize(width: 1920, height: 1080)
    let placed = [
        (slot: 1, frame: CGRect(x: 0, y: 135, width: 1440, height: 810)),
        (slot: 2, frame: CGRect(x: 1440, y: 135, width: 480, height: 270)),
        (slot: 3, frame: CGRect(x: 1440, y: 405, width: 480, height: 270)),
        (slot: 4, frame: CGRect(x: 1440, y: 675, width: 480, height: 270)),
    ]
    #expect(sides(placed, size) == [1: [.top, .bottom], 2: [.top], 4: [.bottom]])
}

@Test func oneLargeAboveThreeSmallLightsOnlyTheOuterSides() {
    // the Mac's 1 large, 3 small at 1280×720: 160 pt strips left and right, none above or below
    let size = CGSize(width: 1280, height: 720)
    let placed = [
        (slot: 1, frame: CGRect(x: 160, y: 0, width: 960, height: 540)),
        (slot: 2, frame: CGRect(x: 160, y: 540, width: 320, height: 180)),
        (slot: 3, frame: CGRect(x: 480, y: 540, width: 320, height: 180)),
        (slot: 4, frame: CGRect(x: 800, y: 540, width: 320, height: 180)),
    ]
    #expect(sides(placed, size) == [1: [.left, .right], 2: [.left], 4: [.right]])
}

@Test func aTileBehindAnotherLightsNoStripBeyondIt() {
    // two wide tiles stacked, two small below, strips above and below: the second wide tile sits
    // between the others and faces no strip; the top one lights upward, the small ones downward
    let size = CGSize(width: 1265, height: 2110)
    let th = 1265.0 * 9 / 16, sh = 632.5 * 9 / 16
    let bar = (2110 - 2 * th - sh) / 2
    let placed = [
        (slot: 1, frame: CGRect(x: 0, y: bar, width: 1265, height: th)),
        (slot: 4, frame: CGRect(x: 0, y: bar + th, width: 1265, height: th)),
        (slot: 2, frame: CGRect(x: 0, y: bar + 2 * th, width: 632.5, height: sh)),
        (slot: 3, frame: CGRect(x: 632.5, y: bar + 2 * th, width: 632.5, height: sh)),
    ]
    #expect(sides(placed, size) == [1: [.top], 2: [.bottom], 3: [.bottom]])
}
