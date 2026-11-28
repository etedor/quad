"""Measure the app's memory and CPU while it plays Quadlink's tiles, against a recorded baseline.

    make bench                      measure and compare; exits 1 on a regression
    make bench-accept REASON="..."  measure and record the result as the new baseline

The baseline only moves with a reason, and every accepted run is logged in bench/history.md,
so each increase in resource use carries its justification next to the commit that caused it.

The app runs at a fixed 1280×720 window, which must stay visible: a hidden or covered window
holds less video memory. The tiles are live streams, so results move with what they carry (bit rate, resolution, a
tile switching channel). Compare runs taken with the same tiles on screen.
"""

import argparse
import datetime
import json
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "build/Quadlink.app/Contents/MacOS/Quadlink"
BASELINE = ROOT / "bench/baseline.json"
HISTORY = ROOT / "bench/history.md"
INTERVAL = 5.0
# window size and visibility change how much video memory the players hold
SIZE = ("1280", "720")
# the wall state the app would otherwise read from the owner's saved settings; arguments win over
# them without changing them. A saved layout that the bench size doesn't offer falls back to the
# first one ranked, which can be a single stream
WALL = ["-order", "(1,2,3,4)", "-hidden", "()", "-audible", "0", "-sig", "h(v(L,L),v(L,L))", "-kind", "4 streams, 4 large"]

# a regression is a rise beyond both a relative and an absolute margin, so noise on small
# numbers does not trip it
LIMITS = {
    "footprint_median_mb": (1.10, 2.0),
    "footprint_peak_mb": (1.15, 3.0),
    "cpu_percent": (1.20, 2.0),
}
# memory still climbing after the warm-up is a leak, whatever the baseline
MAX_GROWTH_MB_PER_MIN = 0.5


def footprint_bytes(pid: int) -> int:
    with tempfile.NamedTemporaryFile(suffix=".json") as f:
        subprocess.run(["/usr/bin/footprint", "-j", f.name, str(pid)], check=True, capture_output=True)
        return json.load(open(f.name))["processes"][0]["footprint"]


def cpu_seconds(pid: int) -> float:
    out = subprocess.run(["/bin/ps", "-o", "time=", "-p", str(pid)], check=True, capture_output=True, text=True)
    parts = [float(p) for p in out.stdout.strip().replace("-", ":").split(":")]
    total = 0.0
    for p in parts:
        total = total * 60 + p
    return total


def slope_per_min(times: list[float], values: list[float]) -> float:
    mt, mv = statistics.fmean(times), statistics.fmean(values)
    den = sum((t - mt) ** 2 for t in times)
    return 0.0 if den == 0 else sum((t - mt) * (v - mv) for t, v in zip(times, values)) / den * 60


def measure(seconds: float, warmup: float) -> dict:
    subprocess.run(["make", "-C", str(ROOT), "app", "CONFIG=release"], check=True, capture_output=True)
    subprocess.run(["pkill", "-f", str(APP)], capture_output=True)
    time.sleep(1)
    proc = subprocess.Popen([str(APP), "-windowSize", "x".join(SIZE), *WALL], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(warmup)
        t0, c0 = time.monotonic(), cpu_seconds(proc.pid)
        times, mbs = [], []
        while (now := time.monotonic()) - t0 <= seconds:
            times.append(now - t0)
            mbs.append(footprint_bytes(proc.pid) / 2**20)
            time.sleep(INTERVAL)
        cpu = (cpu_seconds(proc.pid) - c0) / (time.monotonic() - t0) * 100
    finally:
        proc.terminate()
    return {
        "footprint_median_mb": round(statistics.median(mbs), 1),
        "footprint_peak_mb": round(max(mbs), 1),
        "growth_mb_per_min": round(slope_per_min(times, mbs), 2),
        "cpu_percent": round(cpu, 1),
        "samples": len(mbs),
        "seconds": round(times[-1]),
    }


def commit() -> str:
    out = subprocess.run(
        ["git", "-C", str(ROOT), "describe", "--always", "--dirty"], capture_output=True, text=True
    )
    return out.stdout.strip() or "unknown"


def compare(result: dict, base: dict) -> list[str]:
    problems = []
    for key, (ratio, slack) in LIMITS.items():
        limit = max(base[key] * ratio, base[key] + slack)
        if result[key] > limit:
            problems.append(f"{key} {result[key]} is over the limit {limit:.1f} (baseline {base[key]})")
    if result["growth_mb_per_min"] > MAX_GROWTH_MB_PER_MIN:
        problems.append(
            f"memory grows {result['growth_mb_per_min']} MB/min after warm-up "
            f"(limit {MAX_GROWTH_MB_PER_MIN})"
        )
    return problems


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--seconds", type=float, default=480)
    ap.add_argument("--warmup", type=float, default=120)
    ap.add_argument("--accept", metavar="REASON", help="record this run as the new baseline")
    args = ap.parse_args()

    result = measure(args.seconds, args.warmup)
    rev = commit()
    print(f"{rev}: " + ", ".join(f"{k} {v}" for k, v in result.items()))

    base = json.loads(BASELINE.read_text()) if BASELINE.exists() else None
    if base:
        for key in LIMITS:
            delta = result[key] - base["metrics"][key]
            print(f"  {key}: {base['metrics'][key]} → {result[key]} ({delta:+.1f})")

    if args.accept:
        if result["growth_mb_per_min"] > MAX_GROWTH_MB_PER_MIN:
            print("not accepted: memory still grows after warm-up; fix the leak first")
            return 1
        when = datetime.date.today().isoformat()
        BASELINE.write_text(
            json.dumps({"commit": rev, "date": when, "reason": args.accept, "metrics": result}, indent=2)
            + "\n"
        )
        if not HISTORY.exists():
            HISTORY.write_text(
                "# Benchmark baselines\n\n"
                "| date | commit | footprint median / peak (MB) | growth (MB/min) | CPU (%) | reason |\n"
                "|---|---|---|---|---|---|\n"
            )
        with HISTORY.open("a") as f:
            f.write(
                f"| {when} | {rev} | {result['footprint_median_mb']} / {result['footprint_peak_mb']} "
                f"| {result['growth_mb_per_min']} | {result['cpu_percent']} | {args.accept} |\n"
            )
        print("baseline recorded")
        return 0

    if not base:
        print('no baseline yet: run make bench-accept REASON="first baseline"')
        return 1
    problems = compare(result, base["metrics"])
    for p in problems:
        print(f"REGRESSION {p}")
    if problems:
        print('if the increase is intended, record it: make bench-accept REASON="why it costs more"')
        return 1
    print("within the baseline")
    return 0


if __name__ == "__main__":
    sys.exit(main())
