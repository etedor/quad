import Foundation

/// A rectangle in points, origin top-left, y growing down.
public struct Rect: Equatable, Sendable {
    public var x, y, w, h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var area: Double { w * h }
}

/// One way to arrange streams in a window.
public struct Layout: Sendable {
    /// The streams' rectangles, one per shown slot, in tree order (see `zoneOrder`).
    public let streams: [Rect]
    /// The tiling tree as text: the layout's identity across window sizes.
    public let sig: String
    /// Stream count and how many of them are large: the layout's kind across window sizes.
    public let kind: String
    public let count: Int
    public let large: Int
    /// The largest stream's share of the window area.
    public let primary: Double
    public let coverage: Double
    /// The share of the window left empty beside rows of streams.
    public let side: Double
    public let score: Double
}

public struct LayoutOptions: Sendable {
    /// No stream may be narrower than this, in points.
    public var minWidth: Double
    /// 0 favours equal streams, 1 one large stream; only orders layouts of equal primary size.
    public var bias: Double
    public var limit: Int

    public init(minWidth: Double = 360, bias: Double = 0.7, limit: Int = 12) {
        self.minWidth = minWidth
        self.bias = bias
        self.limit = limit
    }
}

public let aspect = 16.0 / 9.0
/// Equal sizes differ by floating-point error only; this ratio absorbs it.
public let same = 0.995

indirect enum Tree {
    case leaf
    case split(vertical: Bool, Tree, Tree, aspect: Double)

    var aspect: Double {
        switch self {
        case .leaf: return Zones.aspect
        case let .split(_, _, _, a): return a
        }
    }

    var sig: String {
        switch self {
        case .leaf: return "L"
        case let .split(v, a, b, _): return "\(v ? "v" : "h")(\(a.sig),\(b.sig))"
        }
    }
}

// Every guillotine tree of n streams, tiled exactly: side-by-side parts share a height and
// stacked parts share a width, so no bars fall between streams.
func trees(_ n: Int) -> [Tree] {
    if n == 1 { return [.leaf] }
    var out: [Tree] = []
    for k in 1..<n {
        for a in trees(k) {
            for b in trees(n - k) {
                out.append(.split(vertical: true, a, b, aspect: a.aspect + b.aspect))
                out.append(.split(vertical: false, a, b, aspect: 1 / (1 / a.aspect + 1 / b.aspect)))
            }
        }
    }
    return out
}

func place(_ node: Tree, x: Double, y: Double, w: Double, into out: inout [Rect]) {
    switch node {
    case .leaf:
        out.append(Rect(x: x, y: y, w: w, h: w / aspect))
    case let .split(true, a, b, ar):
        let wa = w / ar * a.aspect
        place(a, x: x, y: y, w: wa, into: &out)
        place(b, x: x + wa, y: y, w: w - wa, into: &out)
    case let .split(false, a, b, _):
        place(a, x: x, y: y, w: w, into: &out)
        place(b, x: x, y: y + w / a.aspect, w: w, into: &out)
    }
}

func sizeClasses(_ streams: [Rect]) -> Int {
    let widths = streams.map(\.w).sorted(by: >)
    var classes = 1
    for i in 1..<max(1, widths.count) where widths[i] < widths[i - 1] * same { classes += 1 }
    return classes
}

// small streams sit after the large ones in reading order: wholly below or wholly right of
// every large stream (1 pt slack for rounding)
func smallsAfterLarge(_ streams: [Rect]) -> Bool {
    let top = streams.map(\.w).max() ?? 0
    let large = streams.filter { $0.w >= top * same }
    let small = streams.filter { $0.w < top * same }
    return small.allSatisfy { s in
        large.allSatisfy { l in s.y >= l.y + l.h - 1 || s.x >= l.x + l.w - 1 }
    }
}

// bars beside streams waste more than bars above and below: the share of the window left
// empty beside each band of streams that overlap vertically
func sideWaste(_ streams: [Rect], width W: Double, height H: Double) -> Double {
    var bands: [(y0: Double, y1: Double, used: Double)] = []
    for s in streams.sorted(by: { $0.y < $1.y }) {
        if let i = bands.firstIndex(where: { s.y < $0.y1 - 1 && s.y + s.h > $0.y0 + 1 }) {
            bands[i].y0 = min(bands[i].y0, s.y)
            bands[i].y1 = max(bands[i].y1, s.y + s.h)
            bands[i].used += s.w
        } else {
            bands.append((s.y, s.y + s.h, s.w))
        }
    }
    return bands.reduce(0) { $0 + max(0, W - $1.used) * ($1.y1 - $1.y0) } / (W * H)
}

