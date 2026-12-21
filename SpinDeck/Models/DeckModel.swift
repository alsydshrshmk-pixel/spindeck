import Foundation
import SwiftUI

enum DeckID: String, CaseIterable, Identifiable {
    case a = "A"
    case b = "B"

    var id: String { rawValue }

    var accentColor: Color {
        switch self {
        case .a: return Color(red: 0.0, green: 0.82, blue: 1.0) // Cyan
        case .b: return Color(red: 1.0, green: 0.32, blue: 0.45) // Coral/Magenta
        }
    }
}

enum DemoTrackPreset: String, CaseIterable, Identifiable {
    case houseGroove = "House Groove (124 BPM)"
    case technoPulse = "Techno Pulse (130 BPM)"
    case chillBass = "Chill Bassline (100 BPM)"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .houseGroove: return "Midnight House Groove"
        case .technoPulse: return "Neon Techno Pulse"
        case .chillBass: return "Sunset Bassline"
        }
    }

    var artist: String { "SpinDeck Built-in" }

    var bpm: Double {
        switch self {
        case .houseGroove: return 124
        case .technoPulse: return 130
        case .chillBass: return 100
        }
    }

    var baseFreq: Double {
        switch self {
        case .houseGroove: return 55.0   // A1
        case .technoPulse: return 65.41  // C2
        case .chillBass: return 49.0     // G1
        }
    }
}

struct TrackInfo {
    var title: String
    var artist: String
    var duration: TimeInterval
    var bpm: Double
    var waveform: [Float]
}
