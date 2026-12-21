import AudioToolbox
import AVFoundation
import Combine
import CoreMedia
import Foundation

struct DecodedTrackResult: Sendable {
    let localFileURL: URL
    let duration: TimeInterval
    let totalFrames: AVAudioFramePosition
    let sampleRate: Double
    let bpm: Double
    let waveform: [Float]
}

@MainActor
final class DeckController: ObservableObject, Identifiable {
    let id: DeckID

    /// Default max wet send keeps the mix punchy and avoids drowning the dry signal (65–75% sweet spot).
    static let maxReverbWet: Float = 0.70
    static let maxEchoWet: Float = 0.75

    // Playback & Track State
    @Published var track: TrackInfo?
    @Published var isPlaying: Bool = false
    @Published var isLoading: Bool = false
    @Published var loadError: String?
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var rotationAngle: Double = 0
    @Published var isScratching: Bool = false
    @Published var levelMeter: Float = 0.0

    // Tempo & Sync
    @Published var playbackRate: Float = 1.0 { // 0.80 ... 1.20
        didSet {
            updateRate()
            updateEchoDelayTime()
        }
    }
    @Published var isKeyLockEnabled: Bool = true {
        didSet { updateRate() }
    }

    // Channel Strip & EQ (-12 dB ... +12 dB)
    @Published var channelVolume: Float = 0.85 {
        didSet { onVolumeNeedsUpdate?() }
    }
    @Published var eqLow: Float = 0.0 {
        didSet { updateEQBands() }
    }
    @Published var eqMid: Float = 0.0 {
        didSet { updateEQBands() }
    }
    @Published var eqHigh: Float = 0.0 {
        didSet { updateEQBands() }
    }
    @Published var isLowKill: Bool = false {
        didSet { updateEQBands() }
    }
    @Published var isMidKill: Bool = false {
        didSet { updateEQBands() }
    }
    @Published var isHighKill: Bool = false {
        didSet { updateEQBands() }
    }

    // Filter (-1.0 LPF ... 0.0 Off ... +1.0 HPF) on the main dry+send signal
    @Published var filterValue: Float = 0.0 {
        didSet { updateFilter() }
    }

    // Echo / Delay FX (Post-fader parallel send, BPM-synced, 0.0 ... 0.75)
    @Published var isEchoActive: Bool = false {
        didSet { updateEchoMix() }
    }
    @Published var echoWetDry: Float = 0.0 {
        didSet {
            let clamped = min(Self.maxEchoWet, max(0.0, echoWetDry))
            if clamped != echoWetDry {
                echoWetDry = clamped
                return
            }
            if echoWetDry > 0.01 && !isEchoActive {
                isEchoActive = true
            } else if echoWetDry <= 0.005 && isEchoActive {
                isEchoActive = false
            }
            updateEchoMix()
        }
    }
    @Published var echoFeedback: Float = 0.44 {
        didSet { delayUnit.feedback = min(85.0, max(0.0, echoFeedback * 88.0)) }
    }
    @Published var echoDivision: EchoBeatDivision = .dotted {
        didSet { updateEchoDelayTime() }
    }

    // Reverb FX (Post-fader parallel send with isolated wet-path HPF/LPF, 0.0 ... 0.70)
    @Published var isReverbActive: Bool = false {
        didSet { updateReverbMix() }
    }
    @Published var reverbWetDry: Float = 0.0 {
        didSet {
            let clamped = min(Self.maxReverbWet, max(0.0, reverbWetDry))
            if clamped != reverbWetDry {
                reverbWetDry = clamped
                return
            }
            if reverbWetDry > 0.008 && !isReverbActive {
                isReverbActive = true
            } else if reverbWetDry <= 0.004 && isReverbActive {
                isReverbActive = false
            }
            updateReverbMix()
        }
    }
    @Published var reverbPreset: ReverbPresetOption = .hall {
        didSet {
            reverbLowCutHz = reverbPreset.defaultLowCutHz
            reverbHighCutHz = reverbPreset.defaultHighCutHz
            applyReverbPresetTuning()
            updateReverbFilterBands()
            updateReverbMix()
        }
    }
    /// Wet-path-only high-pass / low-cut (~250 Hz default) — does NOT touch the dry track.
    @Published var reverbLowCutHz: Float = 250 {
        didSet { updateReverbFilterBands() }
    }
    /// Wet-path-only low-pass / high-cut (~7.8 kHz default, 7–9 kHz sweet spot) — does NOT touch the dry track.
    @Published var reverbHighCutHz: Float = 7800 {
        didSet { updateReverbFilterBands() }
    }

    // One-tap Transition Wash state
    @Published var isWashActive: Bool = false

    // Hot Cues (4 slots, stored in seconds)
    @Published var hotCues: [TimeInterval?] = [nil, nil, nil, nil]

    // Loop (in beats: 2, 4, 8)
    @Published var isLoopActive: Bool = false
    @Published var loopBeats: Double = 4
    private var loopStartFrame: AVAudioFramePosition = 0
    private var loopEndFrame: AVAudioFramePosition = 0

