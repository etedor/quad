# Handoff from the quadlink session (2026-11-28)

The quadlink session built this monorepo and hands its work to `quad-coordinator`. The move plan is `docs/plans/2026-11-28-quad-monorepo.md`. Phases 1–2 are done.

## Current state

- **Server:** 21166e1 runs on duke. It contains the relay filler fix: filler runs at real time, starts after 0.5 s, keeps a 1.0 s allowance at splices, and lets a player's startup lead count. In the first hour after the deploy the Mac client had 0 stalls; before, it had 8 in an hour.
- **duke:** it builds from the GitHub repo that is now `etedor/quad`. The old name redirects, and the pinned revision 21166e1 is unchanged. The nix input still says `github:etedor/quadlink`. Phase 3 changes it to `github:etedor/quad?dir=server`.
- **Apple:** the SwiftUI app (`apple/`, last change c874d18 before the move) runs on machina and carbon. Memory with four tiles stays at 130–150 MB.
- **Benchmark:** `apple/bench` pins its own layout. No valid four-tile baseline is recorded, because recording needs growth under 0.5 MB/min.

## Open items

1. **Phase 3:** send one request to the nix `coordinator`: change the quadlink flake input to `github:etedor/quad?dir=server`, test-build and deploy. Rollback is to revert the input.
2. **nix commit 51aca6a** (the flake-lock bump for 21166e1) is not pushed yet. It waits for the owner's OK in the nix coordinator session.
3. **Phases 5–7** of the plan: rename quadlink to quad in the code and on duke. Keep `quadlink.<zone>` as an alias for the Apple TVs. Then retire the old local clones.
4. **Owner hand checks** of the Mac app:
   - the View menu checkmarks follow the clicks;
   - the controls stay up while the pointer rests on a number or on the window buttons;
   - a faded number opens no menu;
   - the window keeps its frame after a relaunch.
5. **Relay fix 3:** when a dead channel's source playlist returns 404, start the quad loop's channel swap at once, after a confirming lookup. Today the swap takes 60–90 s, and the tile shows filler during that time.
6. **Client API:** the first contract in `api/` is the read-only wall state with live updates. The Mac number menu needs it to list the live streams.
7. **Native tvOS client:** it would let the TVs leave QuadStream and the `quadlink.<zone>` alias.
8. **Watch items:**
   - the slot-4 black tile: per-tile playback logging is in place, subsystem `net.et42.quad` (`net.et42.quadlink` before the rename);
   - a one-off memory jump from 96 to 151 MB at about 30 minutes, cause unknown.

## Hard-won facts

- **Buffer target:** the 1.5 s forward buffer must stay below the relay's PART-HOLD-BACK (1.62 s). See `apple/CLAUDE.md`.
- **Profilers:** `heap` and similar tools suspend the app. They caused stalls on all four tiles at the same time.
- **duke builds:** duke's nix build runs the full test suite in a sandbox. Under load, timing-sensitive relay tests fail there that pass locally. Run them in loops under load before a deploy request.
- **The owner's Macs:**
  - Never automate the owner's UI.
  - Ask before restarting the app.
  - Relaunch on carbon after each rebuild the owner should see.
- **GitHub pushes:** the gh token has no `workflow` scope. The main checkout pushes over SSH, which handles `.github/` changes.
- **Deploys:** one deploy request per batch, never while a deploy is in flight. Duplicate channel entries in the config are intentional.
