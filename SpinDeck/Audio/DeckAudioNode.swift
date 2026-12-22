import AVFoundation
import Combine
import CoreMedia
import Foundation
import os

struct DecodedTrackResult: Sendable {
    let leftURL: URL
    let rightURL: URL
    let duration: TimeInterval
    let totalFrames: Int
    let sampleRate: Double
    let bpm: Double
    let waveform: [Float]
}

/// Lock-guarded render snapshot shared between the MainActor UI and the real-time AVAudioSourceNode render callback.
private final class DeckRenderCore: @unchecked Sendable {
    private var lock = os_unfair_lock_s()

    // Track buffers
    var mixTrack: RawStereoTrack?
    var vocalTrack: RawStereoTrack?
    var instTrack: RawStereoTrack?
    var hasAIStems: Bool = false

    // Transport
    var isPlaying: Bool = false
    var playhead: Double = 0.0
    var playbackRate: Double = 1.0
    var isLoopActive: Bool = false
    var loopStartFrame: Double = 0.0
    var loopEndFrame: Double = 0.0
    var lastFrameCount: Int = 0
    var didReachEnd: Bool = false

    // Mix & Stem Levels
    var channelGain: Float = 0.85 // channelVolume * crossfadeGain
    var vocalLevel: Float = 1.0
    var musicLevel: Float = 1.0

    // EQ & Filter
    var eqLowDB: Float = 0.0
    var eqMidDB: Float = 0.0
    var eqHighDB: Float = 0.0
    var filterValue: Float = 0.0
    var eqDirty: Bool = true

    // Post-Fader Reverb
    var reverbSendTarget: Float = 0.0
    var reverbRT60: Float = 3.2
    var reverbDamping: Float = 0.36
    var reverbPreDelaySec: Float = 0.028
    var reverbLowCutHz: Float = 250.0
    var reverbHighCutHz: Float = 7800.0
    var reverbGainDB: Float = 0.0
    var reverbDuckAmount: Float = 0.55

    // Post-Fader Echo
    var echoSendTarget: Float = 0.0
    var echoDelaySeconds: Float = 0.36
    var echoFeedback: Float = 0.44

    // On-Device AI Audio Quality Enhancer (Smart Mastering)
    var aiEnhanceEnabled: Bool = false
    var aiEnhanceAmount: Float = 0.80

    // Live audio-thread-computed RMS meter
    var outputPeak: Float = 0.0

    // DSP State (exclusively mutated inside render thread)
    private let sampleRate: Float
    private var lowEQ = BiquadFilter()
    private var midEQ = BiquadFilter()
    private var highEQ = BiquadFilter()
    private var sweepFilter = BiquadFilter()
    private var stemVocalHP = BiquadFilter()
    private var stemVocalLP = BiquadFilter()

    private let reverb: StereoHallReverb
    private let echo: StereoEchoDelay
    private let enhancer: StereoMasterEnhancer

    private var smoothedDryGain: Float = 0.0
    private var smoothedReverbSend: Float = 0.0
    private var smoothedEchoSend: Float = 0.0

    init(sampleRate: Double = 44100.0) {
        self.sampleRate = Float(sampleRate)
        self.reverb = StereoHallReverb(sampleRate: sampleRate)
        self.echo = StereoEchoDelay(sampleRate: sampleRate)
        self.enhancer = StereoMasterEnhancer(sampleRate: sampleRate)
        // Vocal presence bandpass for live Mid/Side preview before AI Split runs
        stemVocalHP.configureHighPass(cutoffHz: 220, sampleRate: self.sampleRate, q: 0.7071)
        stemVocalLP.configureLowPass(cutoffHz: 5200, sampleRate: self.sampleRate, q: 0.7071)
    }

