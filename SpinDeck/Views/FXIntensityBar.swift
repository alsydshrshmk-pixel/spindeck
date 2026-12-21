import SwiftUI

/// Always-visible touch fader bar to control Reverb intensity from 0% (OFF) to 100% (MAX / Heavy),
/// with an inline preset menu (Room, Plate, Chamber, Hall, Cathedral, Arena).
struct FXIntensityBar: View {
    let title: String
    let icon: String
    let accentStart: Color
    let accentEnd: Color
    @Binding var value: Float
    let isActive: Bool
    let badgeText: String?
    let onSetValue: (Float) -> Void
    var presetMenu: AnyView? = nil

    private var displayedLevel: Float {
        isActive ? min(1.0, max(0.0, value)) : 0.0
    }

    private var percentage: Int {
        Int((displayedLevel * 100.0).rounded())
    }

    private var feelLabel: String {
        switch percentage {
        case 0: return "OFF"
        case 1...33: return "LIGHT"
        case 34...66: return "MED"
        case 67...90: return "HEAVY"
        default: return "MAX"
        }
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Label(title, systemImage: icon)
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundColor(displayedLevel > 0.01 ? accentEnd : .gray)

                if let presetMenu {
                    presetMenu
                } else if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.09))
                        .foregroundColor(.white.opacity(0.85))
                        .cornerRadius(4)
                }

                Spacer()

                Text(feelLabel)
                    .font(.system(size: 9, weight: .black, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(displayedLevel > 0.01 ? accentStart.opacity(0.32) : Color.white.opacity(0.06))
                    .foregroundColor(displayedLevel > 0.01 ? .white : .gray)
                    .cornerRadius(4)

                Text("\(percentage)%")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .frame(width: 34, alignment: .trailing)
            }

            // Draggable horizontal bar
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let fillWidth = max(0, min(width, width * CGFloat(displayedLevel)))

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.black.opacity(0.65))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(
                                    displayedLevel > 0.01 ? accentStart.opacity(0.75) : Color.white.opacity(0.14),
                                    lineWidth: 1
                                )
                        )

                    // Gradient level fill
                    RoundedRectangle(cornerRadius: 8)
                        .fill(
                            LinearGradient(
                                colors: [accentStart, accentEnd],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: fillWidth)

                    // Tick marks at 25%, 50%, 75%
                    ForEach([0.25, 0.50, 0.75], id: \.self) { mark in
                        Rectangle()
                            .fill(Color.white.opacity(0.22))
                            .frame(width: 1, height: 12)
                            .position(x: width * CGFloat(mark), y: geo.size.height / 2)
                    }

                    // Thumb line indicator
                    if displayedLevel > 0.02 {
                        Capsule()
                            .fill(Color.white)
                            .frame(width: 4, height: geo.size.height - 8)
                            .shadow(color: .black.opacity(0.6), radius: 2)
                            .position(x: min(max(4, fillWidth), width - 4), y: geo.size.height / 2)
                    } else {
                        Text("Slide to apply \(title.lowercased())")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.35))
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            let ratio = Float(min(max(0, gesture.location.x / width), 1))
                            onSetValue(ratio < 0.03 ? 0.0 : ratio)
                        }
                )
            }
            .frame(height: 30)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.04))
        .cornerRadius(9)
    }
}
