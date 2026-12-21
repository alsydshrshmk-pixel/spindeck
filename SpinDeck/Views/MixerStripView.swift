import SwiftUI

struct MixerStripView: View {
    @EnvironmentObject var engine: DJEngine
    @ObservedObject var deckA: DeckController
    @ObservedObject var deckB: DeckController

    var body: some View {
        VStack(spacing: 12) {
            // Channel Gain Sliders + Master
            HStack(spacing: 16) {
                VStack(spacing: 4) {
                    Text("VOL A")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(DeckID.a.accentColor)
                    Slider(value: $deckA.channelVolume, in: 0...1)
                        .tint(DeckID.a.accentColor)
                }

                VStack(spacing: 4) {
                    Text("MASTER")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                    Slider(value: $engine.masterVolume, in: 0...1)
                        .tint(.white)
                }

                VStack(spacing: 4) {
                    Text("VOL B")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(DeckID.b.accentColor)
                    Slider(value: $deckB.channelVolume, in: 0...1)
                        .tint(DeckID.b.accentColor)
                }
            }

            // Crossfader
            VStack(spacing: 4) {
                HStack {
                    Text("A")
                        .font(.system(size: 12, weight: .black))
                        .foregroundColor(DeckID.a.accentColor)
                    Spacer()
                    Text("CROSSFADER")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.gray)
                    Spacer()
                    Text("B")
                        .font(.system(size: 12, weight: .black))
                        .foregroundColor(DeckID.b.accentColor)
                }

                HStack(spacing: 8) {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) {
                            engine.crossfader = -1.0
                        }
                    } label: {
                        Image(systemName: "arrowtriangle.left.fill")
                            .font(.system(size: 11))
                            .foregroundColor(DeckID.a.accentColor)
                    }

                    Slider(value: $engine.crossfader, in: -1.0...1.0)
                        .tint(.white)

                    Button {
                        withAnimation(.easeOut(duration: 0.15)) {
                            engine.crossfader = 1.0
                        }
                    } label: {
                        Image(systemName: "arrowtriangle.right.fill")
                            .font(.system(size: 11))
                            .foregroundColor(DeckID.b.accentColor)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(white: 0.09))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }
}