func measure(_ streams: [Rect], sig: String, kind: String?, width W: Double, height H: Double, options o: LayoutOptions) -> Layout {
    let areas = streams.map(\.area)
    let biggest = areas.max()!, total = areas.reduce(0, +)
    let coverage = total / (W * H)
    let evenness = areas.min()! / biggest
    let primary = biggest / (W * H)
    let large = areas.filter { $0 >= biggest * same * same }.count
    let side = sideWaste(streams, width: W, height: H)
    // primary size orders the list; this only orders layouts of equal primary
    let score = (1 - o.bias) * coverage * (0.5 + 0.5 * evenness)
        + o.bias * (primary + 0.01 * coverage) - 0.05 * side
    return Layout(
        streams: streams, sig: sig, kind: kind ?? "\(streams.count) streams, \(large) large", count: streams.count,
        large: large, primary: primary, coverage: coverage, side: side, score: score
    )
}

/// The full-width option: the primary as wide as the window allows, the other streams in one
/// even row below it at whatever size that leaves, minimum width or not.
///
/// The primary and its row form one block of aspect 16:9 ÷ (1 + 1/(n−1)), 4:3 for four streams;
/// a window taller than the block letterboxes it, a wider one pillarboxes it.
public func fullWidth(width W: Double, height H: Double, count n: Int, options o: LayoutOptions = .init()) -> Layout {
    let blockAspect = n == 1 ? aspect : aspect / (1 + 1 / Double(n - 1))
    let w = min(W, H * blockAspect), h = w / blockAspect
    let x0 = (W - w) / 2, y0 = (H - h) / 2
    var streams = [Rect(x: x0, y: y0, w: w, h: w / aspect)]
    if n > 1 {
        let sw = w / Double(n - 1)
        for i in 0..<(n - 1) {
            streams.append(Rect(x: x0 + Double(i) * sw, y: y0 + w / aspect, w: sw, h: sw / aspect))
        }
    }
    return measure(streams, sig: "full", kind: "\(n) streams, full width", width: W, height: H, options: o)
}

func candidates(width W: Double, height H: Double, count n: Int, options o: LayoutOptions) -> [Layout] {
    var scored: [Layout] = []
    for tree in trees(n) {
        let w = min(W, H * tree.aspect), h = w / tree.aspect
        var streams: [Rect] = []
        place(tree, x: (W - w) / 2, y: (H - h) / 2, w: w, into: &streams)
        guard streams.map(\.w).min()! >= o.minWidth, sizeClasses(streams) <= 2, smallsAfterLarge(streams)
        else { continue }
        scored.append(measure(streams, sig: tree.sig, kind: nil, width: W, height: H, options: o))
    }
    // when a layout fits two or more streams at the best primary size, one with a single large
    // stream gives up a full-size view for small ones
    let best = scored.map(\.primary).max() ?? 0
    if scored.contains(where: { $0.primary >= best * same * same && $0.large >= 2 }) {
        scored.removeAll { $0.large < 2 }
    }
    // a layout whose every stream, largest to smallest, is no bigger than another layout's has
    // nothing to offer over it
    func widths(_ l: Layout) -> [Double] { l.streams.map(\.w).sorted(by: >) }
    // equal sizes go to the layout with fewer bars at its sides: a stack is pillarboxed where a
    // grid of the same streams is letterboxed
    func dominates(_ a: Layout, _ b: Layout) -> Bool {
        let p = widths(a), q = widths(b)
        guard zip(p, q).allSatisfy({ $0 >= $1 * same }) else { return false }
        if zip(p, q).contains(where: { $0 > $1 / same }) { return true }
        return a.side < b.side - 0.01
    }
    let kept = scored.filter { c in !scored.contains { $0.sig != c.sig && dominates($0, c) } }
    return kept.sorted { $0.score > $1.score }
}

func canonical(_ streams: [Rect]) -> [Rect] {
    streams.sorted {
        let ra = ($0.y / 8).rounded(), rb = ($1.y / 8).rounded()
        return ra != rb ? ra < rb : $0.x < $1.x
    }
}

func sameLayout(_ a: [Rect], _ b: [Rect], tolerance t: Double) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy {
        abs($0.x - $1.x) <= t && abs($0.y - $1.y) <= t && abs($0.w - $1.w) <= t && abs($0.h - $1.h) <= t
    }
}

// largest primary first; more streams, then the score, order equal primaries
func byPrimary(_ a: Layout, _ b: Layout) -> Bool {
    if a.primary < b.primary * same * same { return false }
    if b.primary < a.primary * same * same { return true }
    if a.count != b.count { return a.count > b.count }
    return a.score > b.score
}

