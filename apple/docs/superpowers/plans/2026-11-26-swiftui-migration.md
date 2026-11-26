# SwiftUI Migration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the AppKit interface of the Quadlink macOS client with SwiftUI, with no change in look, behaviour or power use.

**Architecture:** A new library `QuadlinkCore` holds the platform-neutral parts: `WallModel` (slot order, hidden slots, audio, layout choice and the swap rules), `TileModel` (one `AVPlayer` per slot), `GlowGeometry` and `GlowRenderer`. A new SwiftUI executable `Quadlink` holds the views and the few macOS-only parts. The old AppKit target `QuadlinkMac` stays buildable until the last task, so we can compare the two apps side by side, and then we delete it.

**Tech Stack:** Swift 6 toolchain in Swift 5 language mode, SwiftUI and AppKit on macOS 26 (Liquid Glass), AVFoundation, Metal and MetalPerformanceShaders, Swift Testing, Swift Package Manager, `make`.

**Spec:** `docs/superpowers/specs/2026-11-26-swiftui-migration-design.md`. **Baseline:** commit `c5ea383`.

## Global Constraints

- Platform floor: macOS 26 (`platforms: [.macOS("26.0")]`, `LSMinimumSystemVersion 26.0`). Keep `swiftLanguageModes: [.v5]`.
- Use built-in Apple constructs. Any custom drawn element needs the owner's approval first. Follow Apple's current HIG.
- The behaviour list "Behaviour that must not change" in the spec is binding, items 1 to 10.
- Comments: lowercase, terse, explain why. No history, no narration. Doc comments are standard sentences.
- `QuadlinkCore` imports no AppKit and no UIKit.
- Persisted keys: `order` ([Int]), `hidden` ([Int]), `audible` (Int, 0 means none), `sig` (String), `kind` (String). Remove `muted` and `overlayHidden`. No migration.
- Stream URL per slot: `https://quadlink.et42.net/streams/ll/<slot>`.
- Log subsystem `net.et42.quadlink`, category `tile`, at notice level.
- Build: `make app` (release by default). App bundle: `build/Quadlink.app`. The benchmark sets the window with `-windowSize WxH` (a defaults argument); bare `--size W H` numbers read as files to open, and SwiftUI then opens no window. The baseline app still takes `--size W H`.
- After each rebuild that the owner is to see: sync to carbon, build there, and relaunch through the Rex Onboarding fish tab (see Task 9, Step 6).
- Two decisions differ from the spec's wording. They have the same intent:
  - The SwiftUI executable target is named `Quadlink`, not `QuadlinkMac`, because the old target keeps that name until Task 9.
  - `WallModel` persists through `UserDefaults`, because `@AppStorage` works only inside views. Both are built-in.

---

## File Structure

| File | Responsibility |
|---|---|
| `Package.swift` | Adds `QuadlinkCore`, `QuadlinkCoreTests` and `Quadlink`. Task 9 removes `QuadlinkMac`. |
| `Makefile` | `PRODUCT ?= Quadlink` picks the app to bundle. |
| `Sources/QuadlinkCore/WallModel.swift` | Device-local state and its rules: order, hidden, audio, layout, swap. |
| `Sources/QuadlinkCore/TileModel.swift` | One slot's `AVPlayer`: rebuild on stall and failure, audio tracks, the playback log, the still-video check and frames for the glow. |
| `Sources/QuadlinkCore/GlowGeometry.swift` | Which tiles light the bars, and where their pictures go on the glow canvas. |
| `Sources/QuadlinkCore/GlowRenderer.swift` | The Metal glow, from `Sources/QuadlinkMac/Glow.swift`, made public. |
| `Tests/QuadlinkCoreTests/WallModelTests.swift` | Swap, hide, audio and layout rules. |
| `Tests/QuadlinkCoreTests/GlowGeometryTests.swift` | Lit tiles and canvas rectangles. |
| `Sources/Quadlink/QuadlinkApp.swift` | `App`, window scene and app delegate. |
| `Sources/Quadlink/WallView.swift` | Tiles, glow, numbers, drag and drop, bar, auto-hide, and keeping players in step. |
| `Sources/Quadlink/ZoneLayout.swift` | A `Layout` that puts each tile at its engine frame. |
| `Sources/Quadlink/PlayerLayerView.swift` | Hosts a tile's `AVPlayerLayer`. |
| `Sources/Quadlink/GlowView.swift` | Hosts the glow layer and its display link. |
| `Sources/Quadlink/TileNumber.swift` | The glass number and its swap menu, plus `SwapItems` and `SlotDrag`. |
| `Sources/Quadlink/ControlBar.swift` | The glass bar: main buttons, layout row, speaker row and Close. |
| `Sources/Quadlink/LayoutThumbnail.swift` | Template images of layouts, and the purple. |
| `Sources/Quadlink/WindowChrome.swift` | `NSWindow` access: `-windowSize`, and the title bar buttons' fade. |
| `Sources/Quadlink/QuadlinkCommands.swift` | The View menu: Layouts, Swap, Show Slot, Audio. |

---

### Task 1: `QuadlinkCore` and `WallModel`

**Files:**
- Modify: `Package.swift`
- Create: `Sources/QuadlinkCore/WallModel.swift`
- Test: `Tests/QuadlinkCoreTests/WallModelTests.swift`

**Interfaces:**
- Consumes: `Zones` (`rank(width:height:count:options:)`, `zoneOrder(_:)`, `Layout`, `LayoutOptions`).
- Produces: `public final class WallModel` (`@Observable`) with `init(defaults: UserDefaults = .standard)`, `static let slots: [Int]`, `static let minWidth: Double`, `order: [Int]`, `hidden: Set<Int>`, `audible: Int?`, `lastAudible: Int`, `size: CGSize`, `layouts: [Layout]`, `index: Int`, `visible: [Int]`, `heard: Int?`, `layout: Layout?`, `placements: [(slot: Int, frame: CGRect)]` (top-left points), `resize(to: CGSize)`, `choose(index: Int)`, `toggleHidden(_: Int)`, `setAudible(_: Int?)`, `chooseAudio(_: Int)`, `toggleMute()`, `swap(_: Int, _: Int)`, `note(for: Int) -> String?`, `static func title(_: Layout) -> String`.

- [ ] **Step 1: Add the targets to `Package.swift`**

Replace the whole file with:

```swift
// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "QuadlinkMac",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "Zones"),
        .target(name: "QuadlinkCore", dependencies: ["Zones"]),
        .testTarget(name: "QuadlinkCoreTests", dependencies: ["QuadlinkCore", "Zones"]),
        .executableTarget(name: "QuadlinkMac", dependencies: ["Zones"]),
        .executableTarget(name: "zones-sweep", dependencies: ["Zones"]),
    ],
    // AppKit callbacks and AVFoundation notifications predate strict concurrency checking
    swiftLanguageModes: [.v5]
)
```

- [ ] **Step 2: Write the failing tests**

Create `Tests/QuadlinkCoreTests/WallModelTests.swift`:

```swift
import CoreGraphics
import Foundation
import Testing
@testable import QuadlinkCore

private func fresh() -> UserDefaults {
    UserDefaults(suiteName: "quadlink-test-\(UUID().uuidString)")!
}

@Test func startsInSlotOrderAndSilent() {
    let m = WallModel(defaults: fresh())
    #expect(m.order == [1, 2, 3, 4])
    #expect(m.hidden.isEmpty)
    #expect(m.audible == nil)
    #expect(m.lastAudible == 1)
}

@Test func restoresSavedStateAndDropsObsoleteKeys() {
    let d = fresh()
    d.set([4, 3, 2, 1], forKey: "order")
    d.set([2], forKey: "hidden")
    d.set(3, forKey: "audible")
    d.set(true, forKey: "muted")
    let m = WallModel(defaults: d)
    #expect(m.order == [4, 3, 2, 1])
    #expect(m.hidden == [2])
    #expect(m.audible == 3)
    #expect(d.object(forKey: "muted") == nil)
}

@Test func swapTradesPlacesAndPersists() {
    let d = fresh()
    let m = WallModel(defaults: d)
    m.resize(to: CGSize(width: 1600, height: 900))
    m.swap(1, 3)
    #expect(m.order == [3, 2, 1, 4])
    #expect(d.array(forKey: "order") as? [Int] == [3, 2, 1, 4])
}

@Test func swapWithHiddenSlotTradesTheHiddenFlag() {
    let m = WallModel(defaults: fresh())
    m.resize(to: CGSize(width: 1600, height: 900))
    m.toggleHidden(4)
    m.swap(1, 4)
    #expect(m.hidden == [1])
    #expect(m.visible == [4, 2, 3])
}

@Test func heardStreamLeavingTheScreenHandsSoundToItsReplacement() {
    let m = WallModel(defaults: fresh())
    m.resize(to: CGSize(width: 1600, height: 900))
    m.toggleHidden(4)
    m.setAudible(1)
    m.swap(1, 4)
    #expect(m.audible == 4)
}

@Test func swapBetweenShownTilesKeepsTheSound() {
    let m = WallModel(defaults: fresh())
    m.resize(to: CGSize(width: 1600, height: 900))
    m.setAudible(2)
    m.swap(1, 2)
    #expect(m.audible == 2)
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

@Test func noteNamesHiddenAndOffscreenSlots() {
    let m = WallModel(defaults: fresh())
    m.resize(to: CGSize(width: 1600, height: 900))
    m.toggleHidden(4)
    #expect(m.note(for: 4) == "Hidden")
    #expect(m.note(for: 1) == nil)
}
```