    // Audio Graph (True Post-Fader Parallel Send/Return):
    // Dry Path:    playerNode -> timePitchNode -> eqUnit -> channelFaderMixer -> mainMixer
    // Echo Send:   channelFaderMixer -> echoSendMixer   -> delayUnit (100% wet) -> mainMixer
    // Reverb Send: channelFaderMixer -> reverbSendMixer -> reverbFilterEQ (HPF/LPF) -> reverbUnit (100% wet) -> mainMixer
    let playerNode = AVAudioPlayerNode()
    let timePitchNode = AVAudioUnitTimePitch()
    let eqUnit = AVAudioUnitEQ(numberOfBands: 4) // 0: Low, 1: Mid, 2: High, 3: Sweeping Filter
    let channelFaderMixer = AVAudioMixerNode()

    let echoSendMixer = AVAudioMixerNode()
    let delayUnit = AVAudioUnitDelay()

    let reverbSendMixer = AVAudioMixerNode()
    let reverbFilterEQ = AVAudioUnitEQ(numberOfBands: 2) // 0: Wet HPF (~250Hz), 1: Wet LPF (~7-9kHz)
    let reverbUnit = AVAudioUnitReverb()

    var onVolumeNeedsUpdate: (() -> Void)?
    var onBeforePlay: (() -> Void)?

    private var playbackFile: AVAudioFile?
    private var cachedFileURL: URL?
    private var pcmBuffer: AVAudioPCMBuffer?
    private var sampleRate: Double = 44100
    private var totalFrames: AVAudioFramePosition = 0
    private var startFrameOffset: AVAudioFramePosition = 0
    private var scheduleGeneration: Int = 0
    private var loadGeneration: Int = 0

    init(id: DeckID) {
        self.id = id
        configureAudioUnits()
    }

    private func configureAudioUnits() {
        // Band 0: Low Shelf (100 Hz)
        let low = eqUnit.bands[0]
        low.filterType = .lowShelf
        low.frequency = 100
        low.gain = 0
        low.bypass = false

        // Band 1: Mid Parametric (1000 Hz)
        let mid = eqUnit.bands[1]
        mid.filterType = .parametric
        mid.frequency = 1000
        mid.bandwidth = 1.2
        mid.gain = 0
        mid.bypass = false

        // Band 2: High Shelf (6500 Hz)
        let high = eqUnit.bands[2]
        high.filterType = .highShelf
        high.frequency = 6500
        high.gain = 0
        high.bypass = false

        // Band 3: Sweeping Filter (LPF/HPF) on deck channel
        let filter = eqUnit.bands[3]
        filter.filterType = .lowPass
        filter.frequency = 20000
        filter.bandwidth = 0.75
        filter.bypass = true

        // Echo / Delay (100% wet on parallel post-fader return bus)
        delayUnit.delayTime = 0.36
        delayUnit.feedback = 39
        delayUnit.lowPassCutoff = 5500
        delayUnit.wetDryMix = 100
        echoSendMixer.outputVolume = 0

        // Wet-path-only Reverb Bandpass Filter (keeps dry track completely untouched)
        let revHPF = reverbFilterEQ.bands[0]
        revHPF.filterType = .highPass
        revHPF.frequency = reverbLowCutHz
        revHPF.bandwidth = 0.85
        revHPF.bypass = false

        let revLPF = reverbFilterEQ.bands[1]
        revLPF.filterType = .lowPass
        revLPF.frequency = reverbHighCutHz
        revLPF.bandwidth = 0.85
        revLPF.bypass = false

        // Reverb (100% wet on parallel post-fader return bus; send gain controls exact blend & smooth tail spillover)
        applyReverbPresetTuning()
        reverbSendMixer.outputVolume = 0

        playerNode.volume = 1.0
    }

    func attach(
        to engine: AVAudioEngine,
        mainMixer: AVAudioMixerNode,
        dryBus: AVAudioNodeBus,
        echoBus: AVAudioNodeBus,
        reverbBus: AVAudioNodeBus
    ) {
        engine.attach(playerNode)
        engine.attach(timePitchNode)
        engine.attach(eqUnit)
        engine.attach(channelFaderMixer)

        engine.attach(echoSendMixer)
        engine.attach(delayUnit)

        engine.attach(reverbSendMixer)
        engine.attach(reverbFilterEQ)
        engine.attach(reverbUnit)

        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)

        // Pre-fader channel strip (Time/Pitch + 3-Band EQ + Sweeping Filter -> Channel Fader)
        engine.connect(playerNode, to: timePitchNode, format: format)
        engine.connect(timePitchNode, to: eqUnit, format: format)
        engine.connect(eqUnit, to: channelFaderMixer, format: format)

        // Post-fader parallel fan-out: Dry goes untouched straight to mainMixer;
        // Echo and Reverb tap POST-EQ / POST-GAIN / POST-CROSSFADER so tails float naturally.
        let dryPoint = AVAudioConnectionPoint(node: mainMixer, bus: dryBus)
        let echoSendPoint = AVAudioConnectionPoint(node: echoSendMixer, bus: 0)
        let reverbSendPoint = AVAudioConnectionPoint(node: reverbSendMixer, bus: 0)
        engine.connect(channelFaderMixer, to: [dryPoint, echoSendPoint, reverbSendPoint], fromBus: 0, format: format)

        // Echo wet return chain -> mainMixer
        engine.connect(echoSendMixer, to: delayUnit, format: format)
        engine.connect(delayUnit, to: mainMixer, fromBus: 0, toBus: echoBus, format: format)

