import AVFoundation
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

enum ReverbPresetOption: String, CaseIterable, Identifiable {
    case room = "Room"
    case plate = "Plate"
    case chamber = "Chamber"
    case hall = "Hall"
    case cathedral = "Cathedral"
    case arena = "Arena"

    var id: String { rawValue }

    var avPreset: AVAudioUnitReverbPreset {
        switch self {
        case .room: return .mediumRoom
        case .plate: return .plate
        case .chamber: return .largeChamber
        case .hall: return .largeHall2
        case .cathedral: return .cathedral
        case .arena: return .largeRoom2
        }
    }

    var iconName: String {
        switch self {
        case .room: return "square.split.bottomrightquarter"
        case .plate: return "rectangle.fill"
        case .chamber: return "cube.transparent"
        case .hall: return "music.note.house.fill"
        case .cathedral: return "sparkles"
        case .arena: return "waveform.path.ecg"
        }
    }
}

enum EchoBeatDivision: String, CaseIterable, Identifiable {
    case quarter = "1/4"
    case half = "1/2"
    case dotted = "3/4"
    case one = "1B"

    var id: String { rawValue }

    var beats: Double {
        switch self {
        case .quarter: return 0.25
        case .half: return 0.5
        case .dotted: return 0.75
        case .one: return 1.0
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