- [ ] **Step 3: Run the tests to make sure they fail**

Run: `cd ~/Developer/quadlink-mac && swift test --filter QuadlinkCoreTests 2>&1 | tail -5`
Expected: a build failure: `cannot find 'WallModel' in scope` (and no sources in `QuadlinkCore`).

- [ ] **Step 4: Write `WallModel`**

Create `Sources/QuadlinkCore/WallModel.swift`:

```swift
import CoreGraphics
import Foundation
import Observation
import Zones

/// What this device shows: which slot sits in which tile, which slots are hidden, which one is
/// heard and which layout. The state is local to the device; the relay never sees it.
@Observable
public final class WallModel {
    public static let slots = [1, 2, 3, 4]
    /// The smallest stream still worth watching on these displays, in points.
    public static let minWidth = 360.0

    /// Slots in tile order: the first fills the largest tile.
    public private(set) var order: [Int]
    public private(set) var hidden: Set<Int>
    /// The slot chosen to be heard, or nil for silence.
    public private(set) var audible: Int?
    /// The slot that Mute brings back.
    public private(set) var lastAudible: Int
    public private(set) var size: CGSize = .zero
    public private(set) var layouts: [Layout] = []
    public private(set) var index = 0
    @ObservationIgnored private var chosen: (sig: String, kind: String)?
    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.array(forKey: "order") as? [Int] ?? []
        order = saved.count == 4 && Set(saved) == Set(Self.slots) ? saved : Self.slots
        hidden = Set(defaults.array(forKey: "hidden") as? [Int] ?? []).intersection(Self.slots)
        let heard = defaults.integer(forKey: "audible")
        audible = Self.slots.contains(heard) ? heard : nil
        lastAudible = audible ?? 1
        if let sig = defaults.string(forKey: "sig"), let kind = defaults.string(forKey: "kind") {
            chosen = (sig, kind)
        }
        // keys of the AppKit client that nothing reads any more
        defaults.removeObject(forKey: "muted")
        defaults.removeObject(forKey: "overlayHidden")
    }

    /// Slots shown, in tile order.
    public var visible: [Int] { order.filter { !hidden.contains($0) } }

    /// The slot heard: the audible one, unless it is hidden.
    public var heard: Int? { audible.flatMap { hidden.contains($0) ? nil : $0 } }

    public var layout: Layout? { index < layouts.count ? layouts[index] : nil }

    /// Each shown slot and its tile, in points from the top-left corner.
    public var placements: [(slot: Int, frame: CGRect)] {
        guard let l = layout else { return [] }
        let shown = visible
        return zoneOrder(l).enumerated().map { rank, zi in
            let r = l.streams[zi]
            return (shown[rank], CGRect(x: r.x, y: r.y, width: r.w, height: r.h))
        }
    }

    /// Ranks the layouts for a new size and keeps the chosen one: the same structure, else the
    /// same kind.
    public func resize(to size: CGSize) {
        self.size = size
        relayout()
    }

    private func relayout() {
        if visible.isEmpty || size.width <= 0 || size.height <= 0 {
            layouts = []
        } else {
            layouts = rank(
                width: size.width, height: size.height, count: visible.count,
                options: LayoutOptions(minWidth: Self.minWidth)
            )
        }
        if let c = chosen {
            index = layouts.firstIndex { $0.sig == c.sig } ?? layouts.firstIndex { $0.kind == c.kind } ?? 0
        } else {
            index = 0
        }
    }

    public func choose(index i: Int) {
        guard !layouts.isEmpty else { return }
        index = (i + layouts.count) % layouts.count
        chosen = (layouts[index].sig, layouts[index].kind)
        defaults.set(layouts[index].sig, forKey: "sig")
        defaults.set(layouts[index].kind, forKey: "kind")
    }

    public func toggleHidden(_ slot: Int) {
        if hidden.contains(slot) { hidden.remove(slot) } else { hidden.insert(slot) }
        defaults.set(hidden.sorted(), forKey: "hidden")
        relayout()
    }

    public func setAudible(_ slot: Int?) {
        audible = slot
        if let slot { lastAudible = slot }
        defaults.set(slot ?? 0, forKey: "audible")
    }

    /// Makes `slot` heard, or silences it if it already is.
    public func chooseAudio(_ slot: Int) {
        setAudible(audible == slot ? nil : slot)
    }

    public func toggleMute() {
        setAudible(audible == nil ? lastAudible : nil)
    }

    /// Trades the places of two slots: their positions in the order and whether each is hidden,
    /// so the layout keeps its number of tiles. When the heard stream leaves the screen, the
    /// stream that takes its tile becomes heard.
    public func swap(_ a: Int, _ b: Int) {
        guard let i = order.firstIndex(of: a), let j = order.firstIndex(of: b), i != j else { return }
        let before = Set(placements.map(\.slot))
        order.swapAt(i, j)
        defaults.set(order, forKey: "order")
        if hidden.contains(a) != hidden.contains(b) {
            for s in [a, b] {
                if hidden.contains(s) { hidden.remove(s) } else { hidden.insert(s) }
            }
            defaults.set(hidden.sorted(), forKey: "hidden")
        }
        relayout()
        if let h = audible, [a, b].contains(h), before.contains(h), !placements.contains(where: { $0.slot == h }) {
            setAudible(h == a ? b : a)
        }
    }

    /// The subtitle for a slot in the swap menu: "Hidden", "Not Shown", or nil when it is on screen.
    public func note(for slot: Int) -> String? {
        if hidden.contains(slot) { return "Hidden" }
        return placements.contains { $0.slot == slot } ? nil : "Not Shown"
    }

    /// "1 large, 3 small", "4 equal" and so on: what a layout offers, for its menu item.
    public static func title(_ l: Layout) -> String {
        if l.count == 1 { return "1 stream" }
        if l.large == l.count { return "\(l.count) equal" }
        return "\(l.large) large, \(l.count - l.large) small"
    }
}
```

- [ ] **Step 5: Run the tests to make sure they pass**

Run: `cd ~/Developer/quadlink-mac && swift test --filter QuadlinkCoreTests 2>&1 | tail -5`
Expected: `Test run with 11 tests passed`.

- [ ] **Step 6: Make sure the old app still builds**

Run: `cd ~/Developer/quadlink-mac && make app PRODUCT=QuadlinkMac 2>&1 | grep -E "error|signature"`
Expected: `build/Quadlink.app: replacing existing signature`, and no errors. (`PRODUCT` arrives in Task 3. Until then, plain `make app` builds the old app; this command does the same.)

- [ ] **Step 7: Commit**

```bash
cd ~/Developer/quadlink-mac
git add Package.swift Sources/QuadlinkCore/WallModel.swift Tests/QuadlinkCoreTests/WallModelTests.swift
git commit -m "QuadlinkCore: WallModel with the swap, hide, audio and layout rules, under test"
```

---

### Task 2: `TileModel`, `GlowGeometry` and `GlowRenderer` in `QuadlinkCore`

**Files:**
- Create: `Sources/QuadlinkCore/TileModel.swift`
- Create: `Sources/QuadlinkCore/GlowGeometry.swift`
- Create: `Sources/QuadlinkCore/GlowRenderer.swift` (a copy of `Sources/QuadlinkMac/Glow.swift`, made public)
- Test: `Tests/QuadlinkCoreTests/GlowGeometryTests.swift`

**Interfaces:**
- Consumes: nothing from Task 1.
- Produces:
  - `public final class TileModel`: `init(slot: Int)`, `let slot: Int`, `let player: AVPlayer`, `static var baseURL: URL`, `var lastFrame: CVPixelBuffer?`, `func newFrame() -> CVPixelBuffer?`, `func setAudible(_: Bool)`, `func setShown(_: Bool)`, `func restart(_ why: String)`, `func checkProgress(limit: TimeInterval = 10)`.
  - `public enum GlowGeometry`: `static let spillScale = 1.3`, `spillBlur = 80.0`, `washScale = 2.2`, `washBlur = 160.0`, `pxPerPt = 0.1`, `static var margin: Double`, `static func lit(_ placed: [(slot: Int, frame: CGRect)], in size: CGSize) -> [(slot: Int, frame: CGRect)]`, `static func canvas(for size: CGSize) -> CGSize`, `static func rects(for frame: CGRect, in size: CGSize) -> (wash: CGRect, spill: CGRect)`.
  - `public final class GlowRenderer`: `struct Item { init(frame:wash:spill:) }`, `init?(washSigma: Float, spillSigma: Float)`, `func render(_ items: [Item], size: CGSize, done: @escaping (IOSurface) -> Void)`.