        // Reverb wet return chain (HPF ~250Hz + LPF ~7-9kHz ONLY on reverb) -> mainMixer
        engine.connect(reverbSendMixer, to: reverbFilterEQ, format: format)
        engine.connect(reverbFilterEQ, to: reverbUnit, format: format)
        engine.connect(reverbUnit, to: mainMixer, fromBus: 0, toBus: reverbBus, format: format)

        // Re-apply AudioUnit Reverb2 parameters once attached to the live engine graph
        applyReverbPresetTuning()
        updateReverbFilterBands()
        updateReverbMix()
        updateEchoMix()
    }

    var effectiveBPM: Double {
        (track?.bpm ?? 120.0) * Double(playbackRate)
    }

    var hasActiveFX: Bool {
        isReverbActive || isEchoActive || isWashActive || abs(filterValue) >= 0.03
            || isLowKill || isMidKill || isHighKill
            || abs(eqLow) > 0.2 || abs(eqMid) > 0.2 || abs(eqHigh) > 0.2
    }

    var reverbIntensityLabel: String {
        let pct = Int(((isReverbActive ? reverbWetDry : 0) * 100).rounded())
        switch pct {
        case 0: return "OFF"
        case 1...20: return "LIGHT"
        case 21...42: return "MED"
        case 43...60: return "HEAVY"
        default: return "FULL"
        }
    }

    func setReverbLevel(_ value: Float) {
        let clamped = min(Self.maxReverbWet, max(0.0, value))
        reverbWetDry = clamped
        if clamped > 0.008 {
            if !isReverbActive { isReverbActive = true }
        } else {
            isReverbActive = false
            isWashActive = false
        }
        updateReverbMix()
    }

    func setEchoLevel(_ value: Float) {
        let clamped = min(Self.maxEchoWet, max(0.0, value))
        echoWetDry = clamped
        if clamped > 0.01 {
            if !isEchoActive { isEchoActive = true }
        } else {
            isEchoActive = false
        }
        updateEchoMix()
    }

    // MARK: - FX Quick Actions (djay style)

    func toggleReverbPad() {
        if isReverbActive {
            isReverbActive = false
        } else {
            if reverbWetDry < 0.05 {
                reverbWetDry = 0.38 // Balanced djay Hall sweet spot
            }
            isReverbActive = true
        }
    }

    func toggleEchoPad() {
        if isEchoActive {
            isEchoActive = false
        } else {
            if echoWetDry < 0.05 {
                echoWetDry = 0.35
            }
            isEchoActive = true
        }
    }

    func toggleWashFX() {
        if isWashActive {
            isWashActive = false
            isReverbActive = false
            isEchoActive = false
            filterValue = 0.0
        } else {
            isWashActive = true
            reverbPreset = .cathedral
            reverbWetDry = 0.65
            isReverbActive = true
            echoDivision = .dotted
            echoFeedback = 0.58
            echoWetDry = 0.45
            isEchoActive = true
            filterValue = 0.28 // Gentle high-pass for smooth transition out
        }
    }

    func resetAllFX() {
        isWashActive = false
        isReverbActive = false
        reverbWetDry = 0.0
        isEchoActive = false
        echoWetDry = 0.0
        echoFeedback = 0.44
        filterValue = 0.0
        reverbLowCutHz = reverbPreset.defaultLowCutHz
        reverbHighCutHz = reverbPreset.defaultHighCutHz
        eqLow = 0.0
        eqMid = 0.0
        eqHigh = 0.0
        isLowKill = false
        isMidKill = false
        isHighKill = false
    }

    // MARK: - Loading Audio (Streaming, Multi-Format, Memory-Safe)

    func loadFile(url: URL) async throws {
        loadGeneration += 1
        let thisGen = loadGeneration

        isLoading = true
        loadError = nil
        defer {
            if self.loadGeneration == thisGen {
                self.isLoading = false
            }
        }

        // 1. Copy local/provider file into temp cache (skip copy for ipod-library:// URLs from Apple Music app)
        let isMusicLibraryURL = (url.scheme == "ipod-library")
        let sourceForDecode: URL
        if isMusicLibraryURL {
            sourceForDecode = url
        } else {
            let accessing = url.startAccessingSecurityScopedResource()
            do {
                sourceForDecode = try Self.copyToCache(url: url, deckID: id.rawValue)
                if accessing { url.stopAccessingSecurityScopedResource() }
            } catch {
                if accessing { url.stopAccessingSecurityScopedResource() }
                self.loadError = error.localizedDescription
                throw error
            }
        }

        // 2. Decode on a background task to a standard 44.1kHz stereo Float32 .caf for rock-solid DJ seeking & low RAM
        let deckRawID = id.rawValue
        let decoded: DecodedTrackResult
        do {
            decoded = try await Task.detached(priority: .userInitiated) {
                try await Self.decodeAudioToCAF(sourceURL: sourceForDecode, deckID: deckRawID)
            }.value
        } catch {
            if !isMusicLibraryURL {
                try? FileManager.default.removeItem(at: sourceForDecode)
            }
            self.loadError = error.localizedDescription
            throw error
        }

        if !isMusicLibraryURL {
            try? FileManager.default.removeItem(at: sourceForDecode)
        }

        // Ignore stale load if user picked another track while decoding
        guard self.loadGeneration == thisGen else {
            try? FileManager.default.removeItem(at: decoded.localFileURL)
            return
        }

        // 3. Open the decoded .caf file for streaming playback
        let avFile = try AVAudioFile(forReading: decoded.localFileURL)
        stop()

        if let oldCached = self.cachedFileURL, oldCached != decoded.localFileURL {
            try? FileManager.default.removeItem(at: oldCached)
        }

        self.pcmBuffer = nil
        self.playbackFile = avFile
        self.cachedFileURL = decoded.localFileURL
        self.sampleRate = decoded.sampleRate
        self.totalFrames = decoded.totalFrames
        self.duration = decoded.duration
        self.currentTime = 0
        self.startFrameOffset = 0
        self.hotCues = [nil, nil, nil, nil]
        self.isLoopActive = false
        self.playbackRate = 1.0

        let name = url.deletingPathExtension().lastPathComponent
        self.track = TrackInfo(
            title: name,
            artist: "Files Audio",
            duration: decoded.duration,
            bpm: decoded.bpm,
            waveform: decoded.waveform
        )
        updateEchoDelayTime()
    }

    func loadDemoTrack(_ preset: DemoTrackPreset) {
        loadGeneration += 1
        isLoading = false
        loadError = nil
        stop()

        let sr: Double = 44100
        let loopDuration: Double = 32.0 // 32 seconds seamless synthesized groove
        let frameCount = AVAudioFrameCount(sr * loopDuration)
        let format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return }
        buffer.frameLength = frameCount

        let bpm = preset.bpm
        let beatDuration = 60.0 / bpm
        let baseFreq = preset.baseFreq

        if let left = buffer.floatChannelData?[0], let right = buffer.floatChannelData?[1] {
            for i in 0..<Int(frameCount) {
                let t = Double(i) / sr
                let beatPos = (t.truncatingRemainder(dividingBy: beatDuration)) / beatDuration

                // Kick drum on every beat
                let kickEnv = exp(-beatPos * 14.0)
                let kickFreq = 45.0 + 110.0 * exp(-beatPos * 22.0)
                let kick = sin(2.0 * .pi * kickFreq * t) * kickEnv * 0.65

                // Offbeat hi-hat
                let hatPos = ((t + beatDuration * 0.5).truncatingRemainder(dividingBy: beatDuration)) / beatDuration
                let hatEnv = exp(-hatPos * 28.0)
                let noise = Double(((i * 1103515245 + 12345) & 0x7fffffff)) / Double(0x7fffffff) * 2.0 - 1.0
                let hat = noise * hatEnv * 0.14

                // Bassline groove (16th-note pulse)
                let step = Int(t / (beatDuration / 4.0)) % 8
                let noteMult: [Double] = [1.0, 1.0, 1.2, 1.0, 1.5, 1.33, 1.2, 1.0]
                let bassFreq = baseFreq * noteMult[step]
                let subPos = (t.truncatingRemainder(dividingBy: beatDuration / 4.0)) / (beatDuration / 4.0)
                let bassEnv = exp(-subPos * 3.5)
                let bass = (sin(2.0 * .pi * bassFreq * t) + 0.35 * sin(4.0 * .pi * bassFreq * t)) * bassEnv * 0.28

                // Pad shimmer
                let chord = sin(2.0 * .pi * baseFreq * 4.0 * t) * 0.06
                    + sin(2.0 * .pi * baseFreq * 5.0 * t) * 0.05

                let mixL = Float(max(-0.95, min(0.95, kick + hat + bass + chord)))
                let mixR = Float(max(-0.95, min(0.95, kick + hat * 0.9 + bass + chord * 1.1)))
                left[i] = mixL
                right[i] = mixR
            }
        }

        if let oldCached = self.cachedFileURL {
            try? FileManager.default.removeItem(at: oldCached)
            self.cachedFileURL = nil
        }

        self.playbackFile = nil
        self.pcmBuffer = buffer
        self.sampleRate = sr
        self.totalFrames = AVAudioFramePosition(frameCount)
        self.duration = loopDuration
        self.currentTime = 0
        self.startFrameOffset = 0
        self.hotCues = [0.0, beatDuration * 8, beatDuration * 16, beatDuration * 24]
        self.isLoopActive = false
        self.playbackRate = 1.0

        let waveform = extractWaveform(from: buffer, sampleCount: 160)
        self.track = TrackInfo(
            title: preset.title,
            artist: preset.artist,
            duration: loopDuration,
            bpm: preset.bpm,
            waveform: waveform
        )
        updateEchoDelayTime()
    }

    // MARK: - Transport

    var hasPlayableAudio: Bool {
        playbackFile != nil || pcmBuffer != nil
    }

    func togglePlay() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard hasPlayableAudio, totalFrames > 0 else { return }
        onBeforePlay?()
        if currentTime >= duration - 0.05 {
            currentTime = 0
            startFrameOffset = 0
        }
        scheduleFromCurrentOffset()
        playerNode.play()
        isPlaying = true
    }

    func pause() {
        guard isPlaying else { return }
        updateCurrentTimeFromNode()
        playerNode.pause()
        isPlaying = false
    }

    func stop() {
        scheduleGeneration += 1
        playerNode.stop()
        isPlaying = false
        currentTime = 0
        startFrameOffset = 0
    }

    func seek(to time: TimeInterval) {
        guard duration > 0 else { return }
        let clamped = max(0, min(time, max(0, duration - 0.02)))
        currentTime = clamped
        startFrameOffset = AVAudioFramePosition(clamped * sampleRate)
        if isPlaying {
            onBeforePlay?()
            scheduleFromCurrentOffset()
            playerNode.play()
        }
    }

    func cueReturn() {
        let target = hotCues[0] ?? 0
        pause()
        seek(to: target)
    }

    // MARK: - Hot Cues & Loops

    func triggerHotCue(index: Int) {
        guard index >= 0 && index < hotCues.count, hasPlayableAudio else { return }
        if let saved = hotCues[index] {
            seek(to: saved)
            if !isPlaying {
                play()
            }
        } else {
            hotCues[index] = currentTime
        }
    }

    func clearHotCue(index: Int) {
        guard index >= 0 && index < hotCues.count else { return }
        hotCues[index] = nil
    }

    func toggleLoop(beats: Double) {
        if isLoopActive && loopBeats == beats {
            isLoopActive = false
            return
        }
        loopBeats = beats
        guard hasPlayableAudio else { return }
        let bpm = max(40.0, track?.bpm ?? 120.0)
        let loopSeconds = (60.0 / bpm) * beats
        let start = currentTime
        let end = min(duration, start + loopSeconds)
        guard end - start > 0.05 else { return }

        loopStartFrame = AVAudioFramePosition(start * sampleRate)
        loopEndFrame = AVAudioFramePosition(end * sampleRate)
        isLoopActive = true
    }

    // MARK: - Scratch / Jog Wheel

    func nudgeJog(deltaSeconds: TimeInterval) {
        seek(to: currentTime + deltaSeconds)
    }

    // MARK: - Periodic Tick (called by DJEngine)

    func tick(deltaTime: TimeInterval) {
        guard isPlaying else {
            if levelMeter > 0.01 {
                levelMeter = max(0, levelMeter - Float(deltaTime * 3.5))
            }
            return
        }
        updateCurrentTimeFromNode()

        // Smooth visual VU level driven by precomputed waveform amplitude + subtle beat bounce
        if let waveform = track?.waveform, !waveform.isEmpty, duration > 0 {
            let ratio = max(0, min(0.999, currentTime / duration))
            let idx = Int(ratio * Double(waveform.count))
            let rawAmp = waveform[min(waveform.count - 1, idx)]
            let beatPhase = (currentTime * (effectiveBPM / 60.0)).truncatingRemainder(dividingBy: 1.0)
            let beatKick = Float(exp(-beatPhase * 5.0)) * 0.25
            let target = min(1.0, max(0.08, rawAmp * 0.85 + beatKick))
            if target > levelMeter {
                levelMeter = target
            } else {
                levelMeter = max(target, levelMeter - Float(deltaTime * 2.2))
            }
        }

        // Rotate vinyl platter (33.3 RPM scaled by playbackRate)
        let rpm = 33.33 * Double(playbackRate)
        let degreesPerSec = (rpm / 60.0) * 360.0
        if !isScratching {
            rotationAngle = (rotationAngle + degreesPerSec * deltaTime).truncatingRemainder(dividingBy: 360.0)
        }

        // Handle active loop wrap-around
        if isLoopActive {
            let loopStartSec = Double(loopStartFrame) / sampleRate
            let loopEndSec = Double(loopEndFrame) / sampleRate
            if currentTime >= loopEndSec {
                seek(to: loopStartSec)
            }
        } else if currentTime >= duration - 0.08 {
            pause()
            seek(to: 0)
        }
    }

    // MARK: - Audio Scheduling

    private func scheduleFromCurrentOffset() {
        scheduleGeneration += 1
        let gen = scheduleGeneration
        playerNode.stop()

        guard totalFrames > 0 else { return }
        let startFrame = max(0, min(startFrameOffset, totalFrames - 1))
        let remaining = totalFrames - startFrame
        guard remaining > 0 else { return }
        let remainingCount = AVAudioFrameCount(min(remaining, Int64(UInt32.max)))

        if let file = playbackFile {
            // Memory-safe streaming directly from decoded 44.1kHz stereo Float32 .caf file
            playerNode.scheduleSegment(
                file,
                startingFrame: startFrame,
                frameCount: remainingCount,
                at: nil
            ) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.scheduleGeneration == gen else { return }
                }
            }
        } else if let buffer = pcmBuffer {
            // Demo groove buffer
            guard let slice = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: remainingCount) else { return }
            slice.frameLength = remainingCount

            if let srcL = buffer.floatChannelData?[0],
               let srcR = buffer.floatChannelData?[1],
               let dstL = slice.floatChannelData?[0],
               let dstR = slice.floatChannelData?[1] {
                let offset = Int(startFrame)
                let count = Int(remainingCount)
                dstL.update(from: srcL.advanced(by: offset), count: count)
                dstR.update(from: srcR.advanced(by: offset), count: count)
            }

            playerNode.scheduleBuffer(slice, at: nil, options: []) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.scheduleGeneration == gen else { return }
                }
            }
        }
    }

    private func updateCurrentTimeFromNode() {
        guard let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime) else {
            return
        }
        let playedFrames = max(0, AVAudioFramePosition(playerTime.sampleTime))
        let currentFrame = startFrameOffset + playedFrames
        currentTime = min(duration, max(0, Double(currentFrame) / sampleRate))
    }

    // MARK: - DSP Parameter Updates

    private func updateRate() {
        timePitchNode.rate = playbackRate
        timePitchNode.pitch = isKeyLockEnabled ? 0 : (1200.0 * log2(playbackRate))
    }

    private func updateEQBands() {
        eqUnit.bands[0].gain = isLowKill ? -24.0 : eqLow
        eqUnit.bands[1].gain = isMidKill ? -24.0 : eqMid
        eqUnit.bands[2].gain = isHighKill ? -24.0 : eqHigh
    }

    private func updateFilter() {
        let band = eqUnit.bands[3]
        if abs(filterValue) < 0.03 {
            band.bypass = true
        } else if filterValue < 0 {
            // Low-pass sweep from 18kHz down to 220Hz
            band.bypass = false
            band.filterType = .lowPass
            let normalized = Double(1.0 + filterValue) // 0.0 .. 1.0
            band.frequency = Float(220.0 * pow(82.0, normalized))
        } else {
            // High-pass sweep from 40Hz up to 5.5kHz
            band.bypass = false
            band.filterType = .highPass
            let normalized = Double(filterValue)
            band.frequency = Float(40.0 * pow(137.0, normalized))
        }
    }

    private func updateEchoMix() {
        // Post-fader parallel send: setting send volume to 0 lets existing echo repeats fade naturally!
        guard isEchoActive, echoWetDry > 0.005 else {
            echoSendMixer.outputVolume = 0.0
            return
        }
        let normalized = min(1.0, max(0.0, echoWetDry / Self.maxEchoWet))
        let curvedGain = pow(normalized, 1.25) * Self.maxEchoWet
        echoSendMixer.outputVolume = curvedGain
    }

    private func updateEchoDelayTime() {
        let bpm = max(60.0, effectiveBPM)
        let beatSec = 60.0 / bpm
        let delaySec = beatSec * echoDivision.beats
        delayUnit.delayTime = min(2.0, max(0.05, delaySec))
    }

    private func updateReverbMix() {
        // Post-fader parallel send: lowering send gain keeps the existing Hall/Cathedral tail ringing smoothly.
        // Perceptual exponent gives extra fine resolution for subtle light reverb (1–25%).
        guard isReverbActive, reverbWetDry > 0.004 else {
            reverbSendMixer.outputVolume = 0.0
            return
        }
        let normalized = min(1.0, max(0.0, reverbWetDry / Self.maxReverbWet))
        let curvedGain = pow(normalized, 1.30) * Self.maxReverbWet
        reverbSendMixer.outputVolume = curvedGain
    }

    private func updateReverbFilterBands() {
        let lowCut = min(800.0, max(120.0, reverbLowCutHz))
        let highCut = min(14000.0, max(3500.0, reverbHighCutHz))
        reverbFilterEQ.bands[0].frequency = lowCut
        reverbFilterEQ.bands[1].frequency = highCut
    }

    private func applyReverbPresetTuning() {
        // Load Apple factory base room geometry first, then refine into a djay-style lush smooth tail.
        reverbUnit.loadFactoryPreset(reverbPreset.avPreset)
        reverbUnit.wetDryMix = 100.0 // Parallel wet return bus is 100% wet

        let au = reverbUnit.audioUnit
        let setParam: (AudioUnitParameterID, AudioUnitParameterValue) -> Void = { paramID, value in
            _ = AudioUnitSetParameter(au, paramID, kAudioUnitScope_Global, 0, value, 0)
        }
        setParam(kReverb2Param_DryWetMix, 100.0)
        setParam(kReverb2Param_Gain, reverbPreset.tankGainDB)
        setParam(kReverb2Param_MinDelayTime, reverbPreset.preDelaySeconds)
        setParam(kReverb2Param_DecayTimeAt0Hz, reverbPreset.decayTimeAt0Hz)
        setParam(kReverb2Param_DecayTimeAtNyquist, reverbPreset.decayTimeAtNyquist)
        setParam(kReverb2Param_RandomizeReflections, 900.0) // Smooth dense reflections (1–1000 scale)
    }

    private func extractWaveform(from buffer: AVAudioPCMBuffer, sampleCount: Int) -> [Float] {
        guard let data = buffer.floatChannelData?[0] else { return Array(repeating: 0.2, count: sampleCount) }
        let total = Int(buffer.frameLength)
        guard total > 0, sampleCount > 0 else { return [] }
        let chunkSize = max(1, total / sampleCount)
        var peaks: [Float] = []
        peaks.reserveCapacity(sampleCount)

        for i in 0..<sampleCount {
            let start = i * chunkSize
            let end = min(total, start + chunkSize)
            var peak: Float = 0
            var idx = start
            while idx < end {
                let v = abs(data[idx])
                if v > peak { peak = v }
                idx += 8
            }
            peaks.append(min(1.0, max(0.06, peak)))
        }
        return peaks
    }

    // MARK: - Background File Copy & Multi-Format Decoder

    nonisolated private static func cacheDirectory() throws -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("SpinDeckImports", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    nonisolated private static func copyToCache(url: URL, deckID: String) throws -> URL {
        let dir = try cacheDirectory()
        let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
        let destURL = dir.appendingPathComponent("src_\(deckID)_\(UUID().uuidString).\(ext)")
        let fm = FileManager.default

        if fm.fileExists(atPath: destURL.path) {
            try? fm.removeItem(at: destURL)
        }

        // Fast path: files already copied into sandbox (e.g. via asCopy: true or Documents/Tracks/)
        if fm.isReadableFile(atPath: url.path) {
            if (try? fm.copyItem(at: url, to: destURL)) != nil {
                return destURL
            }
        }

        // Coordinated read for external/cloud providers
        var coordinationError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
            do {
                if fm.fileExists(atPath: destURL.path) {
                    try fm.removeItem(at: destURL)
                }
                try fm.copyItem(at: readableURL, to: destURL)
            } catch {
                copyError = error
            }
        }

        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
        return destURL
    }

    nonisolated private static func decodeAudioToCAF(sourceURL: URL, deckID: String) async throws -> DecodedTrackResult {
        let dir = try cacheDirectory()
        let outURL = dir.appendingPathComponent("deck_\(deckID)_\(UUID().uuidString).caf")

        // Try AVAssetReader first (supports MP3, M4A, AAC, WAV, AIFF, FLAC, ALAC, MP4, MOV, ipod-library)
        do {
            return try await decodeWithAssetReader(sourceURL: sourceURL, outURL: outURL)
        } catch let readerError {
            try? FileManager.default.removeItem(at: outURL)
            if sourceURL.scheme == "ipod-library" {
                throw readerError
            }
            // Fallback to chunked AVAudioFile + AVAudioConverter
            do {
                return try decodeWithAudioFileFallback(sourceURL: sourceURL, outURL: outURL)
            } catch let fallbackError {
                try? FileManager.default.removeItem(at: outURL)
                throw NSError(
                    domain: "SpinDeck",
                    code: -30,
                    userInfo: [NSLocalizedDescriptionKey: "Could not play this file. Make sure it is a valid audio file (MP3, M4A, WAV, FLAC). Detail: \(readerError.localizedDescription) / \(fallbackError.localizedDescription)"]
                )
            }
        }
    }

    nonisolated private static func decodeWithAssetReader(sourceURL: URL, outURL: URL) async throws -> DecodedTrackResult {
        let asset = AVURLAsset(url: sourceURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = audioTracks.first else {
            throw NSError(
                domain: "SpinDeck",
                code: -10,
                userInfo: [NSLocalizedDescriptionKey: "No audio track found in selected file."]
            )
        }

        let targetSR: Double = 44100.0
        let reader = try AVAssetReader(asset: asset)
        let readerSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetSR,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: readerSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw NSError(
                domain: "SpinDeck",
                code: -11,
                userInfo: [NSLocalizedDescriptionKey: "Cannot read audio format of selected file."]
            )
        }
        reader.add(output)

        let outFileSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetSR,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let outFile = try AVAudioFile(
            forWriting: outURL,
            settings: outFileSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let writeFormat = outFile.processingFormat

        guard reader.startReading() else {
            throw reader.error ?? NSError(
                domain: "SpinDeck",
                code: -12,
                userInfo: [NSLocalizedDescriptionKey: "Could not start decoding audio file (DRM or unsupported format)."]
            )
        }

        var totalFramesWritten: AVAudioFramePosition = 0
        var chunkPeaks: [Float] = []
        chunkPeaks.reserveCapacity(4000)

        var writeError: Error?
        while let sampleBuffer = output.copyNextSampleBuffer() {
            autoreleasepool {
                var blockBuffer: CMBlockBuffer?
                var audioBufferList = AudioBufferList()
                let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                    sampleBuffer,
                    bufferListSizeNeededOut: nil,
                    bufferListOut: &audioBufferList,
                    bufferListSize: MemoryLayout<AudioBufferList>.size,
                    blockBufferAllocator: nil,
                    blockBufferMemoryAllocator: nil,
                    flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                    blockBufferOut: &blockBuffer
                )
                guard status == noErr,
                      audioBufferList.mNumberBuffers >= 1,
                      let dataPtr = audioBufferList.mBuffers.mData else {
                    return
                }

                let byteCount = Int(audioBufferList.mBuffers.mDataByteSize)
                let floatCount = byteCount / MemoryLayout<Float>.size
                let frameCount = floatCount / 2
                guard frameCount > 0 else { return }

                let srcFloats = dataPtr.assumingMemoryBound(to: Float.self)
                guard let pcmBuf = AVAudioPCMBuffer(pcmFormat: writeFormat, frameCapacity: AVAudioFrameCount(frameCount)) else {
                    return
                }
                pcmBuf.frameLength = AVAudioFrameCount(frameCount)

                if let dstL = pcmBuf.floatChannelData?[0], let dstR = pcmBuf.floatChannelData?[1] {
                    var peak: Float = 0
                    for i in 0..<frameCount {
                        let l = srcFloats[i * 2]
                        let r = srcFloats[i * 2 + 1]
                        dstL[i] = l
                        dstR[i] = r
                        let a = abs(l)
                        if a > peak { peak = a }
                    }
                    chunkPeaks.append(peak)
                }

                do {
                    try outFile.write(from: pcmBuf)
                    totalFramesWritten += AVAudioFramePosition(frameCount)
                } catch {
                    writeError = error
                }
            }
            if let writeError {
                reader.cancelReading()
                throw writeError
            }
        }

        if reader.status == .failed {
            throw reader.error ?? NSError(
                domain: "SpinDeck",
                code: -13,
                userInfo: [NSLocalizedDescriptionKey: "Decoding failed for selected audio file."]
            )
        }

        guard totalFramesWritten > 0 else {
            throw NSError(
                domain: "SpinDeck",
                code: -14,
                userInfo: [NSLocalizedDescriptionKey: "Selected audio file contains no playable audio."]
            )
        }

        let duration = Double(totalFramesWritten) / targetSR
        let waveform = downsamplePeaks(chunkPeaks, to: 160)
        let bpm = estimateBPM(from: chunkPeaks, duration: duration)

        return DecodedTrackResult(
            localFileURL: outURL,
            duration: duration,
            totalFrames: totalFramesWritten,
            sampleRate: targetSR,
            bpm: bpm,
            waveform: waveform
        )
    }

    nonisolated private static func decodeWithAudioFileFallback(sourceURL: URL, outURL: URL) throws -> DecodedTrackResult {
        let inFile = try AVAudioFile(forReading: sourceURL)
        let targetSR: Double = 44100.0
        guard let targetFormat = AVAudioFormat(standardFormatWithSampleRate: targetSR, channels: 2) else {
            throw NSError(domain: "SpinDeck", code: -20, userInfo: [NSLocalizedDescriptionKey: "Unsupported audio format."])
        }

        let outFileSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetSR,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let outFile = try AVAudioFile(
            forWriting: outURL,
            settings: outFileSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        let chunkSize: AVAudioFrameCount = 32768
        let converter = AVAudioConverter(from: inFile.processingFormat, to: targetFormat)
        let ratio = targetSR / max(1.0, inFile.processingFormat.sampleRate)
        let outCapacity = AVAudioFrameCount(Double(chunkSize) * ratio) + 1024

        var totalFramesWritten: AVAudioFramePosition = 0
        var chunkPeaks: [Float] = []

        while true {
            guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFile.processingFormat, frameCapacity: chunkSize) else { break }
            do {
                try inFile.read(into: inBuf, frameCount: chunkSize)
            } catch {
                break
            }
            if inBuf.frameLength == 0 { break }

            let bufferToWrite: AVAudioPCMBuffer
            if let converter, inFile.processingFormat != targetFormat {
                guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else { break }
                var convError: NSError?
                var didSupply = false
                converter.convert(to: outBuf, error: &convError) { _, outStatus in
                    if didSupply {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    didSupply = true
                    outStatus.pointee = .haveData
                    return inBuf
                }
                if convError != nil || outBuf.frameLength == 0 { continue }
                bufferToWrite = outBuf
            } else {
                bufferToWrite = inBuf
            }

            if let ch0 = bufferToWrite.floatChannelData?[0] {
                var peak: Float = 0
                let count = Int(bufferToWrite.frameLength)
                var i = 0
                while i < count {
                    let v = abs(ch0[i])
                    if v > peak { peak = v }
                    i += 16
                }
                chunkPeaks.append(peak)
            }

            try outFile.write(from: bufferToWrite)
            totalFramesWritten += AVAudioFramePosition(bufferToWrite.frameLength)
        }

        guard totalFramesWritten > 0 else {
            throw NSError(
                domain: "SpinDeck",
                code: -21,
                userInfo: [NSLocalizedDescriptionKey: "Could not decode this audio file. Try MP3, M4A, or WAV."]
            )
        }

        let duration = Double(totalFramesWritten) / targetSR
        let waveform = downsamplePeaks(chunkPeaks, to: 160)
        let bpm = estimateBPM(from: chunkPeaks, duration: duration)

        return DecodedTrackResult(
            localFileURL: outURL,
            duration: duration,
            totalFrames: totalFramesWritten,
            sampleRate: targetSR,
            bpm: bpm,
            waveform: waveform
        )
    }

    nonisolated private static func downsamplePeaks(_ raw: [Float], to count: Int) -> [Float] {
        guard !raw.isEmpty, count > 0 else { return Array(repeating: 0.2, count: max(1, count)) }
        var result: [Float] = []
        result.reserveCapacity(count)
        let bucket = Double(raw.count) / Double(count)
        for i in 0..<count {
            let start = Int(Double(i) * bucket)
            let end = min(raw.count, max(start + 1, Int(Double(i + 1) * bucket)))
            var peak: Float = 0
            for j in start..<end {
                if raw[j] > peak { peak = raw[j] }
            }
            result.append(min(1.0, max(0.06, peak)))
        }
        return result
    }

    nonisolated private static func estimateBPM(from peaks: [Float], duration: TimeInterval) -> Double {
        guard peaks.count > 64, duration > 10.0 else { return 124.0 }
        let framesPerSec = Double(peaks.count) / duration
        // Compute simple positive energy flux
        var flux = [Float](repeating: 0, count: peaks.count)
        for i in 1..<peaks.count {
            let d = peaks[i] - peaks[i - 1]
            flux[i] = d > 0 ? d : 0
        }

        let minLag = max(1, Int(framesPerSec * 60.0 / 160.0)) // 160 BPM
        let maxLag = min(flux.count / 2, Int(framesPerSec * 60.0 / 80.0)) // 80 BPM
        guard minLag < maxLag else { return 124.0 }

        var bestLag = minLag
        var bestScore: Float = 0
        let sampleLimit = min(flux.count, 1500)

        for lag in minLag...maxLag {
            var sum: Float = 0
            let upper = sampleLimit - lag
            guard upper > 0 else { continue }
            for i in 0..<upper {
                sum += flux[i] * flux[i + lag]
            }
            if sum > bestScore {
                bestScore = sum
                bestLag = lag
            }
        }

        let rawBPM = (60.0 * framesPerSec) / Double(bestLag)
        if rawBPM.isFinite && rawBPM >= 75 && rawBPM <= 165 {
            return round(rawBPM)
        }
        return 124.0
    }
}
