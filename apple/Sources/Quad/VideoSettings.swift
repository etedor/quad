import SwiftUI

/// Settings > Video: how much of the glow shows in the bars that Crop Black Bars cuts away.
struct VideoSettings: View {
    @AppStorage(barGlowKey) private var barGlow = CroppedVideoDefaults.barGlow

    var body: some View {
        Form {
            LabeledContent("Glow in Bars") {
                HStack {
                    Slider(value: $barGlow, in: 0...1)
                    Text(barGlow, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
    }
}
