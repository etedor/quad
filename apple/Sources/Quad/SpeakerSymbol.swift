import SwiftUI

/// The Speaker button's symbol. Both symbols share one place, and the inactive one is hidden, so
/// the button keeps the wider one's width; a hidden view also stays out of accessibility.
struct SpeakerSymbol: View {
    let symbol: String

    var body: some View {
        ZStack {
            ForEach(["speaker.wave.2", "speaker.slash"], id: \.self) { s in
                if s == symbol {
                    Image(systemName: s)
                } else {
                    Image(systemName: s).hidden()
                }
            }
        }
    }
}