- [ ] **Step 1: Write the failing tests**

Create `Tests/QuadlinkCoreTests/GlowGeometryTests.swift`:

```swift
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
```

- [ ] **Step 2: Run the tests to make sure they fail**

Run: `cd ~/Developer/quadlink-mac && swift test --filter QuadlinkCoreTests 2>&1 | tail -5`
Expected: a build failure: `cannot find 'GlowGeometry' in scope`.

- [ ] **Step 3: Write `GlowGeometry`**

Create `Sources/QuadlinkCore/GlowGeometry.swift`:

```swift
import CoreGraphics

/// Where the ambient glow comes from: the tiles beside a bar, each tile's picture enlarged into
/// a spill and a wider wash, on a small canvas that the blurs leave no detail on.
public enum GlowGeometry {
    /// The spill: the tile's own picture, enlarged by this much and blurred.
    public static let spillScale = 1.3
    public static let spillBlur = 80.0
    // the wash reaches this far beyond the tile, so the bars fill with colour instead of fading out
    public static let washScale = 2.2
    public static let washBlur = 160.0
    // the canvas resolution: the blurs leave no detail finer than this
    public static let pxPerPt = 0.1

    /// Room around the view for the wash's blur, which would otherwise stop at the view's edge.
    public static var margin: Double { washBlur * 2 }

    /// The tiles that touch a bar, in top-left points; none when the tiles fill the view.
    ///
    /// Glow hidden behind tiles still makes macOS composite the window on the GPU every frame;
    /// with none, the videos go to the display hardware at almost no cost.
    public static func lit(_ placed: [(slot: Int, frame: CGRect)], in size: CGSize) -> [(slot: Int, frame: CGRect)] {
        guard let first = placed.first?.frame else { return [] }
        let box = placed.dropFirst().reduce(first) { $0.union($1.frame) }
        let top = box.minY > 1, bottom = size.height - box.maxY > 1
        let left = box.minX > 1, right = size.width - box.maxX > 1
        return placed.filter { p in
            let f = p.frame
            return (top && f.minY <= box.minY + 1) || (bottom && f.maxY >= box.maxY - 1)
                || (left && f.minX <= box.minX + 1) || (right && f.maxX >= box.maxX - 1)
        }
    }

    /// The canvas for a view of `size`, in pixels.
    public static func canvas(for size: CGSize) -> CGSize {
        CGSize(width: ((size.width + 2 * margin) * pxPerPt).rounded(), height: ((size.height + 2 * margin) * pxPerPt).rounded())
    }

    /// A tile's wash and spill on the canvas, in pixels with y up, as GlowRenderer takes them.
    public static func rects(for frame: CGRect, in size: CGSize) -> (wash: CGRect, spill: CGRect) {
        func grown(_ s: Double) -> CGRect {
            frame.insetBy(dx: -frame.width * (s - 1) / 2, dy: -frame.height * (s - 1) / 2)
        }
        func canvas(_ r: CGRect) -> CGRect {
            CGRect(x: (r.minX + margin) * pxPerPt, y: (size.height - r.maxY + margin) * pxPerPt,
                   width: r.width * pxPerPt, height: r.height * pxPerPt)
        }
        return (canvas(grown(washScale)), canvas(grown(spillScale)))
    }
}
```

- [ ] **Step 4: Copy the renderer into `QuadlinkCore` and make it public**

Run:

```bash
cd ~/Developer/quadlink-mac
cp Sources/QuadlinkMac/Glow.swift Sources/QuadlinkCore/GlowRenderer.swift
sed -i '' \
  -e 's/^final class GlowRenderer {/public final class GlowRenderer {/' \
  -e 's/^    struct Item {/    public struct Item {/' \
  -e 's/^        let frame: CVPixelBuffer/        public let frame: CVPixelBuffer/' \
  -e 's/^        let wash: CGRect/        public let wash: CGRect/' \
  -e 's/^        let spill: CGRect/        public let spill: CGRect/' \
  -e 's/^    init?(washSigma: Float, spillSigma: Float) {/    public init?(washSigma: Float, spillSigma: Float) {/' \
  -e 's/^    func render(_ items: \[Item\], size: CGSize, done: @escaping (IOSurface) -> Void) {/    public func render(_ items: [Item], size: CGSize, done: @escaping (IOSurface) -> Void) {/' \
  Sources/QuadlinkCore/GlowRenderer.swift
grep -c "public" Sources/QuadlinkCore/GlowRenderer.swift
```

Expected: `7`.

Then add a public memberwise initializer for `Item`. In `Sources/QuadlinkCore/GlowRenderer.swift`, put these lines directly after the line `        public let spill: CGRect`:

```swift

        public init(frame: CVPixelBuffer, wash: CGRect, spill: CGRect) {
            self.frame = frame
            self.wash = wash
            self.spill = spill
        }
```

- [ ] **Step 5: Write `TileModel`**

Create `Sources/QuadlinkCore/TileModel.swift`:

```swift
import AVFoundation
import Foundation
import os

/// One of Quadlink's four slots: a player that rebuilds itself on a stall, as QuadStream does.
public final class TileModel {
    public let slot: Int
    public let player = AVPlayer()
    public static var baseURL = URL(string: "https://quadlink.et42.net/streams/ll/")!

    private var observers: [NSObjectProtocol] = []
    // `log show --predicate 'subsystem == "net.et42.quadlink"'` reads a tile's history; notice level
    // keeps it on disk, where info would live only in memory
    private static let log = Logger(subsystem: "net.et42.quadlink", category: "tile")
    private var waiting: NSKeyValueObservation?
    private var status: NSKeyValueObservation?
    private var tracks: NSKeyValueObservation?
    // the playback time last seen advancing, and when; for the still-video check
    private var progress: (time: Double, at: Date) = (0, Date())
    private var reportedStill = false
    private var audible = false
    // the relay keeps every playlist live, so a fresh item resumes at its live edge
    private var shown = true
    // frames for the glow
    private var glowOut: AVPlayerItemVideoOutput?
    /// The newest frame that `newFrame()` returned, kept for ticks when this tile has none.
    public var lastFrame: CVPixelBuffer?

    var url: URL { Self.baseURL.appendingPathComponent("\(slot)") }

    public init(slot: Int) {
        self.slot = slot
        player.isMuted = true
        waiting = player.observe(\.timeControlStatus) { [slot] player, _ in
            let state = ["paused", "waiting", "playing"][player.timeControlStatus.rawValue]
            let reason = player.reasonForWaitingToPlay?.rawValue ?? "-"
            Self.log.notice("slot \(slot) player \(state, privacy: .public) reason \(reason, privacy: .public)")
        }
        restart("start")
    }

    /// The newest frame, if one arrived since the last call.
    public func newFrame() -> CVPixelBuffer? {
        guard let out = glowOut else { return nil }
        let t = out.itemTime(forHostTime: CACurrentMediaTime())
        guard out.hasNewPixelBuffer(forItemTime: t) else { return nil }
        return out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil)
    }

    /// Plays this tile's sound or not. A tile that isn't heard has its audio track switched off,
    /// so it isn't decoded at all; muting alone still decodes and resamples it.
    public func setAudible(_ on: Bool) {
        audible = on
        player.isMuted = !on
        enableAudio()
    }

    private func enableAudio() {
        for t in player.currentItem?.tracks ?? [] where t.assetTrack?.mediaType == .audio {
            if t.isEnabled != audible { t.isEnabled = audible }
        }
    }

    /// Plays the tile or stops it entirely: a tile off screen neither downloads nor decodes. It
    /// comes back with a fresh item, which the relay starts at its live edge.
    public func setShown(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        if on {
            restart("shown")
        } else {
            Self.log.notice("slot \(self.slot) stopped: hidden")
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            player.replaceCurrentItem(with: nil)
        }
    }

    public func restart(_ why: String) {
        observers.forEach(NotificationCenter.default.removeObserver)
        if let old = player.currentItem, let a = old.accessLog()?.events.last {
            Self.log.notice(
                "slot \(self.slot) replacing item: \(why, privacy: .public); last access: \(a.numberOfStalls) stalls, \(a.numberOfBytesTransferred) bytes, \(a.numberOfMediaRequests) requests, \(a.segmentsDownloadedDuration, format: .fixed(precision: 1)) s downloaded"
            )
        } else {
            Self.log.notice("slot \(self.slot) new item: \(why, privacy: .public)")
        }
        let item = AVPlayerItem(url: url)
        // the decoder's own buffers, which Metal reads in place: no copy, no conversion
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        item.add(out)
        glowOut = out
        lastFrame = nil
        // spatial audio processing costs a few percent of a core on the audio thread
        item.allowedAudioSpatializationFormats = []
        observers = [
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main
            ) { [weak self] _ in self?.restart("stalled") },
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
            ) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                self?.restart("failed to play to end: \(error.map { "\($0.domain) \($0.code)" } ?? "no error")")
            },
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemNewErrorLogEntry, object: item, queue: .main
            ) { [slot] _ in
                guard let e = item.errorLog()?.events.last else { return }
                Self.log.notice("slot \(slot) error log: \(e.errorStatusCode) \(e.errorDomain, privacy: .public) \(e.errorComment ?? "", privacy: .public)")
            },
        ]
        // a failed item (relay restarting, HTTP error) is retried after a pause
        status = item.observe(\.status) { [weak self, slot] item, _ in
            let state = ["unknown", "ready", "failed"][item.status.rawValue]
            Self.log.notice("slot \(slot) item \(state, privacy: .public) \(item.error.map { "\($0)" } ?? "", privacy: .public)")
            guard item.status == .failed else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.restart("failed, retrying") }
        }
        // HLS lists its tracks only once the stream loads, and again after a discontinuity
        tracks = item.observe(\.tracks) { [weak self] _, _ in self?.enableAudio() }
        player.replaceCurrentItem(with: item)
        player.play()
        progress = (0, Date())
        reportedStill = false
    }

    /// Logs once when a playing tile's time has stood still for `limit` seconds, and again when
    /// it moves; it changes nothing, so the log shows whether AVFoundation ever freezes silently.
    public func checkProgress(limit: TimeInterval = 10) {
        guard shown, let item = player.currentItem else { return }
        let t = item.currentTime().seconds
        if t.isFinite, t != progress.time {
            if reportedStill { Self.log.notice("slot \(self.slot) video moving again at \(t, format: .fixed(precision: 1)) s") }
            progress = (t, Date())
            reportedStill = false
        } else if !reportedStill, Date().timeIntervalSince(progress.at) >= limit {
            reportedStill = true
            let state = ["paused", "waiting", "playing"][player.timeControlStatus.rawValue]
            Self.log.error(
                "slot \(self.slot) video still for \(limit, format: .fixed(precision: 0)) s: player \(state, privacy: .public), reason \(self.player.reasonForWaitingToPlay?.rawValue ?? "-", privacy: .public), item \(["unknown", "ready", "failed"][item.status.rawValue], privacy: .public), buffer empty \(item.isPlaybackBufferEmpty), likely to keep up \(item.isPlaybackLikelyToKeepUp)"
            )
        }
    }
}
```

