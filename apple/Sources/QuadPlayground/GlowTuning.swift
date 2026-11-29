import QuadCore
import SwiftUI

/// Live controls for the edge glow on trial: each slider changes the next frame.
struct GlowTuningPanel: View {
    @State private var style = GlowFeed.style
    @State private var t = GlowFeed.tuning

    var body: some View {
        Form {
            Picker("Glow", selection: $style) {
                Text("Current").tag(GlowFeed.Style.wash)
                Text("Edges").tag(GlowFeed.Style.edges)
            }
            .pickerStyle(.segmented)
            Section("Edges") {
                knob("Strength", $t.strength, 0...1, "%.2f")
                knob("Colour", $t.chroma, 0.5...2, "%.2f×")
                knob("Fade distance", $t.falloff, 20...400, "%.0f pt")
                knob("Softness", $t.softness, 0...150, "%.0f pt")
                knob("Spread", $t.spread, 0...200, "%.0f pt")
                knob("Spread with distance", $t.spreadSlope, 0...2, "%.2f×")
                knob("Dither", $t.dither, 0...4, "%.1f steps")
            }
            Button("Reset") { t = EdgeGlowRenderer.Tuning() }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .onChange(of: style) { _, s in GlowFeed.style = s }
        .onChange(of: t) { _, v in GlowFeed.tuning = v }
    }

    private func knob(_ name: String, _ value: Binding<Float>, _ range: ClosedRange<Float>, _ format: String) -> some View {
        LabeledContent {
            HStack {
                Slider(value: value, in: range)
                Text(String(format: format, value.wrappedValue))
                    .monospacedDigit()
                    .frame(width: 80, alignment: .trailing)
            }
        } label: {
            Text(name)
        }
    }
}