/// Whether some layout of all `count` streams keeps every stream at the minimum width or wider.
public func fitsAll(width W: Double, height H: Double, count n: Int, options o: LayoutOptions = .init()) -> Bool {
    !candidates(width: W, height: H, count: n, options: o).isEmpty
}

/// The layouts for a window too small for any layout of all streams at the minimum width: one
/// stream at full size, the streams in an even grid at whatever size fits (2×2 for four), and the
/// full-width option if its row of small streams still meets the minimum.
func smallWindow(width W: Double, height H: Double, count n: Int, options o: LayoutOptions) -> [Layout] {
    let one = fullWidth(width: W, height: H, count: 1, options: o)
    var out = [measure(one.streams, sig: "L", kind: nil, width: W, height: H, options: o)]
    guard n > 1 else { return out }
    // built directly: among the usual candidates a slightly wider stack would rule the grid out
    var grid: Layout?
    for tree in trees(n) where n != 4 || tree.sig == "h(v(L,L),v(L,L))" {
        let w = min(W, H * tree.aspect), h = w / tree.aspect
        var streams: [Rect] = []
        place(tree, x: (W - w) / 2, y: (H - h) / 2, w: w, into: &streams)
        guard sizeClasses(streams) == 1 else { continue }
        if grid == nil || streams[0].w > grid!.streams[0].w {
            grid = measure(streams, sig: tree.sig, kind: nil, width: W, height: H, options: o)
        }
    }
    if let g = grid { out.append(g) }
    let full = fullWidth(width: W, height: H, count: n, options: o)
    if full.streams.allSatisfy({ $0.w >= o.minWidth }) { out.append(full) }
    return out.sorted(by: byPrimary)
}

/// The layouts worth offering for a window, largest primary first.
///
/// A layout of all streams at the full-width primary is always offered: one that fits the rules
/// if there is one, else the full-width option (see `fullWidth`). A layout showing fewer streams
/// is offered only when its primary is bigger than every layout showing more of them. A window
/// too small for all streams at the minimum width gets `smallWindow` instead.
public func rank(width W: Double, height H: Double, count n: Int, options o: LayoutOptions = .init()) -> [Layout] {
    guard n > 0, W > 0, H > 0 else { return [] }
    guard fitsAll(width: W, height: H, count: n, options: o) else {
        return smallWindow(width: W, height: H, count: n, options: o)
    }
    var all: [Layout] = []
    // the full-width option shows all n streams, so fewer streams must beat its primary too
    let full = fullWidth(width: W, height: H, count: n, options: o)
    var bestMore = full.primary
    for k in stride(from: n, through: 1, by: -1) {
        let found = candidates(width: W, height: H, count: k, options: o)
        all += found.filter { k == n || $0.primary > bestMore / (same * same) }
        bestMore = max(bestMore, found.map(\.primary).max() ?? 0)
    }
    // a layout of all n streams already at the full-width primary is the full-width option, and
    // it keeps the rule against small streams where two large fit; the row of small streams
    // under one primary joins only when no such layout exists
    let represented = all.contains { $0.count == n && $0.primary >= full.primary * same * same }
    let order = (all + (represented ? [] : [full])).sorted(by: byPrimary)
    var out: [Layout] = []
    var seen: [[Rect]] = represented ? [] : [canonical(full.streams)]
    // a layout within 3% of a better-ranked one, stream by stream, is the same layout
    let tolerance = 0.03 * max(W, H)
    for c in order {
        if c.sig == "full" {
            out.append(c)
            continue
        }
        let mine = canonical(c.streams)
        if seen.contains(where: { sameLayout(mine, $0, tolerance: tolerance) }) { continue }
        seen.append(mine)
        out.append(c)
    }
    // the full-width option shows all n streams and ranks near the top; the cap still keeps it
    var kept = Array(out.prefix(o.limit))
    if !represented, !kept.contains(where: { $0.sig == "full" }) { kept[kept.count - 1] = full }
    return kept
}

/// Indices of a layout's streams in slot order: largest first, then top to bottom, left to right.
///
/// Equal sizes differ by float noise, so they order by position; rows within 1 pt count as one.
public func zoneOrder(_ layout: Layout) -> [Int] {
    let s = layout.streams
    return s.indices.sorted { i, j in
        let a = s[i], b = s[j]
        if a.area < b.area * same * same { return false }
        if b.area < a.area * same * same { return true }
        if abs(a.y - b.y) > 1 { return a.y < b.y }
        return a.x < b.x
    }
}
