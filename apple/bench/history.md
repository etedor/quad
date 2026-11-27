# Benchmark baselines

| date | commit | footprint median / peak (MB) | growth (MB/min) | CPU (%) | reason |
|---|---|---|---|---|---|
| 2026-11-24 | e247c99 | 143.5 / 146.9 | -2.03 | 9.7 | first baseline: four live tiles at 1280x720, audio on the primary |
| 2026-11-25 | a01dc1d | 118.2 / 142.6 | -2.08 | 17.8 | glow off without bars, unseen tiles stopped, muted tiles skip audio, release build |
| 2026-11-26 | 921ce0d | 51.4 / 52.5 | -0.27 | 2.9 | SwiftUI interface; 1.5 s forward buffer ends AVFoundation's startup-metric growth |
