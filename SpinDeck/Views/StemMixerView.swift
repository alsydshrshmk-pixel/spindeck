import SwiftUI
import UIKit

/// Streamlined Hybrid AI Neural Mix panel:
/// One single SPLIT button automatically runs:
/// - Vocals stem  <- UVR-MDX-NET-Voc_FT (best vocal clarity)
/// - Music stem   <- UVR-MDX-NET-Inst_HQ_3 (best instrumental clarity)
struct StemMixerView: View {
    @ObservedObject var deck: DeckController

    private var statusText: String {
        if deck.isSeparatingStems {
            let pct = Int((deck.stemSeparationProgress * 100).rounded())
            return "\(deck.stemPhaseLabel.isEmpty ? "AI" : deck.stemPhaseLabel) \(pct)%"
        } else if deck.isAIStemsReady {
            return "DUAL AI READY"
        } else {
            return "LIVE DSP"
        }
    }

    private var statusColor: Color {
        if deck.isSeparatingStems { return .cyan }
        if deck.isAIStemsReady { return .green }
        return .orange
    }

    var body: some View {
        VStack(spacing: 8) {
            // Tier 1: Title, Status Pill, HQ Denoise Toggle & Single Hybrid SPLIT Button
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Label("AI NEURAL MIX", systemImage: "waveform.and.mic")
                            .font(.system(size: 9.5, weight: .black, design: .monospaced))
                            .foregroundColor(.white.opacity(0.92))

                        Text(statusText)
                            .font(.system(size: 7.2, weight: .black, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(statusColor.opacity(0.20))
                            .foregroundColor(statusColor)
                            .cornerRadius(4)
                            .lineLimit(1)
                    }

                    Text("Vocals: Voc FT • Music: Inst HQ 3")
                        .font(.system(size: 7.5, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.42))
                }

                Spacer(minLength: 4)

                // Auto-Split on track load toggle chip (ON by default)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    deck.autoSplitEnabled.toggle()
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: deck.autoSplitEnabled ? "arrow.triangle.2.circlepath" : "hand.tap")
                            .font(.system(size: 7.5))
                        Text("AUTO")
                            .font(.system(size: 7.5, weight: .black, design: .monospaced))
                    }
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 4)
                    .background(deck.autoSplitEnabled ? Color.cyan.opacity(0.28) : Color.white.opacity(0.08))
                    .foregroundColor(deck.autoSplitEnabled ? .cyan : .gray)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(deck.autoSplitEnabled ? Color.cyan.opacity(0.65) : Color.white.opacity(0.10), lineWidth: 0.8)
                    )
                    .cornerRadius(6)
                }

                // HQ Denoise (Shift-Trick) toggle chip
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    deck.useStemDenoise.toggle()
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: deck.useStemDenoise ? "sparkles" : "bolt.fill")
                            .font(.system(size: 8))
                        Text(deck.useStemDenoise ? "HQ" : "FAST")
                            .font(.system(size: 7.5, weight: .black, design: .monospaced))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(deck.useStemDenoise ? Color.purple.opacity(0.45) : Color.white.opacity(0.08))
                    .foregroundColor(deck.useStemDenoise ? .white : .gray)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(deck.useStemDenoise ? Color.purple.opacity(0.8) : Color.white.opacity(0.10), lineWidth: 0.8)
                    )
                    .cornerRadius(6)
                }
                .disabled(deck.isSeparatingStems)

                // Single One-Tap Hybrid AI Split button
                if deck.isSeparatingStems {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.cyan.opacity(0.16))
                            .frame(width: 66, height: 28)
                        ProgressView()
                            .scaleEffect(0.65)
                            .tint(.cyan)
                    }
                } else {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        deck.runAISeparation()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: deck.isAIStemsReady ? "checkmark.circle.fill" : "wand.and.stars")
                                .font(.system(size: 9.5))
                            Text(deck.isAIStemsReady ? "READY" : "SPLIT")
                                .font(.system(size: 9, weight: .black, design: .monospaced))
                        }
                        .frame(width: 66, height: 28)
                        .background(
                            deck.isAIStemsReady
                                ? LinearGradient(colors: [Color.green.opacity(0.68), Color.teal.opacity(0.68)], startPoint: .leading, endPoint: .trailing)
                                : LinearGradient(colors: [Color.cyan, Color.purple], startPoint: .leading, endPoint: .trailing)
                        )
                        .foregroundColor(.white)
                        .cornerRadius(8)
                        .shadow(color: deck.isAIStemsReady ? .green.opacity(0.25) : .purple.opacity(0.35), radius: 4)
                    }
                    .disabled(!deck.hasPlayableAudio || deck.isLoading || deck.isAIStemsReady)
                }
            }

            if deck.isSeparatingStems {
                ProgressView(value: Double(deck.stemSeparationProgress))
                    .tint(.cyan)
                    .scaleEffect(x: 1, y: 1.25)
            }

            if let err = deck.stemError {
                Text(err)
                    .font(.system(size: 9))
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Tier 2: Dual Vocals (Voc FT) & Music (Inst HQ 3) Bars
            HStack(spacing: 8) {
                stemBar(
                    title: "VOCALS",
                    engineBadge: "Voc FT",
                    icon: "mic.fill",
                    value: $deck.vocalLevel,
                    colorA: .pink,
                    colorB: .purple
                )
                stemBar(
                    title: "MUSIC",
                    engineBadge: "Inst HQ",
                    icon: "guitars.fill",
                    value: $deck.musicLevel,
                    colorA: .cyan,
                    colorB: .blue
                )
            }

            // Tier 3: Quick Isolation Buttons
            HStack(spacing: 5) {
                quickChip(title: "FULL MIX", isSelected: deck.vocalLevel > 0.9 && deck.musicLevel > 0.9) {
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
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            LinearGradient(
                colors: [Color.white.opacity(0.055), Color.white.opacity(0.025)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .cornerRadius(11)
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .stroke(deck.isAIStemsReady ? Color.green.opacity(0.35) : Color.cyan.opacity(0.20), lineWidth: 1)
        )
    }

    private func stemBar(title: String, engineBadge: String, icon: String, value: Binding<Float>, colorA: Color, colorB: Color) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 8.5))
                    .foregroundColor(value.wrappedValue > 0.02 ? colorA : .gray)
                Text(title)
                    .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(.white.opacity(0.9))
                Text(engineBadge)
                    .font(.system(size: 6.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 3.5)
                    .padding(.vertical, 1)
                    .background(colorA.opacity(0.18))
                    .foregroundColor(colorA.opacity(0.95))
                    .cornerRadius(3)
                Spacer(minLength: 2)
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
            }

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let fill = max(0, min(w, w * CGFloat(value.wrappedValue)))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.black.opacity(0.68))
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
            .frame(height: 19)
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
                .padding(.vertical, 4.5)
                .background(isSelected ? Color.cyan.opacity(0.32) : Color.white.opacity(0.06))
                .foregroundColor(isSelected ? .white : .gray)
                .cornerRadius(5)
        }
    }
}