    func withLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return body()
    }

    func resetFXTails() {
        withLock {
            reverb.reset()
            echo.reset()
            enhancer.reset()
            smoothedReverbSend = 0
            smoothedEchoSend = 0
        }
    }

    func render(frameCount: Int, audioBufferList: UnsafeMutablePointer<AudioBufferList>) {
        let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
        guard abl.count >= 1 else { return }
        let outL = abl[0].mData?.assumingMemoryBound(to: Float.self)
        let outR = abl.count >= 2 ? abl[1].mData?.assumingMemoryBound(to: Float.self) : outL

        // Snapshot parameters cleanly under microsecond unfair lock
        var playing = false
        var pos: Double = 0
        var rate: Double = 1.0
        var loopOn = false
        var loopStart: Double = 0
        var loopEnd: Double = 0
        var track: RawStereoTrack?
        var vTrack: RawStereoTrack?
        var iTrack: RawStereoTrack?
        var aiReady = false
        var chGain: Float = 0
        var vocLvl: Float = 1
        var musLvl: Float = 1
        var revTarget: Float = 0
        var revRT60: Float = 3.2
        var revDamp: Float = 0.36
        var revPD: Float = 0.028
        var revLC: Float = 250
        var revHC: Float = 7800
        var revGainDB: Float = 0
        var revDuck: Float = 0.55
        var echoTarget: Float = 0
        var echoDelay: Float = 0.36
        var echoFB: Float = 0.44
        var enhOn = false
        var enhAmt: Float = 0.80
        var needsEQ = false
        var lowDB: Float = 0, midDB: Float = 0, highDB: Float = 0, filtVal: Float = 0

        os_unfair_lock_lock(&lock)
        playing = isPlaying
        pos = playhead
        rate = playbackRate
        loopOn = isLoopActive
        loopStart = loopStartFrame
        loopEnd = loopEndFrame
        track = mixTrack
        vTrack = vocalTrack
        iTrack = instTrack
        aiReady = hasAIStems
        chGain = channelGain
        vocLvl = vocalLevel
        musLvl = musicLevel
        revTarget = reverbSendTarget
        revRT60 = reverbRT60
        revDamp = reverbDamping
        revPD = reverbPreDelaySec
        revLC = reverbLowCutHz
        revHC = reverbHighCutHz
        revGainDB = reverbGainDB
        revDuck = reverbDuckAmount
        echoTarget = echoSendTarget
        echoDelay = echoDelaySeconds
        echoFB = echoFeedback
        enhOn = aiEnhanceEnabled
        enhAmt = aiEnhanceAmount
        if eqDirty {
            needsEQ = true
            lowDB = eqLowDB
            midDB = eqMidDB
            highDB = eqHighDB
            filtVal = filterValue
            eqDirty = false
        }
        os_unfair_lock_unlock(&lock)

        if needsEQ {
            lowEQ.configureLowShelf(freqHz: 100, gainDB: lowDB, sampleRate: sampleRate)
            midEQ.configurePeaking(freqHz: 1000, gainDB: midDB, q: 1.0, sampleRate: sampleRate)
            highEQ.configureHighShelf(freqHz: 6500, gainDB: highDB, sampleRate: sampleRate)
            if abs(filtVal) < 0.03 {
                sweepFilter.setIdentity()
            } else if filtVal < 0 {
                let norm = Double(1.0 + filtVal)
                let fc = Float(200.0 * pow(90.0, norm))
                sweepFilter.configureLowPass(cutoffHz: fc, sampleRate: sampleRate, q: 0.85)
            } else {
                let norm = Double(filtVal)
                let fc = Float(40.0 * pow(140.0, norm))
                sweepFilter.configureHighPass(cutoffHz: fc, sampleRate: sampleRate, q: 0.85)
            }
        }

        reverb.updateParameters(
            rt60: revRT60,
            damping: revDamp,
            preDelaySec: revPD,
            lowCutHz: revLC,
            highCutHz: revHC,
            gainDB: revGainDB
        )

        let totalFrames = track?.frameCount ?? 0
        var reachedEnd = false
        var maxPeak: Float = 0.0
        let smoothCoeff: Float = 0.0045 // ~5ms click-free parameter smoothing

        for frame in 0..<frameCount {
            // 1. Read track / stem samples
            var rawL: Float = 0
            var rawR: Float = 0

            if playing, let t = track, totalFrames > 1 {
                if loopOn && loopEnd > loopStart + 64 && pos >= loopEnd {
                    pos = loopStart
                }

                if pos >= Double(totalFrames - 2) {
                    reachedEnd = true
                    playing = false
                } else {
                    if aiReady, let vt = vTrack, let it = iTrack {
                        if abs(vocLvl - musLvl) < 0.015 {
                            // Full balanced mix -> use pristine original track (zero dual-model phasing!)
                            let s = t.sampleInterpolated(at: pos)
                            rawL = s.0 * vocLvl
                            rawR = s.1 * vocLvl
                        } else {
                            // Hybrid Dual-AI stems: Voc_FT vocals + Inst_HQ_3 instrumental
                            let vs = vt.sampleInterpolated(at: pos)
                            let ms = it.sampleInterpolated(at: pos)
                            rawL = vs.0 * vocLvl + ms.0 * musLvl
                            rawR = vs.1 * vocLvl + ms.1 * musLvl
                        }
                    } else {
                        let s = t.sampleInterpolated(at: pos)
                        if abs(vocLvl - musLvl) > 0.015 {
                            // Live instant Mid/Side preview before AI Split runs
                            let mid = 0.5 * (s.0 + s.1)
                            let side = 0.5 * (s.0 - s.1)
                            let vh = stemVocalHP.process(left: mid, right: mid).0
                            let vocMid = stemVocalLP.process(left: vh, right: vh).0
                            let restMid = mid - vocMid
                            rawL = vocMid * vocLvl + (restMid + side) * musLvl
                            rawR = vocMid * vocLvl + (restMid - side) * musLvl
                        } else {
                            rawL = s.0 * vocLvl
                            rawR = s.1 * vocLvl
                        }
                    }
                    pos += rate
                }
            }

            // 2. Pre-fader channel strip: 3-Band EQ + Sweeping Channel Filter
            let e1 = lowEQ.process(left: rawL, right: rawR)
            let e2 = midEQ.process(left: e1.0, right: e1.1)
            let e3 = highEQ.process(left: e2.0, right: e2.1)
            let ch = sweepFilter.process(left: e3.0, right: e3.1)

            // 3. Post-fader gain (channelVolume * crossfaderGain)
            let targetDry = playing ? chGain : 0.0
            smoothedDryGain += (targetDry - smoothedDryGain) * smoothCoeff
            let postL = ch.0 * smoothedDryGain
            let postR = ch.1 * smoothedDryGain

            // 4. Smooth FX send levels (setting send to 0 lets tails ring out naturally!)
            smoothedReverbSend += (revTarget - smoothedReverbSend) * smoothCoeff
            smoothedEchoSend += (echoTarget - smoothedEchoSend) * smoothCoeff

            // 5. Modulated Post-Fader Reverb (Early Reflections + wet HPF/LPF + LFO Hall tank + soft ducking)
            let wetRev = reverb.process(
                sendLeft: postL * smoothedReverbSend,
                sendRight: postR * smoothedReverbSend,
                dryLeft: postL,
                dryRight: postR,
                duckAmount: revDuck
            )

            // 6. Parallel Post-Fader Warm BPM-Synced Stereo Echo
            let wetEcho = echo.process(
                sendLeft: postL * smoothedEchoSend,
                sendRight: postR * smoothedEchoSend,
                delaySeconds: echoDelay,
                feedback: echoFB
            )

            // 7. Sum clean DRY + WET Reverb + WET Echo
            let sumL = postL + wetRev.0 + wetEcho.0 * 0.85
            let sumR = postR + wetRev.1 + wetEcho.1 * 0.85

            // 8. Optional On-Device AI Audio Quality Enhancer (Smart Mastering DSP)
            let enhanced = enhancer.process(left: sumL, right: sumR, enabled: enhOn, amount: enhAmt)

            let finalL = softClip(enhanced.0)
            let finalR = softClip(enhanced.1)

            let p = max(abs(finalL), abs(finalR))
            if p > maxPeak { maxPeak = p }

            outL?[frame] = finalL
            if abl.count >= 2 {
                outR?[frame] = finalR
            }
        }

        os_unfair_lock_lock(&lock)
        if !reachedEnd {
            // Only overwrite if UI didn't seek mid-callback
            if isPlaying == true {
                playhead = pos
            }
        } else {
            didReachEnd = true
            isPlaying = false
            playhead = 0
        }
        outputPeak = maxPeak
        os_unfair_lock_unlock(&lock)
    }

    @inline(__always)
    private func softClip(_ x: Float) -> Float {
        if x > 0.85 {
            return 0.85 + 0.14 * tanh((x - 0.85) / 0.14)
        } else if x < -0.85 {
            return -0.85 + 0.14 * tanh((x + 0.85) / 0.14)
        }
        return x
    }
}

