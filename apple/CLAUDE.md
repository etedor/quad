# Apple client

SwiftUI apps for macOS 26 (`Quad.app`), tvOS 26 and iOS 26, on a platform-neutral core.

## Layout

- `Sources/QuadCore/`: `WallModel` (audio, layout choice), `WallState` (API payload, candidates, tile↔slot mapping, action bodies), `WallClient` (live events and actions), `TileModel` (one AVPlayer per slot), `GlowRenderer` (Metal glow). No AppKit or UIKit imports.
- `Sources/Quad/`: the SwiftUI app, views and macOS-only parts.
- `Sources/Zones/`: the layout engine. `zones-sweep` checks its rules.
- `tvOS/`: the tvOS app (Apple TV). `iOS/`: the iOS app (iPhone, iPad). `UIKitShared/`: the glow host, video view and server settings both use. `project.yml` generates their Xcode project with XcodeGen (the .xcodeproj is not in git).
- `bench/`: the memory and CPU benchmark.

## Build and test

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
make app                                   # build/Quad.app
swift test --filter QuadCoreTests      # unit tests
make sweep                                 # layout engine invariants
make playground                            # build/QuadPlayground.app: the bar and labels on mock state
make tv-install QUAD_TEAM=8VL6X88U37       # tvOS on Office: Apple TV 4K (AppleTV6,2, A10X), UDID 06706d2ef8375b2a528280cc2a8ab5e719e1b3ea
make tv-install QUAD_TEAM=8VL6X88U37 TV=living-room  # tvOS on Living Room: Apple TV 4K 2nd gen (AppleTV11,1, A12), UDID 19c319555ac3cd1fb6c5949499f468cf14bd94df
                                           # free-team profiles last 7 days per device; reinstalling renews them
make ios-install QUAD_TEAM=8VL6X88U37 IOS_ID=00008150-001642C61100401C  # iOS: the same on the owner's iPhone "Pine"
make tv-test / make ios-test               # UI tests in the simulator; the tvOS simulator beeps (navigation clicks), so run it only when needed
make bench                                 # memory/CPU benchmark; launches the app
```

## Rules

- Native UI only: built-in SwiftUI/AppKit constructs; no custom-drawn controls without the owner's approval.
- Never drive the owner's pointer, keyboard, menus or apps: no System Events, no posted input. Checks that need interaction go to the owner as a short list.
- Never run `heap`, `leaks`, `vmmap` or `footprint` against the running app: they suspend it and every tile stalls. Read memory with `proc_pid_rusage`.
- Ask before restarting the app the owner is using; `make bench` restarts it.
- Tiles set `preferredForwardBufferDuration = 1.5`, below the relay's PART-HOLD-BACK (1.62 s). Above it, AVFoundation's startup metric keeps every request's metrics and memory grows ~30 MB/min per tile.
- After each rebuild the owner should see, relaunch on carbon: carbon has no Xcode, so build `make app CONFIG=release` here, rsync `build/Quad.app/` to carbon:Developer/quad/apple/build/Quad.app/, then relaunch over ssh: `ssh eric@carbon.et42.net 'killall Quad; sleep 2; open ~/Developer/quad/apple/build/Quad.app'`. Never type it through Rex: carbon's Rex blocks run Claude sessions, not a shell.
- Comments: lowercase, terse, why only.
