import CoreGraphics
import Testing
@testable import QuadlinkCore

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
