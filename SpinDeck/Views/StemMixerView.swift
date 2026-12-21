import SwiftUI
import UIKit

/// Polished djay Neural Mix panel with selectable dual CoreML AI models:
/// - Voc FT (best vocal isolation)
/// - Inst HQ 3 (best instrumental / karaoke music isolation)
/// plus optional HQ Denoise (shift-trick) toggle, clean progress bar, and instant Live DSP fallback.
struct StemMixerView: View {
    @ObservedObject var deck: DeckController

    private var statusText: String {
        if deck.isSeparatingStems {
            return "\(deck.selectedStemModel.shortName.uppercased()) \(Int((deck.stemSeparationProgress * 100).rounded()))%"
        } else if deck.isAIStemsReady, let active = deck.activeAIModel {
            return "\(active.shortName.uppercased()) READY"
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
            // Tier 1: Title, Status Pill, HQ Denoise Toggle
            HStack(spacing: 6) {
                Label("AI NEURAL MIX", systemImage: "waveform.and.mic")
                    .font(.system(size: 9.5, weight: .black, design: .monospaced))
                    .foregroundColor(.white.opacity(0.92))

                Text(statusText)
                    .font(.system(size: 7.5, weight: .black, design: .monospaced))
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(statusColor.opacity(0.20))
                    .foregroundColor(statusColor)
                    .cornerRadius(4)

                Spacer()

                // Compact HQ Denoise (Shift-Trick) toggle chip
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    deck.useStemDenoise.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: deck.useStemDenoise ? "sparkles" : "bolt.fill")
                            .font(.system(size: 8))
                        Text(deck.useStemDenoise ? "HQ ON" : "FAST")
                            .font(.system(size: 7.5, weight: .black, design: .monospaced))
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3)
                    .background(deck.useStemDenoise ? Color.purple.opacity(0.45) : Color.white.opacity(0.08))
                    .foregroundColor(deck.useStemDenoise ? .white : .gray)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(deck.useStemDenoise ? Color.purple.opacity(0.85) : Color.white.opacity(0.10), lineWidth: 0.8)
                    )
                    .cornerRadius(5)
                }
                .disabled(deck.isSeparatingStems)
            }

            // Tier 2: Dual AI Model Picker (Voc FT vs Inst HQ 3) + Action Button
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(StemModelOption.allCases) { option in
                        let isSelected = deck.selectedStemModel == option
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            deck.selectedStemModel = option
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: option.iconName)
                                    .font(.system(size: 9))
                                VStack(alignment: .leading, spacing: 0.5) {
                                    Text(option.shortName)
                                        .font(.system(size: 9.5, weight: .black, design: .monospaced))
                                    Text(option.badgeText)
                                        .font(.system(size: 7, weight: .semibold))
                                        .opacity(0.75)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .padding(.horizontal, 6)
                            .background(
                                isSelected
                                    ? LinearGradient(
                                        colors: option == .vocFT
                                            ? [Color.pink.opacity(0.42), Color.purple.opacity(0.42)]
                                            : [Color.cyan.opacity(0.40), Color.blue.opacity(0.40)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                    : LinearGradient(
                                        colors: [Color.white.opacity(0.05), Color.white.opacity(0.05)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                            )
                            .foregroundColor(isSelected ? .white : .gray)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(
                                        isSelected
                                            ? (option == .vocFT ? Color.pink.opacity(0.7) : Color.cyan.opacity(0.7))
                                            : Color.white.opacity(0.08),
                                        lineWidth: 1
                                    )
                            )
                            .cornerRadius(7)
                        }
                        .disabled(deck.isSeparatingStems)
                    }
                }

                // AI Split Action Button
                if deck.isSeparatingStems {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.cyan.opacity(0.16))
                            .frame(width: 68, height: 32)
                        ProgressView()
                            .scaleEffect(0.7)
                            .tint(.cyan)
                    }
                } else {
                    let alreadyReady = deck.isAIStemsReady && deck.activeAIModel == deck.selectedStemModel
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        deck.runAISeparation()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: alreadyReady ? "checkmark.circle.fill" : "wand.and.stars")
                                .font(.system(size: 10))
                            Text(alreadyReady ? "READY" : "SPLIT")
                                .font(.system(size: 9.5, weight: .black, design: .monospaced))
                        }
                        .frame(width: 68, height: 32)
                        .background(
                            alreadyReady
                                ? LinearGradient(colors: [Color.green.opacity(0.65), Color.teal.opacity(0.65)], startPoint: .leading, endPoint: .trailing)
                                : LinearGradient(colors: [Color.cyan, Color.purple], startPoint: .leading, endPoint: .trailing)
                        )
                        .foregroundColor(.white)
                        .cornerRadius(8)
                        .shadow(color: alreadyReady ? .green.opacity(0.25) : .purple.opacity(0.35), radius: 4)
                    }
                    .disabled(!deck.hasPlayableAudio || deck.isLoading || alreadyReady)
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

            // Tier 3: Dual Vocals & Music Fader Bars + Quick Chips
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

    private func stemBar(title: String, icon: String, value: Binding<Float>, colorA: Color, colorB: Color) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 8.5))
                    .foregroundColor(value.wrappedValue > 0.02 ? colorA : .gray)
                Text(title)
                    .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(.white.opacity(0.88))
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