- [ ] **Step 6: Run the tests to make sure they pass**

Run: `cd ~/Developer/quadlink-mac && swift test --filter QuadlinkCoreTests 2>&1 | tail -5`
Expected: `Test run with 14 tests passed`.

- [ ] **Step 7: Make sure `QuadlinkCore` imports no AppKit**

Run: `cd ~/Developer/quadlink-mac && grep -n "import AppKit\|import UIKit\|NSColor\|NSView" Sources/QuadlinkCore/*.swift; echo "exit $?"`
Expected: `exit 1` (no matches).

- [ ] **Step 8: Commit**

```bash
cd ~/Developer/quadlink-mac
git add Sources/QuadlinkCore Tests/QuadlinkCoreTests/GlowGeometryTests.swift
git commit -m "QuadlinkCore: TileModel, the glow geometry under test, and the Metal glow renderer"
```

---

### Task 3: The SwiftUI app with tiles playing in their layout

**Files:**
- Modify: `Package.swift`, `Makefile`
- Create: `Sources/Quadlink/QuadlinkApp.swift`, `Sources/Quadlink/WallView.swift`, `Sources/Quadlink/ZoneLayout.swift`, `Sources/Quadlink/PlayerLayerView.swift`, `Sources/Quadlink/WindowChrome.swift`

**Interfaces:**
- Consumes: `WallModel` (Task 1), `TileModel` (Task 2).
- Produces:
  - `struct WallView: View` with `init(model: WallModel, tiles: [TileModel])` and a private `sync()` that Tasks 4 to 7 extend.
  - `struct ZoneLayout: Layout` (`frames: [Int: CGRect]`) and `struct SlotKey: LayoutValueKey`.
  - `struct PlayerLayerView: NSViewRepresentable` (`player: AVPlayer`).
  - `struct WindowChrome: NSViewRepresentable` and `final class ChromeView: NSView`.

- [ ] **Step 1: Add the app target and the Makefile product**

In `Package.swift`, add this line directly after the line `        .executableTarget(name: "QuadlinkMac", dependencies: ["Zones"]),`:

```swift
        .executableTarget(name: "Quadlink", dependencies: ["QuadlinkCore", "Zones"]),
```

In `Makefile`, replace the lines from `CONFIG ?= release` through the end of the `app:` recipe with:

```make
CONFIG ?= release
# the SwiftUI app; PRODUCT=QuadlinkMac builds the AppKit one until it is removed
PRODUCT ?= Quadlink
APP := build/Quadlink.app

.PHONY: app run sweep bench bench-accept clean

# an ad hoc signature is enough for a build that never leaves this Mac
app:
	swift build -c $(CONFIG) --product $(PRODUCT)
	mkdir -p $(APP)/Contents/MacOS
	cp Info.plist $(APP)/Contents/Info.plist
	cp .build/$(CONFIG)/$(PRODUCT) $(APP)/Contents/MacOS/Quadlink
	codesign --force --sign - $(APP)
```

- [ ] **Step 2: Write the tile layout and the video view**

Create `Sources/Quadlink/ZoneLayout.swift`:

```swift
import SwiftUI

/// The slot a tile shows, for `ZoneLayout`.
struct SlotKey: LayoutValueKey {
    static let defaultValue = 0
}

/// Places each tile at the frame the layout engine gave its slot, in points from the top-left.
struct ZoneLayout: Layout {
    let frames: [Int: CGRect]

    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for s in subviews {
            guard let f = frames[s[SlotKey.self]] else { continue }
            s.place(
                at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), anchor: .topLeading,
                proposal: ProposedViewSize(width: f.width, height: f.height)
            )
        }
    }
}
```

Create `Sources/Quadlink/PlayerLayerView.swift`:

```swift
import AVFoundation
import SwiftUI

/// A tile's video: the player's own layer, which AVFoundation hands to the display hardware.
/// SwiftUI's VideoPlayer would add playback controls.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context _: Context) -> PlayerNSView { PlayerNSView(player: player) }

    func updateNSView(_ view: PlayerNSView, context _: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

final class PlayerNSView: NSView {
    let playerLayer = AVPlayerLayer()

    init(player: AVPlayer) {
        super.init(frame: .zero)
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        // a layer set before wantsLayer makes the view host it, so the player's layer is the view's
        layer = playerLayer
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }
}
```

- [ ] **Step 3: Write the window access**

Create `Sources/Quadlink/WindowChrome.swift`:

```swift
import SwiftUI

/// The window itself, for what SwiftUI doesn't reach: a black background behind the title bar,
/// and a fixed size for the benchmark.
struct WindowChrome: NSViewRepresentable {
    func makeNSView(context _: Context) -> ChromeView { ChromeView() }
    func updateNSView(_: ChromeView, context _: Context) {}
}

final class ChromeView: NSView {
    private var configured = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !configured else { return }
        configured = true
        window.backgroundColor = .black
        // the benchmark needs the same window every run, not the one saved from use
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--size"), i + 2 < args.count,
           let w = Double(args[i + 1]), let h = Double(args[i + 2]) {
            window.setContentSize(NSSize(width: w, height: h))
            window.center()
        }
    }

    override func hitTest(_: NSPoint) -> NSView? { nil }
}
```

- [ ] **Step 4: Write the wall**

Create `Sources/Quadlink/WallView.swift`:

```swift
import QuadlinkCore
import SwiftUI

/// The window's content: Quadlink's tiles arranged by the ranked layouts for its size.
struct WallView: View {
    @Bindable var model: WallModel
    let tiles: [TileModel]

    var body: some View {
        GeometryReader { geo in
            ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                ForEach(model.placements.map(\.slot), id: \.self) { slot in
                    PlayerLayerView(player: tiles[slot - 1].player)
                        .layoutValue(key: SlotKey.self, value: slot)
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
        .background(.black)
        .ignoresSafeArea()
        .background(WindowChrome())
        .onChange(of: model.placements.map(\.slot), initial: true) { sync() }
        .onChange(of: model.heard, initial: true) { sync() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            tiles.forEach { $0.checkProgress() }
        }
    }

    /// Starts or stops each player for its place on screen, and lets only the heard tile decode
    /// sound.
    private func sync() {
        let shown = Set(model.placements.map(\.slot))
        for t in tiles {
            t.setShown(shown.contains(t.slot))
            t.setAudible(model.heard == t.slot)
        }
    }
}
```

