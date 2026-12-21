import SwiftUI

/// Full-width draggable touch fader bar for Reverb (0–70% default cap) and Echo (0–75%).
struct FXIntensityBar: View {
    let title: String
    let icon: String
    let accentStart: Color
    let accentEnd: Color
    @Binding var value: Float
    var maxValue: Float = 1.0
    let isActive: Bool
    let badgeText: String?
    let subtitleText: String?
    let onSetValue: (Float) -> Void
    var presetMenu: AnyView? = nil

    private var displayedLevel: Float {
        isActive ? min(maxValue, max(0.0, value)) : 0.0
    }

    private var normalizedProgress: CGFloat {
        guard maxValue > 0 else { return 0 }
        return CGFloat(min(1.0, max(0.0, displayedLevel / maxValue)))
    }

    private var percentage: Int {
        Int((displayedLevel * 100.0).rounded())
    }

    private var feelLabel: String {
        if percentage == 0 { return "OFF" }
        let ratio = maxValue > 0 ? displayedLevel / maxValue : 0
        switch ratio {
        case ..<0.30: return "LIGHT"
        case ..<0.62: return "MED"
        case ..<0.86: return "HEAVY"
        default: return "FULL"
        }
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Label(title, systemImage: icon)
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundColor(displayedLevel > 0.005 ? accentEnd : .gray)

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

                if let subtitleText {
                    Text(subtitleText)
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                }

                Spacer()

                Text(feelLabel)
                    .font(.system(size: 8.5, weight: .black, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(displayedLevel > 0.005 ? accentStart.opacity(0.32) : Color.white.opacity(0.06))
                    .foregroundColor(displayedLevel > 0.005 ? .white : .gray)
                    .cornerRadius(4)

                Text("\(percentage)%")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .frame(width: 34, alignment: .trailing)
            }

            // Full-width draggable bar mapped across 0% ... maxValue
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let fillWidth = max(0, min(width, width * normalizedProgress))

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.black.opacity(0.70))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(
                                    displayedLevel > 0.005 ? accentStart.opacity(0.75) : Color.white.opacity(0.14),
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
                        .shadow(color: displayedLevel > 0.005 ? accentStart.opacity(0.45) : .clear, radius: 6)

                    // Tick marks at 25%, 50%, 75% of the usable range
                    ForEach([0.25, 0.50, 0.75], id: \.self) { mark in
                        Rectangle()
                            .fill(Color.white.opacity(0.22))
                            .frame(width: 1, height: 12)
                            .position(x: width * CGFloat(mark), y: geo.size.height / 2)
                    }

                    // Thumb handle
                    if displayedLevel > 0.008 {
                        Capsule()
                            .fill(Color.white)
                            .frame(width: 5, height: geo.size.height - 8)
                            .shadow(color: .black.opacity(0.65), radius: 2)
                            .position(x: min(max(4, fillWidth), width - 4), y: geo.size.height / 2)
                    } else {
                        Text("Slide to blend \(title.lowercased()) (0%–\(Int((maxValue * 100).rounded()))% post-fader)")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.36))
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            let norm = Float(min(max(0, gesture.location.x / width), 1))
                            let scaled = norm * maxValue
                            onSetValue(norm < 0.025 ? 0.0 : scaled)
                        }
                )
            }
            .frame(height: 30)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.04))
        .cornerRadius(10)
    }
}