// MARK: - MainActor Deck Controller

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
    @Published var playbackRate: Float = 1.0 {
        didSet {
            renderCore.withLock { renderCore.playbackRate = Double(playbackRate) }
            updateEchoDelayTime()
        }
    }
    @Published var isKeyLockEnabled: Bool = false

    // AI / Live Stem Separation (Vocals vs Instrumental / Music)
    @Published var vocalLevel: Float = 1.0 {
        didSet { renderCore.withLock { renderCore.vocalLevel = vocalLevel } }
    }
    @Published var musicLevel: Float = 1.0 {
        didSet { renderCore.withLock { renderCore.musicLevel = musicLevel } }
    }
    @Published var isAIStemsReady: Bool = false
    @Published var selectedStemModel: StemModelOption = .vocFT {
        didSet { handleStemSelectionChanged() }
    }
    @Published var activeAIModel: StemModelOption?
    @Published var useStemDenoise: Bool = false {
        didSet { handleStemSelectionChanged() }
    }
    @Published var autoSplitEnabled: Bool = UserDefaults.standard.object(forKey: "spindeck.autoSplitEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoSplitEnabled, forKey: "spindeck.autoSplitEnabled")
            if autoSplitEnabled && hasPlayableAudio && !isLoading && !isAIStemsReady && !isSeparatingStems {
                runAISeparation()
            }
        }
    }
    @Published var isSeparatingStems: Bool = false
    @Published var stemSeparationProgress: Float = 0.0
    @Published var stemError: String?

    // Channel Strip & EQ (-12 dB ... +12 dB)
    @Published var channelVolume: Float = 0.85 {
        didSet { onVolumeNeedsUpdate?() }
    }
    @Published var eqLow: Float = 0.0 {
        didSet { syncEQToCore() }
    }
    @Published var eqMid: Float = 0.0 {
        didSet { syncEQToCore() }
    }
    @Published var eqHigh: Float = 0.0 {
        didSet { syncEQToCore() }
    }
    @Published var isLowKill: Bool = false {
        didSet { syncEQToCore() }
    }
    @Published var isMidKill: Bool = false {
        didSet { syncEQToCore() }
    }
    @Published var isHighKill: Bool = false {
        didSet { syncEQToCore() }
    }

    // Channel Sweeping Filter (-1.0 LPF ... 0.0 Off ... +1.0 HPF)
    @Published var filterValue: Float = 0.0 {
        didSet { syncEQToCore() }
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
        didSet { renderCore.withLock { renderCore.echoFeedback = min(0.84, max(0.0, echoFeedback)) } }
    }
    @Published var echoDivision: EchoBeatDivision = .dotted {
        didSet { updateEchoDelayTime() }
    }

    // Reverb FX (True Post-Fader Parallel Send, isolated wet HPF ~250Hz / LPF ~7-9kHz, soft ducking, 0.0 ... 0.70)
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
            syncReverbParamsToCore()
            updateReverbMix()
        }
    }
    @Published var reverbLowCutHz: Float = 250 {
        didSet { syncReverbParamsToCore() }
    }
    @Published var reverbHighCutHz: Float = 7800 {
        didSet { syncReverbParamsToCore() }
    }
    @Published var reverbDuckAmount: Float = 0.55 {
        didSet { syncReverbParamsToCore() }
    }

    @Published var isWashActive: Bool = false

    // On-device AI Audio Quality Enhancer (Smart Mastering DSP)
    @Published var isAIEnhanceEnabled: Bool = false {
        didSet {
            renderCore.withLock { renderCore.aiEnhanceEnabled = isAIEnhanceEnabled }
        }
    }
    @Published var aiEnhanceAmount: Float = 0.80 {
        didSet {
            let clamped = min(1.0, max(0.0, aiEnhanceAmount))
            if clamped != aiEnhanceAmount {
                aiEnhanceAmount = clamped
                return
            }
            renderCore.withLock { renderCore.aiEnhanceAmount = clamped }
        }
    }

    // Hot Cues (4 slots, in seconds)
    @Published var hotCues: [TimeInterval?] = [nil, nil, nil, nil]

    // Loop (in beats: 2, 4)
    @Published var isLoopActive: Bool = false
    @Published var loopBeats: Double = 4

    // Single rock-solid AVAudioSourceNode (zero AVAudioConnectionPoint fan-out bugs!)
    private let renderCore = DeckRenderCore(sampleRate: 44100.0)
    private(set) var sourceNode: AVAudioSourceNode!

    var onVolumeNeedsUpdate: (() -> Void)?
    var onBeforePlay: (() -> Void)?
    var onStateChanged: (() -> Void)?
    var onTrackEnded: (() -> Void)?

    private var currentMixTrack: RawStereoTrack?
    private var currentTrackCacheKey: String = ""
    private var cachedFilesToDelete: [URL] = []
    private var sampleRate: Double = 44100.0
    private var totalFrames: Int = 0
    private var loadGeneration: Int = 0
    private var separationTask: Task<Void, Never>?

    init(id: DeckID) {
        self.id = id
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100.0, channels: 2)!
        let core = self.renderCore
        self.sourceNode = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            core.render(frameCount: Int(frameCount), audioBufferList: audioBufferList)
            return noErr
        }
        syncEQToCore()
        syncReverbParamsToCore()
        updateEchoDelayTime()
    }

    func attach(to engine: AVAudioEngine, mainMixer: AVAudioMixerNode) {
        engine.attach(sourceNode)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100.0, channels: 2)
        engine.connect(sourceNode, to: mainMixer, format: format)
    }

    func setChannelGain(_ gain: Float) {
        renderCore.withLock {
            renderCore.channelGain = max(0.0, min(1.5, gain))
        }
    }

    var effectiveBPM: Double {
        (track?.bpm ?? 120.0) * Double(playbackRate)
    }

    var hasPlayableAudio: Bool {
        currentMixTrack != nil && totalFrames > 0
    }

    var hasActiveFX: Bool {
        isReverbActive || isEchoActive || isWashActive || abs(filterValue) >= 0.03
            || isLowKill || isMidKill || isHighKill
            || abs(eqLow) > 0.2 || abs(eqMid) > 0.2 || abs(eqHigh) > 0.2
    }

    // MARK: - Stem Controls (Vocal / Instrumental)

    func setStemMode(vocal: Float, music: Float) {
        vocalLevel = min(1.0, max(0.0, vocal))
        musicLevel = min(1.0, max(0.0, music))
    }

    @Published var stemPhaseLabel: String = ""

    func handleStemSelectionChanged() {
        stemError = nil
        guard currentMixTrack != nil else {
            isAIStemsReady = false
            activeAIModel = nil
            stemPhaseLabel = ""
            return
        }
        // Automatically check if BOTH optimal stems (Voc FT vocals + Inst HQ 3 music) are already cached
        if let vocCache = NeuralStemSeparator.shared.cachedStemsIfExists(
            cacheKey: currentTrackCacheKey,
            model: .vocFT,
            denoise: useStemDenoise
        ),
           let instCache = NeuralStemSeparator.shared.cachedStemsIfExists(
            cacheKey: currentTrackCacheKey,
            model: .instHQ,
            denoise: useStemDenoise
        ),
           let voc = RawStereoTrack(leftURL: vocCache.vocalsLeftURL, rightURL: vocCache.vocalsRightURL),
           let inst = RawStereoTrack(leftURL: instCache.instLeftURL, rightURL: instCache.instRightURL) {
            renderCore.withLock {
                renderCore.vocalTrack = voc
                renderCore.instTrack = inst
                renderCore.hasAIStems = true
            }
            isAIStemsReady = true
            activeAIModel = .vocFT
            stemSeparationProgress = 1.0
            stemPhaseLabel = "Voc FT + Inst HQ 3"
        } else {
            renderCore.withLock {
                renderCore.vocalTrack = nil
                renderCore.instTrack = nil
                renderCore.hasAIStems = false
            }
            isAIStemsReady = false
            activeAIModel = nil
            stemSeparationProgress = 0.0
            stemPhaseLabel = ""
        }
    }

    /// Returns file URLs currently mapped by this deck so cache cleanup never breaks live playback.
    func activeProtectedCacheURLs() -> [URL] {
        var urls = cachedFilesToDelete
        if isAIStemsReady && !currentTrackCacheKey.isEmpty {
            if let v = try? NeuralStemSeparator.shared.cacheURLs(for: currentTrackCacheKey, model: .vocFT, denoise: useStemDenoise) {
                urls.append(v.vocalsLeftURL)
                urls.append(v.vocalsRightURL)
            }
            if let i = try? NeuralStemSeparator.shared.cacheURLs(for: currentTrackCacheKey, model: .instHQ, denoise: useStemDenoise) {
                urls.append(i.instLeftURL)
                urls.append(i.instRightURL)
            }
        }
        return urls
    }

    /// Runs BOTH optimal models automatically in one tap:
    /// - Vocals stem  <- UVR-MDX-NET-Voc_FT (cleanest vocal isolation)
    /// - Music stem   <- UVR-MDX-NET-Inst_HQ_3 (cleanest instrumental isolation)
    func runAISeparation() {
        guard let mix = currentMixTrack, !isSeparatingStems else { return }
        if isAIStemsReady { return }

        let denoise = useStemDenoise
        guard NeuralStemSeparator.shared.isModelAvailable(.vocFT),
              NeuralStemSeparator.shared.isModelAvailable(.instHQ) else {
            stemError = "Dual AI models (Voc FT + Inst HQ 3) are missing from this build."
            return
        }

        separationTask?.cancel()
        isSeparatingStems = true
        stemSeparationProgress = 0.02
        stemPhaseLabel = "Vocals (Voc FT)"
        stemError = nil
        let cacheKey = currentTrackCacheKey
        let thisGen = loadGeneration

        separationTask = Task { [weak self] in
            do {
                let (leftArr, rightArr) = await Task.detached(priority: .userInitiated) {
                    mix.readPlanarArrays()
                }.value

                // Phase 1 (0% -> 50%): Best Vocals model (UVR-MDX-NET-Voc_FT)
                let vocResult = try await Task.detached(priority: .userInitiated) {
                    try await NeuralStemSeparator.shared.separate(
                        left: leftArr,
                        right: rightArr,
                        cacheKey: cacheKey,
                        modelOption: .vocFT,
                        denoise: denoise,
                        onlyPrimaryStem: true
                    ) { progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.loadGeneration == thisGen else { return }
                            self.stemPhaseLabel = "Vocals (Voc FT)"
                            self.stemSeparationProgress = progress * 0.50
                        }
                    }
                }.value

                guard let self, self.loadGeneration == thisGen else { return }

                // Protect Phase 1 vocal stem files while Phase 2 saves instrumental & trims cache
                let protectVoc: Set<String> = [
                    vocResult.vocalsLeftURL.standardizedFileURL.path,
                    vocResult.vocalsRightURL.standardizedFileURL.path
                ]

                // Phase 2 (50% -> 100%): Best Music / Instrumental model (UVR-MDX-NET-Inst_HQ_3)
                self.stemPhaseLabel = "Music (Inst HQ 3)"
                let instResult = try await Task.detached(priority: .userInitiated) {
                    try await NeuralStemSeparator.shared.separate(
                        left: leftArr,
                        right: rightArr,
                        cacheKey: cacheKey,
                        modelOption: .instHQ,
                        denoise: denoise,
                        onlyPrimaryStem: true,
                        protectedPaths: protectVoc
                    ) { progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.loadGeneration == thisGen else { return }
                            self.stemPhaseLabel = "Music (Inst HQ 3)"
                            self.stemSeparationProgress = 0.50 + progress * 0.50
                        }
                    }
                }.value

                guard self.loadGeneration == thisGen else { return }

                // Combine the BEST stem from each model!
                if let voc = RawStereoTrack(leftURL: vocResult.vocalsLeftURL, rightURL: vocResult.vocalsRightURL),
                   let inst = RawStereoTrack(leftURL: instResult.instLeftURL, rightURL: instResult.instRightURL) {
                    self.renderCore.withLock {
                        self.renderCore.vocalTrack = voc
                        self.renderCore.instTrack = inst
                        self.renderCore.hasAIStems = true
                    }
                    self.isAIStemsReady = true
                    self.activeAIModel = .vocFT
                    self.stemSeparationProgress = 1.0
                    self.stemPhaseLabel = "Voc FT + Inst HQ 3"
                } else {
                    self.stemError = "Could not map hybrid AI stem files."
                }
                self.isSeparatingStems = false
            } catch is CancellationError {
                guard let self, self.loadGeneration == thisGen else { return }
                self.isSeparatingStems = false
                self.stemPhaseLabel = ""
            } catch {
                guard let self, self.loadGeneration == thisGen else { return }
                self.stemError = error.localizedDescription
                self.isSeparatingStems = false
                self.stemPhaseLabel = ""
            }
        }
    }

    // MARK: - FX Quick Actions (djay style)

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

    func toggleReverbPad() {
        if isReverbActive {
            isReverbActive = false
        } else {
            if reverbWetDry < 0.05 {
                reverbWetDry = 0.42
            }
            isReverbActive = true
        }
    }

    func toggleEchoPad() {
        if isEchoActive {
            isEchoActive = false
        } else {
            if echoWetDry < 0.05 {
                echoWetDry = 0.36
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
            echoFeedback = 0.56
            echoWetDry = 0.45
            isEchoActive = true
            filterValue = 0.28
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
        vocalLevel = 1.0
        musicLevel = 1.0
    }

    // MARK: - Loading Audio (Multi-Format -> Memory-Mapped Planar Float32)

    func loadFile(
        url: URL,
        displayTitle: String? = nil,
        displayArtist: String? = nil,
        artworkPath: String? = nil,
        sourceFileKey: String? = nil
    ) async throws {
        loadGeneration += 1
        let thisGen = loadGeneration
        separationTask?.cancel()
        isSeparatingStems = false
        stemPhaseLabel = ""
        isLoading = true
        loadError = nil
        stemError = nil
        defer {
            if self.loadGeneration == thisGen {
                self.isLoading = false
            }
        }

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

        let deckRawID = id.rawValue
        let decoded: DecodedTrackResult
        do {
            decoded = try await Task.detached(priority: .userInitiated) {
                try await Self.decodeAudioToPlanarF32(sourceURL: sourceForDecode, deckID: deckRawID)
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

        guard self.loadGeneration == thisGen else {
            try? FileManager.default.removeItem(at: decoded.leftURL)
            try? FileManager.default.removeItem(at: decoded.rightURL)
            return
        }

        guard let mapped = RawStereoTrack(leftURL: decoded.leftURL, rightURL: decoded.rightURL, sampleRate: decoded.sampleRate) else {
            let err = NSError(domain: "SpinDeck", code: -40, userInfo: [NSLocalizedDescriptionKey: "Failed to map decoded audio files."])
            self.loadError = err.localizedDescription
            throw err
        }

        stop()
        renderCore.resetFXTails()

        for old in cachedFilesToDelete {
            try? FileManager.default.removeItem(at: old)
        }
        cachedFilesToDelete = [decoded.leftURL, decoded.rightURL]

        self.currentMixTrack = mapped
        self.currentTrackCacheKey = "\(url.deletingPathExtension().lastPathComponent)_\(decoded.totalFrames)"
        self.sampleRate = decoded.sampleRate
        self.totalFrames = decoded.totalFrames
        self.duration = decoded.duration
        self.currentTime = 0
        self.hotCues = [nil, nil, nil, nil]
        self.isLoopActive = false
        self.playbackRate = 1.0
        self.vocalLevel = 1.0
        self.musicLevel = 1.0
        self.isAIStemsReady = false
        self.activeAIModel = nil
        self.stemSeparationProgress = 0.0
        self.stemPhaseLabel = ""

        renderCore.withLock {
            renderCore.mixTrack = mapped
            renderCore.vocalTrack = nil
            renderCore.instTrack = nil
            renderCore.hasAIStems = false
            renderCore.playhead = 0
            renderCore.lastFrameCount = decoded.totalFrames
            renderCore.isLoopActive = false
            renderCore.playbackRate = 1.0
            renderCore.vocalLevel = 1.0
            renderCore.musicLevel = 1.0
            renderCore.didReachEnd = false
        }

        let cleanTitle = displayTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (cleanTitle?.isEmpty == false ? cleanTitle! : url.deletingPathExtension().lastPathComponent)
        let artist = (displayArtist?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? displayArtist!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "SpinDeck Audio"
        self.track = TrackInfo(
            title: title,
            artist: artist,
            duration: decoded.duration,
            bpm: decoded.bpm,
            waveform: decoded.waveform,
            artworkPath: artworkPath,
            sourceFileKey: sourceFileKey ?? url.lastPathComponent
        )
        // Auto-restore cached hybrid AI stems if previously computed; otherwise auto-split immediately when enabled.
        handleStemSelectionChanged()
        if autoSplitEnabled && !isAIStemsReady && !isSeparatingStems && hasPlayableAudio {
            runAISeparation()
        }
        updateEchoDelayTime()
        onStateChanged?()
    }

    func updateTrackMetadata(oldKey: String, newKey: String, title: String, artist: String, artworkPath: String?) {
        guard var current = track, current.sourceFileKey == oldKey else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        current.title = cleanTitle.isEmpty ? current.title : cleanTitle
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        current.artist = cleanArtist.isEmpty ? "SpinDeck Audio" : cleanArtist
        current.artworkPath = artworkPath
        current.sourceFileKey = newKey
        track = current
        onStateChanged?()
    }

    func loadDemoTrack(_ preset: DemoTrackPreset) {
        loadGeneration += 1
        separationTask?.cancel()
        isSeparatingStems = false
        isLoading = false
        loadError = nil
        stemError = nil
        stop()
        renderCore.resetFXTails()

        for old in cachedFilesToDelete {
            try? FileManager.default.removeItem(at: old)
        }
        cachedFilesToDelete = []

        let sr: Double = 44100
        let loopDuration: Double = 32.0
        let frameCount = Int(sr * loopDuration)
        var left = [Float](repeating: 0, count: frameCount)
        var right = [Float](repeating: 0, count: frameCount)

        let bpm = preset.bpm
        let beatDuration = 60.0 / bpm
        let baseFreq = preset.baseFreq

        for i in 0..<frameCount {
            let t = Double(i) / sr
            let beatPos = (t.truncatingRemainder(dividingBy: beatDuration)) / beatDuration

            // Kick drum on every beat
            let kickEnv = exp(-beatPos * 14.0)
            let kickFreq = 45.0 + 110.0 * exp(-beatPos * 22.0)
            let kick = sin(2.0 * .pi * kickFreq * t) * kickEnv * 0.62

            // Offbeat hi-hat
            let hatPos = ((t + beatDuration * 0.5).truncatingRemainder(dividingBy: beatDuration)) / beatDuration
            let hatEnv = exp(-hatPos * 28.0)
            let noise = Double(((i * 1103515245 + 12345) & 0x7fffffff)) / Double(0x7fffffff) * 2.0 - 1.0
            let hat = noise * hatEnv * 0.14

            // Bassline groove
            let step = Int(t / (beatDuration / 4.0)) % 8
            let noteMult: [Double] = [1.0, 1.0, 1.2, 1.0, 1.5, 1.33, 1.2, 1.0]
            let bassFreq = baseFreq * noteMult[step]
            let subPos = (t.truncatingRemainder(dividingBy: beatDuration / 4.0)) / (beatDuration / 4.0)
            let bassEnv = exp(-subPos * 3.5)
            let bass = (sin(2.0 * .pi * bassFreq * t) + 0.35 * sin(4.0 * .pi * bassFreq * t)) * bassEnv * 0.27

            // Warm synth chord stab
            let chord = sin(2.0 * .pi * baseFreq * 4.0 * t) * 0.06
                + sin(2.0 * .pi * baseFreq * 5.0 * t) * 0.05

            left[i] = Float(max(-0.92, min(0.92, kick + hat + bass + chord)))
            right[i] = Float(max(-0.92, min(0.92, kick + hat * 0.9 + bass + chord * 1.1)))
        }

        let trackData = RawStereoTrack(left: left, right: right, sampleRate: sr)
        let waveform = extractWaveform(from: left, sampleCount: 160)

        self.currentMixTrack = trackData
        self.currentTrackCacheKey = "demo_\(preset.rawValue)"
        self.sampleRate = sr
        self.totalFrames = frameCount
        self.duration = loopDuration
        self.currentTime = 0
        self.hotCues = [0.0, beatDuration * 8, beatDuration * 16, beatDuration * 24]
        self.isLoopActive = false
        self.playbackRate = 1.0
        self.vocalLevel = 1.0
        self.musicLevel = 1.0
        self.isAIStemsReady = false
        self.activeAIModel = nil
        self.stemSeparationProgress = 0.0

        renderCore.withLock {
            renderCore.mixTrack = trackData
            renderCore.vocalTrack = nil
            renderCore.instTrack = nil
            renderCore.hasAIStems = false
            renderCore.playhead = 0
            renderCore.lastFrameCount = frameCount
            renderCore.isLoopActive = false
            renderCore.playbackRate = 1.0
            renderCore.vocalLevel = 1.0
            renderCore.musicLevel = 1.0
            renderCore.didReachEnd = false
        }

        self.track = TrackInfo(
            title: preset.title,
            artist: preset.artist,
            duration: loopDuration,
            bpm: preset.bpm,
            waveform: waveform
        )
        stemPhaseLabel = ""
        updateEchoDelayTime()
        onStateChanged?()
    }

    // MARK: - Transport

    func togglePlay() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard hasPlayableAudio else { return }
        onBeforePlay?()
        if currentTime >= duration - 0.06 {
            seek(to: 0)
        }
        renderCore.withLock {
            renderCore.didReachEnd = false
            renderCore.isPlaying = true
        }
        isPlaying = true
        onStateChanged?()
    }

    func pause() {
        renderCore.withLock {
            renderCore.isPlaying = false
        }
        isPlaying = false
        onStateChanged?()
    }

    func stop() {
        renderCore.withLock {
            renderCore.isPlaying = false
            renderCore.playhead = 0
            renderCore.didReachEnd = false
        }
        isPlaying = false
        currentTime = 0
        onStateChanged?()
    }

    func seek(to time: TimeInterval) {
        guard duration > 0 else { return }
        let clamped = max(0, min(time, max(0, duration - 0.02)))
        currentTime = clamped
        let frame = clamped * sampleRate
        renderCore.withLock {
            renderCore.playhead = frame
            renderCore.didReachEnd = false
        }
        onStateChanged?()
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
            if !isPlaying { play() }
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
            renderCore.withLock { renderCore.isLoopActive = false }
            return
        }
        loopBeats = beats
        guard hasPlayableAudio else { return }
        let bpm = max(40.0, track?.bpm ?? 120.0)
        let loopSeconds = (60.0 / bpm) * beats
        let start = currentTime
        let end = min(duration, start + loopSeconds)
        guard end - start > 0.05 else { return }

        isLoopActive = true
        renderCore.withLock {
            renderCore.loopStartFrame = start * sampleRate
            renderCore.loopEndFrame = end * sampleRate
            renderCore.isLoopActive = true
        }
    }

    func nudgeJog(deltaSeconds: TimeInterval) {
        seek(to: currentTime + deltaSeconds)
    }

    // MARK: - Periodic UI Tick

    func tick(deltaTime: TimeInterval) {
        var head: Double = 0
        var playing = false
        var ended = false
        var peak: Float = 0

        renderCore.withLock {
            head = renderCore.playhead
            playing = renderCore.isPlaying
            ended = renderCore.didReachEnd
            peak = renderCore.outputPeak
            if ended {
                renderCore.didReachEnd = false
            }
        }

        if ended {
            isPlaying = false
            currentTime = 0
            onTrackEnded?()
        } else if playing {
            currentTime = min(duration, max(0, head / sampleRate))
            let rpm = 33.33 * Double(playbackRate)
            let degreesPerSec = (rpm / 60.0) * 360.0
            if !isScratching {
                rotationAngle = (rotationAngle + degreesPerSec * deltaTime).truncatingRemainder(dividingBy: 360.0)
            }
        }

        // Smooth VU meter readout from real audio-thread output peak
        let targetPeak = min(1.0, max(0.0, peak))
        if targetPeak > levelMeter {
            levelMeter = targetPeak
        } else {
            levelMeter = max(targetPeak, levelMeter - Float(deltaTime * 2.6))
        }
    }

    // MARK: - Parameter Sync Helpers

    private func syncEQToCore() {
        let low = isLowKill ? Float(-24.0) : eqLow
        let mid = isMidKill ? Float(-24.0) : eqMid
        let high = isHighKill ? Float(-24.0) : eqHigh
        let filt = filterValue
        renderCore.withLock {
            renderCore.eqLowDB = low
            renderCore.eqMidDB = mid
            renderCore.eqHighDB = high
            renderCore.filterValue = filt
            renderCore.eqDirty = true
        }
    }

    private func syncReverbParamsToCore() {
        let rt60 = reverbPreset.decayTimeAt0Hz
        let damp = reverbPreset.damping
        let pd = reverbPreset.preDelaySeconds
        let lc = min(800.0, max(120.0, reverbLowCutHz))
        let hc = min(14000.0, max(3500.0, reverbHighCutHz))
        let gainDB = reverbPreset.tankGainDB
        let duck = min(1.0, max(0.0, reverbDuckAmount))
        renderCore.withLock {
            renderCore.reverbRT60 = rt60
            renderCore.reverbDamping = damp
            renderCore.reverbPreDelaySec = pd
            renderCore.reverbLowCutHz = lc
            renderCore.reverbHighCutHz = hc
            renderCore.reverbGainDB = gainDB
            renderCore.reverbDuckAmount = duck
        }
    }

    private func updateReverbMix() {
        let send: Float
        if isReverbActive && reverbWetDry > 0.004 {
            let norm = min(1.0, max(0.0, reverbWetDry / Self.maxReverbWet))
            // Smooth curve for ultra-fine light reverb control while reaching full lush Hall at 70%
            send = pow(norm, 1.25) * 1.15
        } else {
            send = 0.0
        }
        renderCore.withLock {
            renderCore.reverbSendTarget = send
        }
    }

    private func updateEchoMix() {
        let send: Float
        if isEchoActive && echoWetDry > 0.005 {
            let norm = min(1.0, max(0.0, echoWetDry / Self.maxEchoWet))
            send = pow(norm, 1.20) * Self.maxEchoWet
        } else {
            send = 0.0
        }
        renderCore.withLock {
            renderCore.echoSendTarget = send
        }
    }

    private func updateEchoDelayTime() {
        let bpm = max(60.0, effectiveBPM)
        let beatSec = 60.0 / bpm
        let delaySec = Float(min(2.0, max(0.05, beatSec * echoDivision.beats)))
        renderCore.withLock {
            renderCore.echoDelaySeconds = delaySec
        }
    }

    private func extractWaveform(from samples: [Float], sampleCount: Int) -> [Float] {
        let total = samples.count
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
                let v = abs(samples[idx])
                if v > peak { peak = v }
                idx += 8
            }
            peaks.append(min(1.0, max(0.06, peak)))
        }
        return peaks
    }

    // MARK: - Background File Copy & Multi-Format Planar Decoder

    nonisolated private static func cacheDirectory() throws -> URL {
        let dir = CacheManager.importsDirectory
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

        if fm.isReadableFile(atPath: url.path) {
            if (try? fm.copyItem(at: url, to: destURL)) != nil {
                return destURL
            }
        }

        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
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

    nonisolated private static func decodeAudioToPlanarF32(sourceURL: URL, deckID: String) async throws -> DecodedTrackResult {
        let dir = try cacheDirectory()
        let uid = UUID().uuidString
        let leftURL = dir.appendingPathComponent("deck_\(deckID)_\(uid)_L.f32")
        let rightURL = dir.appendingPathComponent("deck_\(deckID)_\(uid)_R.f32")

        do {
            return try await decodeWithAssetReader(sourceURL: sourceURL, leftURL: leftURL, rightURL: rightURL)
        } catch let readerError {
            try? FileManager.default.removeItem(at: leftURL)
            try? FileManager.default.removeItem(at: rightURL)
            if sourceURL.scheme == "ipod-library" { throw readerError }
            do {
                return try decodeWithAudioFileFallback(sourceURL: sourceURL, leftURL: leftURL, rightURL: rightURL)
            } catch let fallbackError {
                try? FileManager.default.removeItem(at: leftURL)
                try? FileManager.default.removeItem(at: rightURL)
                throw NSError(
                    domain: "SpinDeck",
                    code: -30,
                    userInfo: [NSLocalizedDescriptionKey: "Could not play this file. Make sure it is a valid audio file (MP3, M4A, WAV, FLAC). Detail: \(readerError.localizedDescription) / \(fallbackError.localizedDescription)"]
                )
            }
        }
    }

    nonisolated private static func decodeWithAssetReader(sourceURL: URL, leftURL: URL, rightURL: URL) async throws -> DecodedTrackResult {
        let asset = AVURLAsset(url: sourceURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = audioTracks.first else {
            throw NSError(domain: "SpinDeck", code: -10, userInfo: [NSLocalizedDescriptionKey: "No audio track found in selected file."])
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
            throw NSError(domain: "SpinDeck", code: -11, userInfo: [NSLocalizedDescriptionKey: "Cannot read audio format of selected file."])
        }
        reader.add(output)

        FileManager.default.createFile(atPath: leftURL.path, contents: nil)
        FileManager.default.createFile(atPath: rightURL.path, contents: nil)
        let handleL = try FileHandle(forWritingTo: leftURL)
        let handleR = try FileHandle(forWritingTo: rightURL)
        defer {
            try? handleL.close()
            try? handleR.close()
        }

        guard reader.startReading() else {
            throw reader.error ?? NSError(domain: "SpinDeck", code: -12, userInfo: [NSLocalizedDescriptionKey: "Could not start decoding audio file (DRM or unsupported format)."])
        }

        var totalFramesWritten = 0
        var chunkPeaks: [Float] = []
        chunkPeaks.reserveCapacity(4000)
        var writeError: Error?

        while let sampleBuffer = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }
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
                guard status == noErr, audioBufferList.mNumberBuffers >= 1,
                      let dataPtr = audioBufferList.mBuffers.mData else { return }

                let byteCount = Int(audioBufferList.mBuffers.mDataByteSize)
                let frameCount = (byteCount / MemoryLayout<Float>.size) / 2
                guard frameCount > 0 else { return }

                let srcFloats = dataPtr.assumingMemoryBound(to: Float.self)
                var chunkL = [Float](repeating: 0, count: frameCount)
                var chunkR = [Float](repeating: 0, count: frameCount)
                var peak: Float = 0

                for i in 0..<frameCount {
                    let l = srcFloats[i * 2]
                    let r = srcFloats[i * 2 + 1]
                    chunkL[i] = l
                    chunkR[i] = r
                    let a = max(abs(l), abs(r))
                    if a > peak { peak = a }
                }
                chunkPeaks.append(peak)

                do {
                    try handleL.write(contentsOf: chunkL.withUnsafeBytes { Data($0) })
                    try handleR.write(contentsOf: chunkR.withUnsafeBytes { Data($0) })
                    totalFramesWritten += frameCount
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
            throw reader.error ?? NSError(domain: "SpinDeck", code: -13, userInfo: [NSLocalizedDescriptionKey: "Decoding failed for selected audio file."])
        }
        guard totalFramesWritten > 0 else {
            throw NSError(domain: "SpinDeck", code: -14, userInfo: [NSLocalizedDescriptionKey: "Selected audio file contains no playable audio."])
        }

        let duration = Double(totalFramesWritten) / targetSR
        return DecodedTrackResult(
            leftURL: leftURL,
            rightURL: rightURL,
            duration: duration,
            totalFrames: totalFramesWritten,
            sampleRate: targetSR,
            bpm: estimateBPM(from: chunkPeaks, duration: duration),
            waveform: downsamplePeaks(chunkPeaks, to: 160)
        )
    }

    nonisolated private static func decodeWithAudioFileFallback(sourceURL: URL, leftURL: URL, rightURL: URL) throws -> DecodedTrackResult {
        let inFile = try AVAudioFile(forReading: sourceURL)
        let targetSR: Double = 44100.0
        guard let targetFormat = AVAudioFormat(standardFormatWithSampleRate: targetSR, channels: 2) else {
            throw NSError(domain: "SpinDeck", code: -20, userInfo: [NSLocalizedDescriptionKey: "Unsupported audio format."])
        }

        FileManager.default.createFile(atPath: leftURL.path, contents: nil)
        FileManager.default.createFile(atPath: rightURL.path, contents: nil)
        let handleL = try FileHandle(forWritingTo: leftURL)
        let handleR = try FileHandle(forWritingTo: rightURL)
        defer {
            try? handleL.close()
            try? handleR.close()
        }

        let chunkSize: AVAudioFrameCount = 32768
        let converter = AVAudioConverter(from: inFile.processingFormat, to: targetFormat)
        let ratio = targetSR / max(1.0, inFile.processingFormat.sampleRate)
        let outCapacity = AVAudioFrameCount(Double(chunkSize) * ratio) + 1024

        var totalFramesWritten = 0
        var chunkPeaks: [Float] = []

        while true {
            guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFile.processingFormat, frameCapacity: chunkSize) else { break }
            do {
                try inFile.read(into: inBuf, frameCount: chunkSize)
            } catch { break }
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

            let count = Int(bufferToWrite.frameLength)
            if let ch0 = bufferToWrite.floatChannelData?[0] {
                let ch1 = bufferToWrite.floatChannelData?[1] ?? ch0
                var peak: Float = 0
                var i = 0
                while i < count {
                    let v = abs(ch0[i])
                    if v > peak { peak = v }
                    i += 16
                }
                chunkPeaks.append(peak)
                let byteCount = count * MemoryLayout<Float>.size
                try handleL.write(contentsOf: Data(bytes: ch0, count: byteCount))
                try handleR.write(contentsOf: Data(bytes: ch1, count: byteCount))
                totalFramesWritten += count
            }
        }

        guard totalFramesWritten > 0 else {
            throw NSError(domain: "SpinDeck", code: -21, userInfo: [NSLocalizedDescriptionKey: "Could not decode this audio file. Try MP3, M4A, or WAV."])
        }

        let duration = Double(totalFramesWritten) / targetSR
        return DecodedTrackResult(
            leftURL: leftURL,
            rightURL: rightURL,
            duration: duration,
            totalFrames: totalFramesWritten,
            sampleRate: targetSR,
            bpm: estimateBPM(from: chunkPeaks, duration: duration),
            waveform: downsamplePeaks(chunkPeaks, to: 160)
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
        var flux = [Float](repeating: 0, count: peaks.count)
        for i in 1..<peaks.count {
            let d = peaks[i] - peaks[i - 1]
            flux[i] = d > 0 ? d : 0
        }

        let minLag = max(1, Int(framesPerSec * 60.0 / 160.0))
        let maxLag = min(flux.count / 2, Int(framesPerSec * 60.0 / 80.0))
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