- [ ] **Step 5: Write the app**

Create `Sources/Quadlink/QuadlinkApp.swift`:

```swift
import QuadlinkCore
import SwiftUI

@main
struct QuadlinkApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = WallModel()
    @State private var tiles = WallModel.slots.map { TileModel(slot: $0) }

    var body: some Scene {
        // one window: the wall is the app
        Window("Quadlink", id: "wall") {
            WallView(model: model, tiles: tiles)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}
```

- [ ] **Step 6: Build**

Run: `cd ~/Developer/quadlink-mac && make app 2>&1 | grep -E "error|warning: |signature" | grep -v Sendable`
Expected: `build/Quadlink.app: replacing existing signature`, and no errors.

- [ ] **Step 7: Check that four tiles play in their layout**

Run:

```bash
pkill -f 'Quadlink.app/Contents/MacOS/Quadlink'; sleep 2
open -n ~/Developer/quadlink-mac/build/Quadlink.app --args -windowSize 1400x700
sleep 15
/usr/bin/log show --last 20s --style compact --predicate 'subsystem == "net.et42.quadlink"' | grep -c "item ready"
```

Expected: `4`. Take a screenshot of the window. Expected: four tiles in a ranked layout with black bars, no controls yet, and the window buttons top-left.

- [ ] **Step 8: Commit**

```bash
cd ~/Developer/quadlink-mac
git add Package.swift Makefile Sources/Quadlink
git commit -m "SwiftUI app: tiles play in their ranked layout through a Layout of player layers"
```

---

### Task 4: The glow behind the tiles

**Files:**
- Create: `Sources/Quadlink/GlowView.swift`
- Modify: `Sources/Quadlink/WallView.swift`

**Interfaces:**
- Consumes: `GlowGeometry`, `GlowRenderer`, `TileModel.newFrame()`, `TileModel.lastFrame` (Task 2), `WallModel.placements` and `WallModel.size` (Task 1).
- Produces: `final class GlowFeed` (`lit: [(tile: TileModel, frame: CGRect)]`, `size: CGSize`), `struct GlowView: NSViewRepresentable` (`feed: GlowFeed`).

- [ ] **Step 1: Write the glow view**

Create `Sources/Quadlink/GlowView.swift`:

```swift
import QuadlinkCore
import SwiftUI

/// What the glow draws from: the lit tiles and the view's size, kept current by WallView.
final class GlowFeed {
    var lit: [(tile: TileModel, frame: CGRect)] = []
    var size: CGSize = .zero
}

/// The ambient glow behind the tiles, redrawn whenever a lit tile has a new frame.
struct GlowView: NSViewRepresentable {
    let feed: GlowFeed

    func makeNSView(context _: Context) -> GlowNSView { GlowNSView(feed: feed) }
    func updateNSView(_ view: GlowNSView, context _: Context) { view.relayout() }
}

final class GlowNSView: NSView {
    private let feed: GlowFeed
    private let glowLayer = CALayer()
    private lazy var renderer: GlowRenderer? = GlowRenderer(
        washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
        spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)
    )
    private var link: CADisplayLink?

    init(feed: GlowFeed) {
        self.feed = feed
        super.init(frame: .zero)
        wantsLayer = true
        glowLayer.contentsGravity = .resize
        layer?.addSublayer(glowLayer)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    // a view's display link follows the screen its window is on, so it starts once there is one
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard link == nil, window != nil else { return }
        let l = displayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    override func layout() {
        super.layout()
        relayout()
    }

    func relayout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let m = GlowGeometry.margin
        glowLayer.frame = bounds.insetBy(dx: -m, dy: -m)
        glowLayer.isHidden = feed.lit.isEmpty
        CATransaction.commit()
    }

    /// Redraws the glow when any lit tile has a new frame.
    @objc private func tick() {
        guard !feed.lit.isEmpty, let renderer else { return }
        var fresh = false
        for (t, _) in feed.lit {
            if let f = t.newFrame() {
                t.lastFrame = f
                fresh = true
            }
        }
        guard fresh else { return }
        let size = feed.size
        let items = feed.lit.compactMap { t, f -> GlowRenderer.Item? in
            guard let frame = t.lastFrame else { return nil }
            let r = GlowGeometry.rects(for: f, in: size)
            return GlowRenderer.Item(frame: frame, wash: r.wash, spill: r.spill)
        }
        renderer.render(items, size: GlowGeometry.canvas(for: size)) { [weak self] surface in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self?.glowLayer.contents = surface
            CATransaction.commit()
        }
    }
}
```

- [ ] **Step 2: Put the glow under the tiles and keep its feed current**

In `Sources/Quadlink/WallView.swift`, add this property after `let tiles: [TileModel]`:

```swift
    @State private var feed = GlowFeed()
```

Replace the `GeometryReader { geo in ... }` block (from `GeometryReader { geo in` to its closing brace before `.background(.black)`) with:

```swift
        GeometryReader { geo in
            ZStack {
                // the glow lies under all tiles, so no tile's light falls on another tile
                GlowView(feed: feed)
                ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                    ForEach(model.placements.map(\.slot), id: \.self) { slot in
                        PlayerLayerView(player: tiles[slot - 1].player)
                            .layoutValue(key: SlotKey.self, value: slot)
                    }
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
```

Add this modifier after `.onChange(of: model.heard, initial: true) { sync() }`:

```swift
        .onChange(of: model.size) { sync() }
```

In `sync()`, add these lines at the end of the function body:

```swift
        feed.size = model.size
        feed.lit = GlowGeometry.lit(model.placements, in: model.size).map { (tiles[$0.slot - 1], $0.frame) }
```

- [ ] **Step 3: Build**

Run: `cd ~/Developer/quadlink-mac && make app 2>&1 | grep -E "error|signature"`
Expected: `build/Quadlink.app: replacing existing signature`.

- [ ] **Step 4: Check the glow against the baseline**

Run:

```bash
pkill -f 'Quadlink.app/Contents/MacOS/Quadlink'; sleep 2
open -n ~/Developer/quadlink-mac/build/Quadlink.app --args -windowSize 1400x700
```

After 15 s, take a screenshot. Expected: blurred colour from the side tiles fills the side bars, as in the baseline. Then resize the window to a 16:9 shape that the tiles fill. Expected: no glow.

- [ ] **Step 5: Commit**

```bash
cd ~/Developer/quadlink-mac
git add Sources/Quadlink/GlowView.swift Sources/Quadlink/WallView.swift
git commit -m "SwiftUI app: the Metal glow behind the tiles"
```

---

### Task 5: Tile numbers, the swap menu, and swap by drag

**Files:**
- Create: `Sources/Quadlink/TileNumber.swift`
- Modify: `Sources/Quadlink/WallView.swift`

**Interfaces:**
- Consumes: `WallModel.swap(_:_:)`, `WallModel.note(for:)`, `WallModel.slots` (Task 1).
- Produces: `struct TileNumber: View` (`model: WallModel`, `slot: Int`, `targeted: Bool`), `struct SwapItems: View` (`model: WallModel`, `slot: Int`), `struct SlotDrag: Transferable` (`slot: Int`), `func animatedSwap(_ model: WallModel, _ a: Int, _ b: Int)`.

- [ ] **Step 1: Write the number, its menu and the drag payload**

Create `Sources/Quadlink/TileNumber.swift`:

```swift
import QuadlinkCore
import SwiftUI

/// Swaps two slots on this device, moving the tiles unless Reduce Motion is on.
func animatedSwap(_ model: WallModel, _ a: Int, _ b: Int) {
    let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    withAnimation(still ? nil : .easeInOut(duration: 0.3)) { model.swap(a, b) }
}

/// The other three slots, in slot order, each swapping its stream into `slot`'s tile.
struct SwapItems: View {
    @Bindable var model: WallModel
    let slot: Int

    var body: some View {
        ForEach(WallModel.slots.filter { $0 != slot }, id: \.self) { other in
            Button {
                animatedSwap(model, slot, other)
            } label: {
                Label("Slot \(other)", systemImage: "\(other).circle.fill")
                if let note = model.note(for: other) { Text(note) }
            }
        }
    }
}

/// A tile's slot number as a glass circle. Its menu swaps this tile's stream with another
/// slot's. During a drag over the tile it takes the prominent glass, the drop target cue.
struct TileNumber: View {
    @Bindable var model: WallModel
    let slot: Int
    let targeted: Bool

    var body: some View {
        if targeted {
            menu.buttonStyle(.glassProminent)
        } else {
            menu.buttonStyle(.glass)
        }
    }

    private var menu: some View {
        Menu {
            Section("Swap Slot \(slot) With") {
                SwapItems(model: model, slot: slot)
            }
        } label: {
            Text("\(slot)")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .fixedSize()
        .help("Swap Slot \(slot)")
        .accessibilityLabel("Slot \(slot)")
    }
}

/// A tile in a drag: its slot, carried as text so no custom file type is needed.
struct SlotDrag: Transferable {
    let slot: Int
    private static let prefix = "quadlink-slot:"

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { "\(prefix)\($0.slot)" }, importing: { (text: String) in
            guard text.hasPrefix(prefix), let n = Int(text.dropFirst(prefix.count)) else {
                throw CocoaError(.coderReadCorrupt)
            }
            return SlotDrag(slot: n)
        })
    }
}
```

