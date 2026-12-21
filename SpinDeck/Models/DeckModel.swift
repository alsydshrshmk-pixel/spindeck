import AVFoundation
import Foundation
import SwiftUI

enum DeckID: String, CaseIterable, Identifiable {
    case a = "A"
    case b = "B"

    var id: String { rawValue }

    var accentColor: Color {
        switch self {
        case .a: return Color(red: 0.0, green: 0.84, blue: 1.0) // Electric Cyan
        case .b: return Color(red: 1.0, green: 0.30, blue: 0.45) // Coral Magenta
        }
    }

    var secondaryColor: Color {
        switch self {
        case .a: return Color(red: 0.12, green: 0.45, blue: 1.0)
        case .b: return Color(red: 0.85, green: 0.18, blue: 0.72)
        }
    }
}

enum StemModelOption: String, CaseIterable, Identifiable, Sendable {
    case vocFT = "UVR-MDX-NET-Voc_FT"
    case instHQ = "UVR-MDX-NET-Inst_HQ_3"

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .vocFT: return "Voc FT"
        case .instHQ: return "Inst HQ 3"
        }
    }

    var badgeText: String {
        switch self {
        case .vocFT: return "Best Vocals"
        case .instHQ: return "Best Music"
        }
    }

    var iconName: String {
        switch self {
        case .vocFT: return "mic.fill"
        case .instHQ: return "guitars.fill"
        }
    }

    /// Both Voc FT and Inst HQ 3 use n_fft = 6144, hop = 1024, dim_f = 3072, dim_t = 256.
    var nFFT: Int { 6144 }
    var dimF: Int { 3072 }
    var hop: Int { 1024 }
    var dimT: Int { 256 }

    /// CRITICAL: Inst HQ 3 predicts the INSTRUMENTAL stem (vocals = mix - output),
    /// whereas Voc FT predicts the VOCAL stem (instrumental = mix - output).
    var outputsInstrumental: Bool {
        switch self {
        case .vocFT: return false
        case .instHQ: return true
        }
    }
}

enum ReverbPresetOption: String, CaseIterable, Identifiable {
    case hall = "Hall"
    case cathedral = "Cathedral"
    case plate = "Plate"
    case chamber = "Chamber"
    case arena = "Arena"
    case room = "Room"

    var id: String { rawValue }

    var avPreset: AVAudioUnitReverbPreset {
        switch self {
        case .hall: return .largeHall2
        case .cathedral: return .cathedral
        case .plate: return .plate
        case .chamber: return .largeChamber
        case .arena: return .largeRoom2
        case .room: return .mediumRoom
        }
    }

    var iconName: String {
        switch self {
        case .hall: return "music.note.house.fill"
        case .cathedral: return "sparkles"
        case .plate: return "rectangle.fill"
        case .chamber: return "cube.transparent"
        case .arena: return "waveform.path.ecg"
        case .room: return "square.split.bottomrightquarter"
        }
    }

    /// Long, smooth low/mid tail duration (seconds) modeled after djay Hall/Cathedral spaces.
    var decayTimeAt0Hz: Float {
        switch self {
        case .hall: return 3.2
        case .cathedral: return 4.8
        case .plate: return 2.4
        case .chamber: return 2.1
        case .arena: return 3.8
        case .room: return 1.0
        }
    }

    /// Shorter high-frequency tail prevents metallic fizz and keeps vocals clean.
    var decayTimeAtNyquist: Float {
        switch self {
        case .hall: return 1.55
        case .cathedral: return 2.10
        case .plate: return 1.60
        case .chamber: return 1.20
        case .arena: return 1.70
        case .room: return 0.65
        }
    }

    /// Subtle pre-delay lets kick drums and dry transients punch cleanly in front of the reverb tail.
    var preDelaySeconds: Float {
        switch self {
        case .hall: return 0.028
        case .cathedral: return 0.036
        case .plate: return 0.015
        case .chamber: return 0.020
        case .arena: return 0.042
        case .room: return 0.010
        }
    }

    /// Wet-path-only high-pass cut (Hz) to eliminate low-end mud.
    var defaultLowCutHz: Float {
        switch self {
        case .cathedral, .chamber: return 260
        default: return 250
        }
    }

    /// Wet-path-only low-pass cut (Hz) in the 7–9 kHz sweet spot for silky warm tails.
    var defaultHighCutHz: Float {
        switch self {
        case .hall: return 7800
        case .cathedral: return 7200
        case .plate: return 8800
        case .chamber: return 7600
        case .arena: return 7400
        case .room: return 8500
        }
    }

    /// High-frequency damping inside the reverb feedback loop (higher = warmer, less metallic).
    var damping: Float {
        switch self {
        case .hall: return 0.36
        case .cathedral: return 0.30
        case .plate: return 0.25
        case .chamber: return 0.42
        case .arena: return 0.38
        case .room: return 0.45
        }
    }

    /// Trim gain (dB) on the 100%-wet reverb tank so parallel return balances naturally.
    var tankGainDB: Float {
        switch self {
        case .hall: return 0.0
        case .cathedral: return -0.5
        case .plate: return 0.5
        case .chamber: return 0.0
        case .arena: return 0.0
        case .room: return 1.0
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
    var artworkPath: String? = nil
    var sourceFileKey: String? = nil
}
