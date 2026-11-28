# Apple client

SwiftUI app for macOS 26 (`Quadlink.app`), with a platform-neutral core for future tvOS/iOS targets.

## Layout

- `Sources/QuadlinkCore/`: `WallModel` (hidden slots, audio, layout choice), `WallState` (API payload, candidates, tile↔slot mapping, action bodies), `WallClient` (live events and actions), `TileModel` (one AVPlayer per slot), `GlowRenderer` (Metal glow). No AppKit or UIKit imports.
- `Sources/Quadlink/`: the SwiftUI app, views and macOS-only parts.
- `Sources/Zones/`: the layout engine. `zones-sweep` checks its rules.
- `bench/`: the memory and CPU benchmark.

## Build and test

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
make app                                   # build/Quadlink.app
swift test --filter QuadlinkCoreTests      # unit tests
make sweep                                 # layout engine invariants
make bench                                 # memory/CPU benchmark; launches the app
```

## Rules

- Native UI only: built-in SwiftUI/AppKit constructs; no custom-drawn controls without the owner's approval.
- Never drive the owner's pointer, keyboard, menus or apps: no System Events, no posted input. Checks that need interaction go to the owner as a short list.
- Never run `heap`, `leaks`, `vmmap` or `footprint` against the running app: they suspend it and every tile stalls. Read memory with `proc_pid_rusage`.
- Ask before restarting the app the owner is using; `make bench` restarts it.
- Tiles set `preferredForwardBufferDuration = 1.5`, below the relay's PART-HOLD-BACK (1.62 s). Above it, AVFoundation's startup metric keeps every request's metrics and memory grows ~30 MB/min per tile.
- After each rebuild the owner should see, relaunch on carbon: rsync this folder to carbon, `make app CONFIG=release` there, then `killall Quadlink; open <path>/build/Quadlink.app` in carbon's Rex Onboarding shell block.
- Comments: lowercase, terse, why only.