- [ ] **Step 2: Put a number on each tile and let tiles drag onto each other**

In `Sources/Quadlink/WallView.swift`, add this property after `@State private var feed = GlowFeed()`:

```swift
    // the tile a drag hovers over, whose number shows the drop cue
    @State private var dropTarget: Int?
```

Replace the tile in the `ForEach` (the two lines `PlayerLayerView(player: tiles[slot - 1].player)` and `.layoutValue(key: SlotKey.self, value: slot)`) with:

```swift
                        PlayerLayerView(player: tiles[slot - 1].player)
                            .overlay(alignment: .topTrailing) {
                                TileNumber(model: model, slot: slot, targeted: dropTarget == slot)
                                    .padding()
                            }
                            .draggable(SlotDrag(slot: slot))
                            .dropDestination(for: SlotDrag.self) { items, _ in
                                guard let from = items.first?.slot, from != slot else { return false }
                                animatedSwap(model, from, slot)
                                return true
                            } isTargeted: { over in
                                if over { dropTarget = slot } else if dropTarget == slot { dropTarget = nil }
                            }
                            .layoutValue(key: SlotKey.self, value: slot)
```

- [ ] **Step 3: Build**

Run: `cd ~/Developer/quadlink-mac && make app 2>&1 | grep -E "error|signature"`
Expected: `build/Quadlink.app: replacing existing signature`.

- [ ] **Step 4: Check the number, the menu and the drag**

Launch it as in Task 4, Step 4. Then check each of these:
1. Each tile shows its slot number as a glass circle in its top-right corner, at an equal distance from the top and right edges.
2. Clicking a number opens a menu headed "Swap Slot N With". It lists the other three slots in slot order, each with its number symbol. A hidden slot shows the subtitle "Hidden", and a slot not on screen shows "Not Shown".
3. Choosing a slot swaps the two tiles with a 0.3 s move, and the numbers move with their streams.
4. Dragging one tile onto another swaps them. During the drag, the target's number shows the prominent glass.

If item 1 shows a plain menu button instead of a glass circle, `Menu` is ignoring the button style. In that case, replace `.menuStyle(.button)` and the `.buttonStyle` lines in `TileNumber` with `.menuStyle(.borderlessButton)` on the menu and `.glassEffect(targeted ? .regular.tint(.accentColor).interactive() : .regular.interactive(), in: .circle)` on the label `Text("\(slot)").frame(width: 28, height: 28)`. Then rebuild and check again.

If item 2 shows the note on the same line as the title, or does not show it, write down the result for the parity check in Task 9. Do not build a custom menu.

- [ ] **Step 5: Commit**

```bash
cd ~/Developer/quadlink-mac
git add Sources/Quadlink/TileNumber.swift Sources/Quadlink/WallView.swift
git commit -m "SwiftUI app: glass tile numbers with the swap menu, and swap by drag"
```

---

### Task 6: The glass control bar

**Files:**
- Create: `Sources/Quadlink/LayoutThumbnail.swift`, `Sources/Quadlink/ControlBar.swift`
- Modify: `Sources/Quadlink/WallView.swift`

**Interfaces:**
- Consumes: `WallModel.layouts`, `index`, `choose(index:)`, `audible`, `hidden`, `chooseAudio(_:)`, `title(_:)` (Task 1).
- Produces: `enum BarRow { case layouts, audio }`, `struct ControlBar: View` (`model: WallModel`, `row: Binding<BarRow?>`), `enum LayoutThumbnail` (`static func image(_: Layout) -> NSImage`), `extension Color { static let quadlinkPurple }`.

- [ ] **Step 1: Write the thumbnails and the purple**

Create `Sources/Quadlink/LayoutThumbnail.swift`:

```swift
import AppKit
import QuadlinkCore
import SwiftUI
import Zones

extension Color {
    /// The web UI's --twitch purple; on dark, its lighter mix with white (--accent-ink there).
    static let quadlinkPurple = Color(nsColor: NSColor(name: "QuadlinkPurple") { appearance in
        appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            ? NSColor(srgbRed: 0xBD / 255, green: 0x91 / 255, blue: 0xFF / 255, alpha: 1)
            : NSColor(srgbRed: 0x91 / 255, green: 0x47 / 255, blue: 0xFF / 255, alpha: 1)
    })
}

enum LayoutThumbnail {
    /// The layout's arrangement as a template image: the streams scaled as one to fit a fixed box
    /// and centred in it, without the bars around them, so every stream keeps its 16:9 shape while
    /// the icon ignores the window's size.
    static func image(_ l: Layout) -> NSImage {
        let box = NSSize(width: 22, height: 16)
        let x0 = l.streams.map(\.x).min()!, y0 = l.streams.map(\.y).min()!
        let bw = l.streams.map { $0.x + $0.w }.max()! - x0, bh = l.streams.map { $0.y + $0.h }.max()! - y0
        let scale = min(box.width / bw, box.height / bh)
        let dx = (box.width - bw * scale) / 2, dy = (box.height - bh * scale) / 2
        let image = NSImage(size: box, flipped: true) { _ in
            NSColor.black.setFill()
            for r in l.streams {
                let rect = NSRect(x: dx + (r.x - x0) * scale, y: dy + (r.y - y0) * scale, width: r.w * scale, height: r.h * scale)
                NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 1.2, yRadius: 1.2).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = WallModel.title(l)
        return image
    }
}
```

- [ ] **Step 2: Write the bar**

Create `Sources/Quadlink/ControlBar.swift`:

```swift
import QuadlinkCore
import SwiftUI

enum BarRow { case layouts, audio }

/// The control bar: one glass capsule with the Layouts and Speaker buttons. Either button puts
/// its row of choices in the capsule in their place, and a Close circle appears beside it. The
/// pieces of glass share a container, so they morph into one another.
struct ControlBar: View {
    @Bindable var model: WallModel
    @Binding var row: BarRow?
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            content
                .padding(.horizontal, 14)
                .frame(height: 40)
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("bar", in: glass)
                // Close is a section of its own beside the centred bar, as the HIG asks of Close
                .overlay(alignment: .leading) {
                    if row != nil {
                        Button { show(nil) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            .controlSize(.extraLarge)
                            .help("Close")
                            .accessibilityLabel("Close")
                            .glassEffectID("close", in: glass)
                            .alignmentGuide(.leading) { d in d[.trailing] + 8 }
                    }
                }
        }
    }

    @ViewBuilder private var content: some View {
        switch row {
        case nil:
            HStack(spacing: 18) {
                Button { show(.layouts) } label: { Image(systemName: "rectangle.split.2x2") }
                    .help("Layouts")
                Button { show(.audio) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: model.audible == nil ? "speaker.slash" : "speaker.wave.2")
                        if let a = model.audible { Text("\(a)") }
                    }
                }
                .help("Audio")
            }
            .buttonStyle(.borderless)
            .font(.system(size: 15))
        case .layouts:
            Picker("Layouts", selection: Binding(get: { model.index }, set: { model.choose(index: $0) })) {
                ForEach(Array(model.layouts.enumerated()), id: \.offset) { i, l in
                    Image(nsImage: LayoutThumbnail.image(l))
                        .help(WallModel.title(l))
                        .tag(i)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .fixedSize()
        case .audio:
            // one slot heard or none: a slot's toggle makes it the only one heard, and the heard
            // slot's toggle silences it
            ControlGroup {
                ForEach(WallModel.slots, id: \.self) { s in
                    Toggle("\(s)", isOn: Binding(get: { model.audible == s }, set: { _ in model.chooseAudio(s) }))
                        .disabled(model.hidden.contains(s))
                        .help("Hear tile \(s)")
                }
            }
            .controlSize(.large)
            .fixedSize()
        }
    }

    /// Opens a row, swaps it for the other, or closes it. With Reduce Motion the glass changes
    /// at once and only the contents fade.
    private func show(_ next: BarRow?) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3)) { row = next }
    }
}
```

- [ ] **Step 3: Put the bar at the bottom centre and close it with Escape**

In `Sources/Quadlink/WallView.swift`, add these properties after `@State private var dropTarget: Int?`:

```swift
    @State private var row: BarRow?
    @FocusState private var focused: Bool
```

Add these modifiers directly after `.background(.black)`:

