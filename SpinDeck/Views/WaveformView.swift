import SwiftUI

struct WaveformView: View {
    @ObservedObject var deck: DeckController

    var body: some View {
        GeometryReader { geo in
            let samples = deck.track?.waveform ?? Array(repeating: Float(0.25), count: 80)
            let progress = deck.duration > 0 ? deck.currentTime / deck.duration : 0
            let width = max(1, geo.size.width)
            let height = geo.size.height

            ZStack(alignment: .leading) {
                // Dark recessed display well
                RoundedRectangle(cornerRadius: 10)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.04, green: 0.05, blue: 0.08), Color(red: 0.02, green: 0.02, blue: 0.04)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.white.opacity(0.09), lineWidth: 1)
                    )

                // Center zero-crossing reference line
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)

                // Active loop region highlight
                if deck.isLoopActive, deck.duration > 0 {
                    let bpm = max(40.0, deck.track?.bpm ?? 120.0)
                    let loopSec = (60.0 / bpm) * deck.loopBeats
                    let loopW = max(10, CGFloat(min(1.0, loopSec / deck.duration)) * width)
                    let startX = max(0, min(width - loopW, CGFloat(progress) * width))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.green.opacity(0.20))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.green.opacity(0.65), lineWidth: 1)
                        )
                        .frame(width: loopW, height: height - 4)
                        .offset(x: startX)
                }

                // Dual-sided mirrored DJ waveform bars
                HStack(alignment: .center, spacing: 1.5) {
                    ForEach(Array(samples.enumerated()), id: \.offset) { index, amp in
                        let barProgress = Double(index) / Double(max(1, samples.count))
                        let isPlayed = barProgress <= progress
                        Capsule()
                            .fill(
                                isPlayed
                                    ? LinearGradient(
                                        colors: [deck.id.accentColor, deck.id.secondaryColor],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                    : LinearGradient(
                                        colors: [Color.white.opacity(0.38), Color.white.opacity(0.18)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                            )
                            .frame(height: max(4, CGFloat(amp) * (height - 12)))
                    }
                }
                .padding(.horizontal, 6)

                // Hot cue pins with numbers
                ForEach(0..<deck.hotCues.count, id: \.self) { idx in
                    if let cueTime = deck.hotCues[idx], deck.duration > 0 {
                        let x = min(max(7, CGFloat(cueTime / deck.duration) * width), width - 7)
                        ZStack(alignment: .top) {
                            Rectangle()
                                .fill(Color.yellow.opacity(0.9))
                                .frame(width: 1.5, height: height - 4)
                            Text("\(idx + 1)")
                                .font(.system(size: 7, weight: .black, design: .monospaced))
                                .foregroundColor(.black)
                                .frame(width: 11, height: 11)
                                .background(Color.yellow)
                                .cornerRadius(2.5)
                        }
                        .frame(height: height - 2)
                        .position(x: x, y: height / 2)
                    }
                }

                // Glowing Playhead Needle
                let playheadX = min(max(3, CGFloat(progress) * width), width - 3)
                ZStack {
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2.5, height: height)
                        .shadow(color: deck.id.accentColor.opacity(0.9), radius: 5)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 7, height: 7)
                        .offset(y: -height / 2 + 3.5)
                }
                .position(x: playheadX, y: height / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard deck.duration > 0 else { return }
                        let ratio = min(max(0, value.location.x / width), 1)
                        deck.seek(to: Double(ratio) * deck.duration)
                    }
            )
        }
        .frame(height: 58)
    }
}
