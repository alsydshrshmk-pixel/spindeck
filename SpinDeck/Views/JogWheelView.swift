import SwiftUI

struct JogWheelView: View {
    @ObservedObject var deck: DeckController
    @State private var lastDragAngle: Double?

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            ZStack {
                // Outer metallic ring
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(white: 0.22), Color(white: 0.08)],
                            center: .center,
                            startRadius: size * 0.35,
                            endRadius: size * 0.5
                        )
                    )
                    .overlay(
                        Circle()
                            .stroke(deck.isPlaying ? deck.id.accentColor.opacity(0.85) : Color.white.opacity(0.15), lineWidth: 2.5)
                    )

                // Vinyl grooves
                ForEach([0.44, 0.39, 0.34, 0.29], id: \.self) { ratio in
                    Circle()
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                        .frame(width: size * ratio * 2, height: size * ratio * 2)
                }

                // Rotating platter marker
                ZStack {
                    // Tonearm / cue indicator line
                    Capsule()
                        .fill(deck.id.accentColor)
                        .frame(width: 4, height: size * 0.22)
                        .offset(y: -size * 0.28)

                    // Center label
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [deck.id.accentColor.opacity(0.9), deck.id.accentColor.opacity(0.45)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: size * 0.36, height: size * 0.36)
                        .overlay(
                            Circle().stroke(Color.black.opacity(0.6), lineWidth: 2)
                        )
                }
                .rotationEffect(.degrees(deck.rotationAngle))

                // Center spindle & BPM readout
                VStack(spacing: 1) {
                    Text("DECK \(deck.id.rawValue)")
                        .font(.system(size: max(9, size * 0.07), weight: .bold, design: .monospaced))
                        .foregroundColor(.black.opacity(0.85))
                    Text(String(format: "%.1f", deck.effectiveBPM))
                        .font(.system(size: max(10, size * 0.09), weight: .heavy, design: .monospaced))
                        .foregroundColor(.black)
                }
            }
            .frame(width: size, height: size)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        deck.isScratching = true
                        let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                        let dx = value.location.x - center.x
                        let dy = value.location.y - center.y
                        let angle = atan2(dy, dx) * 180.0 / .pi

                        if let prev = lastDragAngle {
                            var delta = angle - prev
                            if delta > 180 { delta -= 360 }
                            if delta < -180 { delta += 360 }
                            deck.rotationAngle = (deck.rotationAngle + delta).truncatingRemainder(dividingBy: 360)
                            deck.nudgeJog(deltaSeconds: delta / 220.0)
                        }
                        lastDragAngle = angle
                    }
                    .onEnded { _ in
                        lastDragAngle = nil
                        deck.isScratching = false
                    }
            )
        }
        .aspectRatio(1, contentMode: .fit)
    }
}