```swift
        .overlay(alignment: .bottom) {
            ControlBar(model: model, row: $row)
                .padding(.bottom, 12)
        }
        .tint(.quadlinkPurple)
        // Escape backs out of an open row
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onExitCommand { if row != nil { withAnimation(.smooth(duration: 0.3)) { row = nil } } }
        .onAppear { focused = true }
```

- [ ] **Step 4: Build**

Run: `cd ~/Developer/quadlink-mac && make app 2>&1 | grep -E "error|signature"`
Expected: `build/Quadlink.app: replacing existing signature`.

- [ ] **Step 5: Check the bar against the baseline**

Launch it as in Task 4, Step 4. Then check each of these:
1. The bar sits at the bottom centre with the Layouts and Speaker buttons. The Speaker button shows a slashed speaker while nothing is heard, and the speaker with the slot number while a slot is heard.
2. Layouts turns the bar into the layout thumbnails, with the chosen one in purple, and a glass Close circle appears on its left. The bar's centre stays put. The glass morphs smoothly.
3. Speaker turns the bar into toggles 1 to 4. A toggle makes that slot the only one heard, and the heard slot's toggle silences it. Hidden slots are disabled.
4. Close and Escape bring back the main buttons.
5. Switch on Reduce Motion in System Settings > Accessibility > Display, open and close a row, then switch it off again. Expected: no stretch, only a fade.

Take screenshots of the closed bar, the layouts row and the speaker row, for the parity check in Task 9.

- [ ] **Step 6: Commit**

```bash
cd ~/Developer/quadlink-mac
git add Sources/Quadlink/LayoutThumbnail.swift Sources/Quadlink/ControlBar.swift Sources/Quadlink/WallView.swift
git commit -m "SwiftUI app: the glass control bar with its layout and speaker rows"
```

---

### Task 7: Controls hide when the pointer rests

**Files:**
- Modify: `Sources/Quadlink/WallView.swift`, `Sources/Quadlink/WindowChrome.swift`

**Interfaces:**
- Consumes: `ControlBar` and `BarRow` (Task 6), `TileNumber` (Task 5), `WindowChrome` (Task 3).
- Produces: `WindowChrome(controlsVisible: Bool)`, `ChromeView.setButtons(visible: Bool)`.

- [ ] **Step 1: Let the window buttons fade**

In `Sources/Quadlink/WindowChrome.swift`, replace the `WindowChrome` struct with:

```swift
/// The window itself, for what SwiftUI doesn't reach: a black background behind the title bar,
/// a fixed size for the benchmark, and the close, minimize and zoom buttons, which fade with the
/// controls as QuickTime's do.
struct WindowChrome: NSViewRepresentable {
    var controlsVisible: Bool

    func makeNSView(context _: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ view: ChromeView, context _: Context) { view.setButtons(visible: controlsVisible) }
}
```

In the same file, add this method to `ChromeView`, before `override func hitTest`:

```swift
    func setButtons(visible: Bool) {
        guard let buttons = window?.standardWindowButton(.closeButton)?.superview,
              (buttons.alphaValue > 0.5) != visible else { return }
        if visible { buttons.isHidden = false }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = visible ? 0.15 : 0.4
            buttons.animator().alphaValue = visible ? 1 : 0
        }, completionHandler: {
            // faded buttons mustn't keep taking clicks
            if !visible, buttons.alphaValue == 0 { buttons.isHidden = true }
        })
    }
```

- [ ] **Step 2: Track the pointer and fade the controls**

In `Sources/Quadlink/WallView.swift`, add these properties after `@FocusState private var focused: Bool`:

```swift
    // the controls fade out after this long without pointer movement, as playback controls do
    private static let idleHide = 3.0
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var lastPointer: CGPoint?
    @State private var overBar = false
    @State private var barFrame = CGRect.zero
    @State private var menuOpen = false
```

Replace `.background(WindowChrome())` with:

```swift
        .background(WindowChrome(controlsVisible: controlsVisible))
```

In the tile overlay, replace `.padding()` after `TileNumber(...)` with:

```swift
                                    .padding()
                                    .opacity(controlsVisible ? 1 : 0)
                                    .allowsHitTesting(controlsVisible)
```

Replace the bar overlay (from `.overlay(alignment: .bottom) {` to its closing brace) with:

```swift
        .overlay(alignment: .bottom) {
            ControlBar(model: model, row: $row)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("wall")) } action: { barFrame = $0 }
                .padding(.bottom, 12)
                .opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible)
        }
        .coordinateSpace(.named("wall"))
        .onContinuousHover(coordinateSpace: .named("wall")) { phase in
            switch phase {
            case let .active(p):
                // AppKit also reports a still pointer when the content under it changes, as fading
                // controls do; only a pointer that went somewhere reveals them
                guard p != lastPointer else { return }
                lastPointer = p
                overBar = barFrame.insetBy(dx: -8, dy: -8).contains(p)
                reveal()
            case .ended:
                overBar = false
                hideTask?.cancel()
                if row == nil, !menuOpen { setControls(false) }
            }
        }
        // a menu open from a number or the menu bar keeps the controls up until it closes
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in menuOpen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            menuOpen = false
            reveal()
        }
        .onChange(of: row) { reveal() }
        .onChange(of: dropTarget) { reveal() }
```

Add these methods after `sync()`:

```swift
    /// Shows the controls and restarts the countdown to hiding them. An open row or menu, a
    /// pointer on the bar or a drag keeps them up.
    private func reveal() {
        setControls(true)
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.idleHide))
            guard !Task.isCancelled, row == nil, !overBar, !menuOpen, dropTarget == nil else { return }
            setControls(false)
        }
    }

    private func setControls(_ on: Bool) {
        guard controlsVisible != on else { return }
        withAnimation(.easeOut(duration: on ? 0.15 : 0.4)) { controlsVisible = on }
    }
```

In `.onAppear { focused = true }`, start the countdown too:

```swift
        .onAppear {
            focused = true
            reveal()
        }
```

- [ ] **Step 3: Build**

Run: `cd ~/Developer/quadlink-mac && make app 2>&1 | grep -E "error|signature"`
Expected: `build/Quadlink.app: replacing existing signature`.

- [ ] **Step 4: Check the auto-hide**

Launch it as in Task 4, Step 4, with the pointer over the window. Then check each of these:
1. After 3 s with a still pointer, the bar, the numbers and the window buttons fade out over 0.4 s. Over the next 5 s, they stay out.
2. Moving the pointer brings all three back in 0.15 s. Test this both with Quadlink active and with another app in front.
3. They stay while a row is open, while a number's menu is open, while the pointer rests on the bar and during a drag.
4. A faded bar and faded numbers do not take clicks. A click there reaches the tile.

If item 2 fails while another app is in front, `onContinuousHover` is not firing for an inactive window. In that case, add an `NSTrackingArea` with `[.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect]` to `ChromeView`. Pass each `mouseMoved` location, converted to the window's top-left points, through a closure `var onPointer: ((CGPoint?) -> Void)?` that `WindowChrome` takes as a second property. Then, in `WallView`, route that closure to the same code as the `.active` and `.ended` cases. Remove `hitTest` returning nil only if the tracking area needs it. Record the outcome in the commit message.

- [ ] **Step 5: Commit**

```bash
cd ~/Developer/quadlink-mac
git add Sources/Quadlink/WallView.swift Sources/Quadlink/WindowChrome.swift
git commit -m "SwiftUI app: the bar, numbers and window buttons hide after 3 s of a still pointer"
```

---

### Task 8: The View menu

**Files:**
- Create: `Sources/Quadlink/QuadlinkCommands.swift`
- Modify: `Sources/Quadlink/QuadlinkApp.swift`

**Interfaces:**
- Consumes: `WallModel` (Task 1), `SwapItems` (Task 5), `LayoutThumbnail` (Task 6).
- Produces: `struct QuadlinkCommands: Commands` (`model: WallModel`).

- [ ] **Step 1: Write the commands**

Create `Sources/Quadlink/QuadlinkCommands.swift`:

