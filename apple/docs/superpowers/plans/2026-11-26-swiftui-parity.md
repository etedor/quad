# SwiftUI parity check

Baseline: `c5ea383` (AppKit). Candidate: branch `swiftui-migration`. Both apps ran at 1400×700 on machina.

| # | Behaviour | Result |
|---|---|---|
| 1 | Layouts from the bar and View > Layouts; a resize keeps structure or kind | pass: unit tests and the layout sweep; the owner used the bar |
| 2 | Show or hide slots from View and keys 1–4 | owner check: press 2 twice |
| 3 | One audible tile; Speaker row, Option-1–4, M | unit tests pass; owner check: Option-3, then M |
| 4 | Swap from the number menu and View > Swap; no drag | pass: unit tests; the owner used the number menu |
| 5 | A click on video only reveals the controls | pass |
| 6 | Bar at bottom centre, rows, leading Close, Escape, width morph | pass: owner reviewed |
| 7 | Bar, numbers and window buttons fade after 3 s and return on pointer movement | pass for the fade; owner check: pointer resting on a number or the window buttons |
| 8 | Glow: same look; beside the tiles at the window's edges only; overlaps average | pass: screenshots below |
| 9 | Players: rebuild on stall and failure, no spatial audio, the tile log | pass: same `TileModel` code in `QuadlinkCore` |
| 10 | Size argument for the benchmark | pass: `-windowSize 1400x700` |

## Power

60 s per run, A/B/B/A, with the owner using the Mac.

| Run | App | Total power | App CPU | WindowServer CPU |
|---|---|---|---|---|
| 1 | baseline | 8.13 W | 19.7 % | 44.3 % |
| 2 | SwiftUI | 7.51 W | 12.9 % | 20.3 % |
| 3 | SwiftUI | 9.94 W | 13.2 % | 26.8 % |
| 4 | baseline | 12.47 W | 13.1 % | 27.2 % |

Use did not stop during the runs, so total power varies by 5 W between runs. App CPU is the reliable value: the SwiftUI app uses the same CPU as the baseline or less.

## Screenshots

Baseline, controls faded:

![baseline](parity/baseline-glow.png)

SwiftUI, controls faded:

![SwiftUI](parity/swiftui-glow.png)
