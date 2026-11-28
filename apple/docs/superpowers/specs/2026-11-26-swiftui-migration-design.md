# Move the Quadlink interface to SwiftUI

## Goal

Replace the AppKit interface of the Quadlink macOS client with SwiftUI. Do this for two reasons:

- We keep less of our own code. SwiftUI supplies the glass bar, menu buttons, menu commands and saved settings that we now build by hand.
- The app feels native on macOS. Later, the same views can run on tvOS and iOS.

The user sees no change in look, behaviour or power use. The baseline is commit `c5ea383`.

## Non-goals

- No new features.
- No tvOS or iOS targets yet. A Swift package cannot build those apps; they need an Xcode project later. This design only keeps the code ready for them.
- No changes to the relay, the layout engine (`Zones`) or the glow's look.

## Package structure

| Target | Kind | Contents |
|---|---|---|
| `Zones` | library | The layout engine. Unchanged. |
| `QuadlinkCore` | library, new | Platform-neutral model and media: `TileModel` (one `AVPlayer` per slot, rebuild on stall and on failure, the playback log, the still-video check, the frame output for the glow), `WallModel` (slot order, hidden slots, audible slot, chosen layout, swap rules), `GlowRenderer` (Metal). No AppKit and no UIKit imports. |
| `Quadlink` | executable | The SwiftUI `App`, its views and the macOS-only parts: the window chrome fade and the `-windowSize` argument. |
| `zones-sweep` | executable | Unchanged. |

Views that tvOS and iOS can use later live in `Quadlink` for now, inside `#if os(macOS)` branches only where the platforms differ. When the Xcode project arrives, they move to a shared `QuadlinkUI` target.

## Built-in constructs and our own code

| Part | SwiftUI or system construct | Our own code |
|---|---|---|
| App, window, saved window frame | `App`, `Window`, `.windowStyle(.hiddenTitleBar)`, `NSWindow.setFrameAutosaveName` | the frame autosave, since `.restorationBehavior(.disabled)` turns off SwiftUI's own |
| Menu bar | `.commands` with `CommandMenu` and `CommandGroup` | none |
| Saved settings | `UserDefaults` in `WallModel`, which `@Observable` needs instead of `@AppStorage` | none |
| Tile placement | the `Layout` protocol | a `ZoneLayout` that places tiles at the frames that `Zones` returns |
| Video in a tile | `AVPlayerLayer` | a thin `NSViewRepresentable` that hosts the layer. SwiftUI's `VideoPlayer` adds its own controls, so we do not use it. |
| Tile number and swap menu | AppKit's glass `NSButton` hosted through `NSViewRepresentable`, with an `NSMenu`. SwiftUI's glass `Menu` stays nearly clear over video, while the AppKit button adapts its disc and label to the picture beneath | the representable |
| Control bar | `GlassEffectContainer`, `.glassEffect`, `.glassEffectID` for the morph, `Picker` with `.segmented` style | none |
| Close button | `Button` with `.buttonStyle(.glass)` and `.buttonBorderShape(.circle)` | none |
| Escape closes a row | `.onExitCommand` (macOS and tvOS) | none |
| Reduce Motion | `@Environment(\.accessibilityReduceMotion)` | none |
| Auto-hide after 3 s | `NSTrackingArea` with `.activeAlways`; `.onContinuousHover` does not fire in an inactive window | a timer that fades the controls |
| Window buttons fade with the controls | none in SwiftUI | access to the `NSWindow` through a small representable, macOS only |
| Ambient glow | `CADisplayLink` | the Metal renderer, shown behind the tiles through a representable |
| Playback log | `os.Logger` | the log calls |

## Behaviour that must not change

The new app must keep each item in this list. The parity check in "Testing" walks through it.

1. Layouts: the ranked set from `Zones` for the window size, chosen from the bar and from View > Layouts. A resize keeps the same structure, or else the same kind.
2. Show or hide slots 1 to 4 from the View menu. A hidden slot's player stops, and it starts again at the live edge when shown.
3. Audio: one tile or none. The Speaker row and View > Audio > Tile 1 to 4 and Mute choose it. The View menu has no keyboard shortcuts. Audio stays with its stream. A hidden slot cannot be heard. When a swap moves the audible stream off the screen, the stream that takes its tile becomes audible.
4. Swap: the number button's menu ("Swap Slot N With", the other three slots in slot order, with "Not Shown" or "Hidden" subtitles) and View > Swap. Tiles do not drag; the number's menu is the one way to swap. A swap trades the two slots' places and their hidden flags on this Mac only. The tiles move with an animation, or without one when Reduce Motion is on.
5. A click on a tile's video does nothing more than reveal the controls.
6. Control bar: bottom centre, Layouts and Speaker buttons. Either button replaces the bar's contents with its row, and the Close circle appears on the leading side. The bar stays centred. Escape closes the row. The capsule changes width smoothly.
7. The bar, the tile numbers and the window buttons fade out after 3 s without pointer movement. They return when the pointer moves, also when Quadlink is not the active app. They stay while a row or menu is open, and while the pointer is on them.
8. Glow: the same look and the same power use as at `c5ea383`. It shows only beside tiles that touch a bar. Overlapping pictures average.
9. Players: rebuild on stall and on a failed item (after 5 s, unless the slot was hidden or rebuilt in the meantime), no spatial audio, audio tracks off for tiles that are not heard, a 1.5 s forward buffer, the playback log and the still-video check.
10. `-windowSize WxH` sets the window size for the benchmark and skips the saved frame.

## Data flow

`WallModel` is an `@Observable` class. It holds the persisted state and applies the rules: swap, hide, audio handoff. The views read it and call its methods. The app holds the four `TileModel`s. Each owns its `AVPlayer` and reports frames to `GlowRenderer`. The layout result (which slot goes in which frame) comes from `WallModel` and `Zones` together. Its input is the view's size, from `GeometryReader`.

## Persistence

`WallModel` keeps the keys `order`, `hidden`, `audible`, `sig` and `kind` in `UserDefaults`. This client has one user, so no migration is needed. The window frame is saved with `NSWindow`'s frame autosave.

## Testing

- **Unit tests for `QuadlinkCore`** (new `QuadlinkCoreTests` target): swap with and without hidden slots, the audio handoff, the hidden-audible rule, and keeping the layout through a resize.
- **`zones-sweep`:** unchanged and still passing.
- **Parity check on machina:** walk through each item in "Behaviour that must not change", and take screenshots of the bar, rows, numbers, menus and glow next to `c5ea383`.
- **Performance:** run the macmon power test (60 s, 1400×700, 3 lit tiles, A/B against `c5ea383`). Accept it when total power is within 0.1 W and app CPU is within 2 points.
- Run the relaunch on carbon after each rebuild that the user is to see.

## Risks

- **Glass morph:** `GlassEffectContainer` morphs on macOS 26 may look different from the current width animation. Compare them side by side before accepting.
- **`Layout` and AVPlayerLayer:** moving `AVPlayerLayer` hosts inside a SwiftUI `Layout` must not rebuild the players. Keep each `TileModel` stable and give each tile view a stable identity, keyed by slot.
- **Auto-hide:** the auto-hide must ignore events from a still pointer, as the AppKit version does.
- **Window buttons:** hiding the window buttons needs the `NSWindow`. Keep that code small and macOS-only.
