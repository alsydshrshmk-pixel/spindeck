import AVFoundation
import Combine
import Foundation

@MainActor
final class DJEngine: ObservableObject {
    let deckA = DeckController(id: .a)
    let deckB = DeckController(id: .b)

    /// Crossfader: -1.0 (Full Deck A) ... 0.0 (Center) ... +1.0 (Full Deck B)
    @Published var crossfader: Float = 0.0 {
        didSet { updateMixVolumes() }
    }

    @Published var masterVolume: Float = 0.9 {
        didSet { mainMixer.outputVolume = masterVolume }
    }

    @Published var audioErrorMessage: String?

    private let engine = AVAudioEngine()
    private let mainMixer = AVAudioMixerNode()
    private var displayTimer: Timer?
    private var lastTickDate = Date()

    init() {
        setupAudioSession()
        setupEngineGraph()
        wireDeckCallbacks()

        // Load two distinct built-in grooves so user can mix immediately
        deckA.loadDemoTrack(.houseGroove)
        deckB.loadDemoTrack(.technoPulse)

        startTimer()
    }

    private func setupAudioSession() {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            audioErrorMessage = "Audio session error: \(error.localizedDescription)"
        }
        #endif
    }

    private func setupEngineGraph() {
        engine.attach(mainMixer)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)
        engine.connect(mainMixer, to: engine.outputNode, format: format)

        deckA.attach(to: engine, mainMixer: mainMixer)
        deckB.attach(to: engine, mainMixer: mainMixer)

        mainMixer.outputVolume = masterVolume
        updateMixVolumes()

        do {
            try engine.start()
        } catch {
            audioErrorMessage = "Failed to start audio engine: \(error.localizedDescription)"
        }
    }

    private func wireDeckCallbacks() {
        deckA.onVolumeNeedsUpdate = { [weak self] in self?.updateMixVolumes() }
        deckB.onVolumeNeedsUpdate = { [weak self] in self?.updateMixVolumes() }
    }

    private func updateMixVolumes() {
        // Equal-power crossfade curve
        let x = (crossfader + 1.0) * 0.5 // 0.0 (A) ... 1.0 (B)
        let gainA = cos(x * .pi * 0.5)
        let gainB = sin(x * .pi * 0.5)

        deckA.outputMixer.outputVolume = deckA.channelVolume * gainA
        deckB.outputMixer.outputVolume = deckB.channelVolume * gainB
    }

    func syncDeck(_ source: DeckID, to target: DeckID) {
        let src = source == .a ? deckA : deckB
        let dst = target == .a ? deckA : deckB
        let targetBPM = dst.effectiveBPM
        let baseBPM = src.track?.bpm ?? 120.0
        guard baseBPM > 0 else { return }
        let newRate = Float(targetBPM / baseBPM)
        src.playbackRate = min(1.25, max(0.75, newRate))
    }

    private func startTimer() {
        lastTickDate = Date()
        displayTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = Date()
                let dt = now.timeIntervalSince(self.lastTickDate)
                self.lastTickDate = now
                self.deckA.tick(deltaTime: dt)
                self.deckB.tick(deltaTime: dt)
            }
        }
    }
}