```swift
import QuadlinkCore
import SwiftUI

/// The View menu: layouts, swaps, which slots are shown and which one is heard. Every control on
/// the wall has its command here, as the HIG asks.
struct QuadlinkCommands: Commands {
    @Bindable var model: WallModel

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Menu("Layouts") {
                ForEach(Array(model.layouts.enumerated()), id: \.offset) { i, l in
                    Toggle(isOn: Binding(get: { model.index == i }, set: { if $0 { model.choose(index: i) } })) {
                        Label { Text(WallModel.title(l)) } icon: { Image(nsImage: LayoutThumbnail.image(l)) }
                    }
                }
            }
            Menu("Swap") {
                ForEach(model.placements.map(\.slot), id: \.self) { slot in
                    Menu("Slot \(slot)") { SwapItems(model: model, slot: slot) }
                }
            }
            Divider()
            ForEach(WallModel.slots, id: \.self) { s in
                Toggle("Show Slot \(s)", isOn: Binding(get: { !model.hidden.contains(s) }, set: { _ in model.toggleHidden(s) }))
                    .keyboardShortcut(KeyEquivalent(Character("\(s)")), modifiers: [])
            }
            Divider()
            Menu("Audio") {
                ForEach(WallModel.slots, id: \.self) { s in
                    Toggle("Tile \(s)", isOn: Binding(get: { model.audible == s }, set: { _ in model.chooseAudio(s) }))
                        .keyboardShortcut(KeyEquivalent(Character("\(s)")), modifiers: .option)
                        .disabled(model.hidden.contains(s))
                }
                Divider()
                Toggle("Mute", isOn: Binding(get: { model.audible == nil }, set: { _ in model.toggleMute() }))
                    .keyboardShortcut("m", modifiers: [])
            }
            Divider()
        }
    }
}
```

- [ ] **Step 2: Attach the commands to the window scene**

In `Sources/Quadlink/QuadlinkApp.swift`, add this modifier after `.defaultSize(width: 1280, height: 720)`:

```swift
        .commands { QuadlinkCommands(model: model) }
```

- [ ] **Step 3: Build**

Run: `cd ~/Developer/quadlink-mac && make app 2>&1 | grep -E "error|signature"`
Expected: `build/Quadlink.app: replacing existing signature`.

- [ ] **Step 4: Check the menu**

Launch it as in Task 4, Step 4, then run:

```bash
osascript -e 'tell application "System Events" to tell process "Quadlink" to get name of every menu item of menu 1 of menu bar item "View" of menu bar 1'
```

Expected: the items include `Layouts`, `Swap`, `Show Slot 1` to `Show Slot 4`, `Audio` and `Enter Full Screen`. Then check these:
1. Key 2 hides slot 2. Its player stops, which the log shows as `slot 2 stopped: hidden`. Key 2 again shows it, which the log shows as `slot 2 new item: shown`.
2. Option-3 makes slot 3 heard, and Option-3 again silences it. M brings back the last heard slot.
3. The checkmarks in View > Layouts, Show Slot and Audio match the wall.
4. The Quadlink menu has About, Hide, Hide Others, Show All and Quit, and the Window menu has Minimize and Zoom. SwiftUI provides these.

- [ ] **Step 5: Commit**

```bash
cd ~/Developer/quadlink-mac
git add Sources/Quadlink/QuadlinkCommands.swift Sources/Quadlink/QuadlinkApp.swift
git commit -m "SwiftUI app: the View menu with layouts, swaps, slots and audio"
```

---

### Task 9: Parity, power, removal of the AppKit app, rollout

**Files:**
- Modify: `Package.swift`, `Makefile`
- Delete: `Sources/QuadlinkMac/` (all three files)

**Interfaces:**
- Consumes: every earlier task.
- Produces: the shipped SwiftUI app as the only app target.

- [ ] **Step 1: Walk through the parity list**

Build and launch the SwiftUI app as in Task 4, Step 4. For each of items 1 to 10 under "Behaviour that must not change" in the spec, check the behaviour and write "pass" or the difference in `docs/superpowers/plans/2026-11-26-swiftui-parity.md`, as one line per item. To compare, build the baseline in a separate checkout:

```bash
git -C ~/Developer/quadlink-mac worktree add /tmp/quadlink-baseline c5ea383
make -C /tmp/quadlink-baseline app
```

Run the baseline from `/tmp/quadlink-baseline/build/Quadlink.app` with `--args --size 1400 700` (its own argument), the SwiftUI app with `--args -windowSize 1400x700`. Take screenshots of both apps: closed bar, layouts row, speaker row, a number's menu, and the glow. Put them side by side in the parity file. Fix every item that is not "pass" before you continue, in this task with its own commit, or report it to the owner if it needs a design decision.

- [ ] **Step 2: Measure power against the baseline**

Save this as `/tmp/quadlink-power.sh`:

```sh
#!/bin/sh
# 60 s of macmon power and ps CPU time per app, A/B/B/A, at 1400x700; prints one line per run
M=$(ls -d /nix/store/*-macmon-*/bin/macmon | head -1)
WS=$(pgrep -x WindowServer)
secs() { /bin/ps -o time= -p "$1" | awk -F: '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; print s }'; }
for app in /tmp/quadlink-baseline/build/Quadlink.app ~/Developer/quadlink-mac/build/Quadlink.app \
           ~/Developer/quadlink-mac/build/Quadlink.app /tmp/quadlink-baseline/build/Quadlink.app; do
  pkill -f 'Quadlink.app/Contents/MacOS/Quadlink'; sleep 2
  case $app in /tmp/quadlink-baseline/*) open -n "$app" --args --size 1400 700 ;; *) open -n "$app" --args -windowSize 1400x700 ;; esac
  sleep 20
  pid=$(pgrep -f 'Quadlink.app/Contents/MacOS/Quadlink' | head -1)
  a0=$(secs $pid); w0=$(secs $WS)
  $M pipe -s 60 -i 1000 > /tmp/qlpow.jsonl 2>/dev/null
  a1=$(secs $pid); w1=$(secs $WS)
  python3 -c "
import json
r = [json.loads(l) for l in open('/tmp/qlpow.jsonl') if l.startswith('{')]
a = lambda k: sum(x[k] for x in r) / len(r)
print('%-60s total %.2f W  app %.1f%%  ws %.1f%%' % ('$app', a('cpu_power') + a('gpu_power'), ($a1 - $a0) / 0.6, ($w1 - $w0) / 0.6))"
done
pkill -f 'Quadlink.app/Contents/MacOS/Quadlink'
```

Run: `sh /tmp/quadlink-power.sh`
Expected: the SwiftUI runs are within 0.1 W total power and within 2 points of app CPU of the baseline runs. If not, report the numbers to the owner before you continue.

If `macmon` is not in the Nix store, run `nix build nixpkgs#macmon --no-link` first.

- [ ] **Step 3: Remove the AppKit app**

Run:

```bash
cd ~/Developer/quadlink-mac
git rm -q -r Sources/QuadlinkMac
sed -i '' '/executableTarget(name: "QuadlinkMac"/d' Package.swift
sed -i '' 's/^# the SwiftUI app; PRODUCT=QuadlinkMac builds the AppKit one until it is removed$/# the app the bundle carries/' Makefile
grep -n "QuadlinkMac" Package.swift Makefile
```

Expected: one match only, `name: "QuadlinkMac",` (the package name).

- [ ] **Step 4: Build, test and sweep**

Run:

```bash
cd ~/Developer/quadlink-mac
swift test --filter QuadlinkCoreTests 2>&1 | tail -2
make app 2>&1 | grep -E "error|signature"
make sweep 2>&1 | tail -3
```

Expected: `Test run with 14 tests passed`, `build/Quadlink.app: replacing existing signature`, and the sweep reports no invariant failures.

- [ ] **Step 5: Point the benchmark at the new size argument**

In `bench/bench.py`, replace `proc = subprocess.Popen([str(APP), "--size", *SIZE], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)` with:

```python
    proc = subprocess.Popen([str(APP), "-windowSize", "x".join(SIZE)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
```

- [ ] **Step 6: Commit and record a new benchmark baseline**

```bash
cd ~/Developer/quadlink-mac
git add -A Package.swift Makefile docs bench/bench.py
git commit -m "Remove the AppKit app: the SwiftUI app passes the parity list and matches its power"
make bench-accept REASON="SwiftUI interface"
git add bench && git commit -m "Benchmark: baseline for the SwiftUI interface"
git worktree remove /tmp/quadlink-baseline
```

- [ ] **Step 7: Roll out to machina and carbon**

On machina: `pkill -f 'Quadlink.app/Contents/MacOS/Quadlink'; open ~/Developer/quadlink-mac/build/Quadlink.app`.

On carbon, when it is reachable (`ssh -o ConnectTimeout=8 eric@carbon.et42.net echo up`):

```bash
rsync -a --delete --exclude .build --exclude build ~/Developer/quadlink-mac/ eric@carbon.et42.net:Developer/quadlink-mac/
ssh eric@carbon.et42.net 'cd ~/Developer/quadlink-mac && make app CONFIG=release 2>&1 | tail -1'
rex -S carbon ls
rex -S carbon block ls -s <Onboarding session id> --json
```

Choose the plain shell block (label `shell`) in the Onboarding session. Check with `rex -S carbon capture -b <block>` that it shows an idle prompt and no Claude session. Then run:

```bash
rex -S carbon send -s <session> -b <block> 'killall Quadlink; open ~/Developer/quadlink-mac/build/Quadlink.app'
rex -S carbon send-key -s <session> -b <block> enter
```

Expected: `ssh eric@carbon.et42.net pgrep -fl Quadlink.app` shows the app running.
