import SwiftUI

struct JogWheelView: View {
    @ObservedObject var deck: DeckController
    @State private var lastDragAngle: Double?

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let pulse = CGFloat(deck.isPlaying ? deck.levelMeter : 0)

            ZStack {
                // Soft ambient neon halo when playing
                Circle()
                    .fill(deck.id.accentColor.opacity(deck.isPlaying ? (0.14 + Double(pulse) * 0.14) : 0.03))
                    .frame(width: size * 1.04, height: size * 1.04)
                    .blur(radius: 10)

                // Outer metallic bezel
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(red: 0.16, green: 0.18, blue: 0.22), Color(red: 0.04, green: 0.05, blue: 0.08)],
                            center: .center,
                            startRadius: size * 0.36,
                            endRadius: size * 0.50
                        )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: deck.isPlaying
                                        ? [deck.id.accentColor, deck.id.secondaryColor]
                                        : [Color.white.opacity(0.22), Color.white.opacity(0.06)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: deck.isPlaying ? 2.5 : 1.5
                            )
                    )

                // Strobe dots around platter rim
                ForEach(0..<24, id: \.self) { i in
                    Circle()
                        .fill(deck.isPlaying ? deck.id.accentColor.opacity(0.45) : Color.white.opacity(0.14))
                        .frame(width: 2.5, height: 2.5)
                        .offset(y: -size * 0.455)
                        .rotationEffect(.degrees(Double(i) * 15.0 + deck.rotationAngle * 0.5))
                }

                // Vinyl disc surface
                Circle()
                    .fill(
                        AngularGradient(
                            colors: [
                                Color(white: 0.07),
                                Color(white: 0.15),
                                Color(white: 0.06),
                                Color(white: 0.14),
                                Color(white: 0.07)
                            ],
                            center: .center
                        )
                    )
                    .frame(width: size * 0.85, height: size * 0.85)
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )

                // Fine concentric vinyl grooves
                ForEach([0.39, 0.355, 0.32, 0.285, 0.25], id: \.self) { ratio in
                    Circle()
                        .stroke(Color.white.opacity(0.065), lineWidth: 0.8)
                        .frame(width: size * ratio * 2, height: size * ratio * 2)
                }

                // Rotating position marker needle
                ZStack {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.white, deck.id.accentColor],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 4, height: size * 0.19)
                        .shadow(color: deck.id.accentColor.opacity(0.85), radius: 4)
                        .offset(y: -size * 0.29)

                    // Inner accent ring on label
                    Circle()
                        .stroke(
                            AngularGradient(
                                colors: [deck.id.accentColor, deck.id.secondaryColor, Color.clear, deck.id.accentColor],
                                center: .center
                            ),
                            lineWidth: 2.5
                        )
                        .frame(width: size * 0.41, height: size * 0.41)
                }
                .rotationEffect(.degrees(deck.rotationAngle))

                // Center OLED readout hub
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(red: 0.09, green: 0.11, blue: 0.16), Color(red: 0.02, green: 0.03, blue: 0.06)],
                            center: .center,
                            startRadius: 2,
                            endRadius: size * 0.20
                        )
                    )
                    .frame(width: size * 0.38, height: size * 0.38)
                    .overlay(
                        Circle()
                            .stroke(deck.id.accentColor.opacity(0.55), lineWidth: 1.5)
                    )

                VStack(spacing: 1) {
                    Text(deck.isScratching ? "SCRATCH" : "DECK \(deck.id.rawValue)")
                        .font(.system(size: max(8, size * 0.058), weight: .heavy, design: .monospaced))
                        .foregroundColor(deck.isScratching ? .yellow : deck.id.accentColor)
                    Text(String(format: "%.1f", deck.effectiveBPM))
                        .font(.system(size: max(11, size * 0.10), weight: .black, design: .monospaced))
                        .foregroundColor(.white)
                    Text("BPM")
                        .font(.system(size: max(6, size * 0.045), weight: .bold, design: .monospaced))
                        .foregroundColor(.gray)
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
