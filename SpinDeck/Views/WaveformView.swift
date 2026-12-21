import SwiftUI

struct WaveformView: View {
    @ObservedObject var deck: DeckController

    var body: some View {
        GeometryReader { geo in
            let samples = deck.track?.waveform ?? Array(repeating: Float(0.25), count: 80)
            let progress = deck.duration > 0 ? deck.currentTime / deck.duration : 0

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.black.opacity(0.55))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.white.opacity(0.1), lineWidth: 1)
                    )

                // Waveform bars
                HStack(alignment: .center, spacing: 1.5) {
                    ForEach(Array(samples.enumerated()), id: \.offset) { index, amp in
                        let barProgress = Double(index) / Double(max(1, samples.count))
                        let isPlayed = barProgress <= progress
                        RoundedRectangle(cornerRadius: 1)
                            .fill(isPlayed ? deck.id.accentColor : Color.white.opacity(0.32))
                            .frame(height: max(3, CGFloat(amp) * (geo.size.height - 10)))
                    }
                }
                .padding(.horizontal, 6)

                // Hot cue markers
                ForEach(0..<deck.hotCues.count, id: \.self) { idx in
                    if let cueTime = deck.hotCues[idx], deck.duration > 0 {
                        let x = CGFloat(cueTime / deck.duration) * geo.size.width
                        Rectangle()
                            .fill(Color.yellow)
                            .frame(width: 2, height: geo.size.height - 4)
                            .position(x: min(max(4, x), geo.size.width - 4), y: geo.size.height / 2)
                    }
                }

                // Playhead line
                let playheadX = CGFloat(progress) * geo.size.width
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: geo.size.height)
                    .position(x: min(max(2, playheadX), geo.size.width - 2), y: geo.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard deck.duration > 0 else { return }
                        let ratio = min(max(0, value.location.x / geo.size.width), 1)
                        deck.seek(to: Double(ratio) * deck.duration)
                    }
            )
        }
        .frame(height: 52)
    }
}
