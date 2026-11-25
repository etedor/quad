// Checks the layout rules over a grid of window sizes. Usage: zones-sweep [step=40]
// With --dump W H N MINW it prints one ranking instead, for comparing against the web spike.
import Foundation
import Zones

let args = CommandLine.arguments

if args.count == 6, args[1] == "--dump" {
    let (w, h, n, m) = (Double(args[2])!, Double(args[3])!, Int(args[4])!, Double(args[5])!)
    for l in rank(width: w, height: h, count: n, options: .init(minWidth: m)) {
        print(l.streams.map { "\(Int($0.w.rounded()))x\(Int($0.h.rounded()))@\(Int($0.x.rounded())),\(Int($0.y.rounded()))" }
            .joined(separator: " "))
    }
    exit(0)
}

let step = args.count > 1 ? Int(args[1])! : 40
var failures: [String: [String]] = [:]
func fail(_ rule: String, _ at: String) { failures[rule, default: []].append(at) }

func overlap(_ a: Rect, _ b: Rect) -> Double {
    max(0, min(a.x + a.w, b.x + b.w) - max(a.x, b.x)) * max(0, min(a.y + a.h, b.y + b.h) - max(a.y, b.y))
}

var runs = 0, flicker = 0, oscillate: [String] = []
let start = Date()
for minW in [320.0, 420, 480] {
    let o = LayoutOptions(minWidth: minW)
    for n in 1...4 {
        for W in stride(from: 400, through: 5120, by: step) {
            for H in stride(from: 300, through: 4320, by: step) {
                let (w, h) = (Double(W), Double(H))
                let list = rank(width: w, height: h, count: n, options: o)
                runs += 1
                let at = "\(W)x\(H) n=\(n) minW=\(Int(minW))"
                if !list.contains(where: { $0.count == n }) { fail("a layout shows all streams", at) }
                let fullPrimary = fullWidth(width: w, height: h, count: n, options: o).primary
                if !list.contains(where: { $0.count == n && $0.primary >= fullPrimary * same * same }) {
                    fail("all streams at the full-width primary are offered", at)
                }
                if list.filter({ $0.sig == "full" }).count > 1 { fail("the full-width option is offered once", at) }
                for (i, c) in list.enumerated() {
                    let s = c.streams
                    if s.count != c.count || c.count > n { fail("stream count matches", at) }
                    for r in s {
                        let fallback = list.filter { $0.count == n && $0.sig != "full" }
                            .allSatisfy { $0.streams.contains { $0.w < minW - 0.5 } }
                        if r.w < minW - 0.5, !(c.count == n && fallback), c.sig != "full" {
                            fail("only the all-streams fallback goes below the min width", at)
                        }
                        if abs(r.w / r.h - aspect) > 0.01 { fail("every stream is 16:9", at) }
                        if r.x < -0.5 || r.y < -0.5 || r.x + r.w > w + 0.5 || r.y + r.h > h + 0.5 {
                            fail("streams stay inside the window", at)
                        }
                    }
                    for a in s.indices { for b in s.indices where b > a && overlap(s[a], s[b]) > 1 {
                        fail("streams never overlap", at)
                    } }
                    let ws = s.map(\.w).sorted(by: >)
                    if zip(ws, ws.dropFirst()).filter({ $1 < $0 * same }).count > 1 {
                        fail("at most two exact sizes", at)
                    }
                    if i > 0, c.primary > list[i - 1].primary / (same * same) {
                        fail("sorted by primary size, largest first", at)
                    }
                    if c.count < n,
                       list.contains(where: { $0.count > c.count && c.primary <= $0.primary / (same * same) }) {
                        fail("fewer streams only for a bigger primary", at)
                    }
                }
                let kinds = list.map(\.kind).joined(separator: "|")
                for (dw, dh) in [(1.0, 0.0), (0.0, 1.0)] {
                    let k1 = rank(width: w + dw, height: h + dh, count: n, options: o).map(\.kind).joined(separator: "|")
                    guard k1 != kinds else { continue }
                    flicker += 1
                    let k2 = rank(width: w + 2 * dw, height: h + 2 * dh, count: n, options: o)
                        .map(\.kind).joined(separator: "|")
                    if k2 == kinds { oscillate.append(at) }
                }
            }
        }
    }
}

print("\(runs) windows checked (step \(step) pt) in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
if failures.isEmpty { print("all layout rules hold") }
for (rule, list) in failures.sorted(by: { $0.key < $1.key }) {
    print("FAIL \(rule): \(list.count)")
    for d in list.prefix(5) { print("  \(d)") }
}
print("1 pt resizes that change the offered kinds: \(flicker); change and change back (noise): \(oscillate.count)")
for d in oscillate.prefix(5) { print("  \(d)") }
exit(failures.isEmpty && oscillate.isEmpty ? 0 : 1)
