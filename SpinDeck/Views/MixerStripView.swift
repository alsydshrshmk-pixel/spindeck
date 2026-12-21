import SwiftUI
import UIKit

struct MixerStripView: View {
    @EnvironmentObject var engine: DJEngine
    @ObservedObject var deckA: DeckController
    @ObservedObject var deckB: DeckController

    private var effectiveLevelA: Float {
        deckA.levelMeter * deckA.channelVolume * engine.crossfadeGain(for: .a) * engine.masterVolume
    }

    private var effectiveLevelB: Float {
        deckB.levelMeter * deckB.channelVolume * engine.crossfadeGain(for: .b) * engine.masterVolume
    }

    var body: some View {
        VStack(spacing: 12) {
            // Stereo LED Level Meters + Channel Faders
            HStack(spacing: 12) {
                VStack(spacing: 4) {
                    HStack {
                        Text("CH A")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .foregroundColor(DeckID.a.accentColor)
                        Spacer()
                        Text("\(Int((deckA.channelVolume * 100).rounded()))%")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(.gray)
                    }
                    Slider(value: $deckA.channelVolume, in: 0...1)
                        .tint(DeckID.a.accentColor)
                    meterBar(level: effectiveLevelA, color: DeckID.a.accentColor)
                }

                VStack(spacing: 4) {
                    HStack {
                        Text("MASTER")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .foregroundColor(.white)
                        Spacer()
                        Text("\(Int((engine.masterVolume * 100).rounded()))%")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(.gray)
                    }
                    Slider(value: $engine.masterVolume, in: 0...1)
                        .tint(.white)
                    meterBar(level: min(1.0, max(effectiveLevelA, effectiveLevelB)), color: .green)
                }

                VStack(spacing: 4) {
                    HStack {
                        Text("CH B")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .foregroundColor(DeckID.b.accentColor)
                        Spacer()
                        Text("\(Int((deckB.channelVolume * 100).rounded()))%")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(.gray)
                    }
                    Slider(value: $deckB.channelVolume, in: 0...1)
                        .tint(DeckID.b.accentColor)
                    meterBar(level: effectiveLevelB, color: DeckID.b.accentColor)
                }
            }

            Divider().background(Color.white.opacity(0.08))

            // Pro Crossfader with quick snap buttons
            VStack(spacing: 6) {
                HStack {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            engine.crossfader = -1.0
                        }
                    } label: {
                        Text("A")
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(engine.crossfader < -0.5 ? DeckID.a.accentColor : DeckID.a.accentColor.opacity(0.18))
                            .foregroundColor(engine.crossfader < -0.5 ? .black : DeckID.a.accentColor)
                            .cornerRadius(5)
                    }

                    Spacer()

                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            engine.crossfader = 0.0
                        }
                    } label: {
                        Text("CROSSFADER")
                            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            .tracking(0.8)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(abs(engine.crossfader) < 0.08 ? Color.white.opacity(0.18) : Color.white.opacity(0.05))
                            .foregroundColor(.white.opacity(0.85))
                            .cornerRadius(5)
                    }

                    Spacer()

                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            engine.crossfader = 1.0
                        }
                    } label: {
                        Text("B")
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(engine.crossfader > 0.5 ? DeckID.b.accentColor : DeckID.b.accentColor.opacity(0.18))
                            .foregroundColor(engine.crossfader > 0.5 ? .black : DeckID.b.accentColor)
                            .cornerRadius(5)
                    }
                }

                ZStack {
                    // Subtle center detent tick
                    Capsule()
                        .fill(Color.white.opacity(0.28))
                        .frame(width: 2, height: 14)

                    Slider(value: $engine.crossfader, in: -1.0...1.0)
                        .tint(engine.crossfader < -0.05 ? DeckID.a.accentColor : (engine.crossfader > 0.05 ? DeckID.b.accentColor : .white))
                }
            }

            // On-device AI Audio Quality Enhancer (Smart Mastering) toggle for both decks
            HStack(spacing: 8) {
                let bothOn = deckA.isAIEnhanceEnabled && deckB.isAIEnhanceEnabled
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    let next = !bothOn
                    deckA.isAIEnhanceEnabled = next
                    deckB.isAIEnhanceEnabled = next
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: bothOn ? "sparkles" : "waveform.path.badge.plus")
                            .font(.system(size: 11, weight: .bold))
                        Text(bothOn ? "AI ENHANCE ON" : "AI ENHANCE")
                            .font(.system(size: 9.5, weight: .black, design: .monospaced))
                            .tracking(0.6)
                        Spacer()
                        Text(bothOn ? "HD MASTER" : "OFF")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(bothOn ? Color.black.opacity(0.25) : Color.white.opacity(0.08))
                            .cornerRadius(4)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        bothOn
                            ? LinearGradient(colors: [.cyan, .purple], startPoint: .leading, endPoint: .trailing)
                            : LinearGradient(colors: [Color.white.opacity(0.06), Color.white.opacity(0.04)], startPoint: .leading, endPoint: .trailing)
                    )
                    .foregroundColor(bothOn ? .white : .white.opacity(0.70))
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(bothOn ? Color.cyan.opacity(0.65) : Color.white.opacity(0.10), lineWidth: 0.8)
                    )
                }
            }
        }
        .padding(12)
        .background(
            LinearGradient(
                colors: [Color(red: 0.09, green: 0.10, blue: 0.14), Color(red: 0.05, green: 0.06, blue: 0.09)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(
                    LinearGradient(
                        colors: [DeckID.a.accentColor.opacity(0.28), Color.white.opacity(0.10), DeckID.b.accentColor.opacity(0.28)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    lineWidth: 1
                )
        )
    }

    private func meterBar(level: Float, color: Color) -> some View {
        let segments = 10
        let activeCount = Int((min(1.0, max(0.0, level)) * Float(segments)).rounded())
        return HStack(spacing: 2) {
            ForEach(0..<segments, id: \.self) { i in
                let active = i < activeCount
                let segColor: Color = i >= 8 ? .red : (i >= 6 ? .yellow : color)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(active ? segColor : Color.white.opacity(0.08))
                    .frame(height: 4)
            }
        }
    }
}
