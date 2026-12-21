import SwiftUI
import UIKit

/// djay Neural Mix inspired panel: Real on-device CoreML (UVR_MDXNET_9482) AI separation
/// into clean Vocals + Instrumental stems, with instant live Mid/Side preview beforehand.
struct StemMixerView: View {
    @ObservedObject var deck: DeckController

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Label("VOCAL / MUSIC", systemImage: "waveform.and.mic")
                    .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(deck.isAIStemsReady ? .green : .cyan)

                if deck.isAIStemsReady {
                    Text("AI READY")
                        .font(.system(size: 7.5, weight: .black, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.22))
                        .foregroundColor(.green)
                        .cornerRadius(4)
                } else {
                    Text("LIVE DSP")
                        .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.20))
                        .foregroundColor(.orange)
                        .cornerRadius(4)
                }

                Spacer()

                if deck.isSeparatingStems {
                    HStack(spacing: 5) {
                        ProgressView()
                            .scaleEffect(0.6)
                            .tint(.cyan)
                        Text("AI \(Int((deck.stemSeparationProgress * 100).rounded()))%")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(.cyan)
                    }
                } else if !deck.isAIStemsReady {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        deck.runAISeparation()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 9))
                            Text("AI SPLIT")
                                .font(.system(size: 9, weight: .black, design: .monospaced))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            LinearGradient(
                                colors: [Color.cyan, Color.purple],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .foregroundColor(.white)
                        .cornerRadius(6)
                    }
                    .disabled(!deck.hasPlayableAudio || deck.isLoading)
                }
            }

            if deck.isSeparatingStems {
                ProgressView(value: Double(deck.stemSeparationProgress))
                    .tint(.cyan)
                    .scaleEffect(x: 1, y: 1.2)
            }

            if let err = deck.stemError {
                Text(err)
                    .font(.system(size: 9))
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Dual Vocals & Music Bars
            HStack(spacing: 8) {
                stemBar(
                    title: "VOCALS",
                    icon: "mic.fill",
                    value: $deck.vocalLevel,
                    colorA: .pink,
                    colorB: .purple
                )
                stemBar(
                    title: "MUSIC",
                    icon: "guitars.fill",
                    value: $deck.musicLevel,
                    colorA: .cyan,
                    colorB: .blue
                )
            }

            // Quick 1-tap Isolation Buttons
            HStack(spacing: 5) {
                quickChip(title: "ALL", isSelected: deck.vocalLevel > 0.9 && deck.musicLevel > 0.9) {
                    deck.setStemMode(vocal: 1.0, music: 1.0)
                }
                quickChip(title: "VOCAL ONLY", isSelected: deck.vocalLevel > 0.9 && deck.musicLevel < 0.08) {
                    deck.setStemMode(vocal: 1.0, music: 0.0)
                }
                quickChip(title: "MUSIC ONLY", isSelected: deck.vocalLevel < 0.08 && deck.musicLevel > 0.9) {
                    deck.setStemMode(vocal: 0.0, music: 1.0)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.04))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(deck.isAIStemsReady ? Color.green.opacity(0.32) : Color.cyan.opacity(0.18), lineWidth: 1)
        )
    }

    private func stemBar(title: String, icon: String, value: Binding<Float>, colorA: Color, colorB: Color) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 8.5))
                    .foregroundColor(value.wrappedValue > 0.02 ? colorA : .gray)
                Text(title)
                    .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(.white.opacity(0.85))
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
            }

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let fill = max(0, min(w, w * CGFloat(value.wrappedValue)))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.black.opacity(0.65))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.white.opacity(0.12), lineWidth: 0.8)
                        )
                    RoundedRectangle(cornerRadius: 6)
                        .fill(LinearGradient(colors: [colorA, colorB], startPoint: .leading, endPoint: .trailing))
                        .frame(width: fill)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            let ratio = Float(min(max(0, g.location.x / w), 1))
                            value.wrappedValue = ratio < 0.04 ? 0.0 : (ratio > 0.96 ? 1.0 : ratio)
                        }
                )
            }
            .frame(height: 18)
        }
    }

    private func quickChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Text(title)
                .font(.system(size: 8.5, weight: .black, design: .monospaced))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(isSelected ? Color.cyan.opacity(0.32) : Color.white.opacity(0.06))
                .foregroundColor(isSelected ? .white : .gray)
                .cornerRadius(5)
        }
    }
}
