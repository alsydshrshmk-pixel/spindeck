import AVFoundation
import Combine
import Foundation

@MainActor
final class DeckController: ObservableObject, Identifiable {
    let id: DeckID

    // Playback & Track State
    @Published var track: TrackInfo?
    @Published var isPlaying: Bool = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var rotationAngle: Double = 0
    @Published var isScratching: Bool = false

    // Tempo & Sync
    @Published var playbackRate: Float = 1.0 { // 0.80 ... 1.20
        didSet { updateRate() }
    }
    @Published var isKeyLockEnabled: Bool = true {
        didSet { updateRate() }
    }

    // Channel Strip & EQ (-12 dB ... +12 dB)
    @Published var channelVolume: Float = 0.85 {
        didSet { onVolumeNeedsUpdate?() }
    }
    @Published var eqLow: Float = 0.0 {
        didSet { eqUnit.bands[0].gain = eqLow }
    }
    @Published var eqMid: Float = 0.0 {
        didSet { eqUnit.bands[1].gain = eqMid }
    }
    @Published var eqHigh: Float = 0.0 {
        didSet { eqUnit.bands[2].gain = eqHigh }
    }

    // Filter (-1.0 LPF ... 0.0 Off ... +1.0 HPF)
    @Published var filterValue: Float = 0.0 {
        didSet { updateFilter() }
    }

    // Echo FX (0 ... 100%)
    @Published var echoWetDry: Float = 0.0 {
        didSet { delayUnit.wetDryMix = echoWetDry * 65.0 }
    }

    // Hot Cues (4 slots, stored in seconds)
    @Published var hotCues: [TimeInterval?] = [nil, nil, nil, nil]

    // Loop (in beats: 1, 2, 4, 8)
    @Published var isLoopActive: Bool = false
    @Published var loopBeats: Double = 4
    private var loopStartFrame: AVAudioFramePosition = 0
    private var loopEndFrame: AVAudioFramePosition = 0

    // Audio Nodes
    let playerNode = AVAudioPlayerNode()
    let timePitchNode = AVAudioUnitTimePitch()
    let eqUnit = AVAudioUnitEQ(numberOfBands: 4) // 0: Low, 1: Mid, 2: High, 3: Filter
    let delayUnit = AVAudioUnitDelay()
    let outputMixer = AVAudioMixerNode()

    var onVolumeNeedsUpdate: (() -> Void)?

    private var audioFile: AVAudioFile?
    private var pcmBuffer: AVAudioPCMBuffer?
    private var sampleRate: Double = 44100
    private var totalFrames: AVAudioFramePosition = 0
    private var startFrameOffset: AVAudioFramePosition = 0
    private var scheduleGeneration: Int = 0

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

        // Band 3: Sweeping Filter (LPF/HPF)
        let filter = eqUnit.bands[3]
        filter.filterType = .lowPass
        filter.frequency = 20000
        filter.bandwidth = 0.7
        filter.bypass = true

        // Echo / Delay
        delayUnit.delayTime = 0.375
        delayUnit.feedback = 38
        delayUnit.lowPassCutoff = 12000
        delayUnit.wetDryMix = 0
    }

    func attach(to engine: AVAudioEngine, mainMixer: AVAudioMixerNode) {
        engine.attach(playerNode)
        engine.attach(timePitchNode)
        engine.attach(eqUnit)
        engine.attach(delayUnit)
        engine.attach(outputMixer)

        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)
        engine.connect(playerNode, to: timePitchNode, format: format)
        engine.connect(timePitchNode, to: eqUnit, format: format)
        engine.connect(eqUnit, to: delayUnit, format: format)
        engine.connect(delayUnit, to: outputMixer, format: format)
        engine.connect(outputMixer, to: mainMixer, format: format)
    }

    var effectiveBPM: Double {
        (track?.bpm ?? 120.0) * Double(playbackRate)
    }

    // MARK: - Loading Audio

    func loadFile(url: URL) throws {
        stop()
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }

        let file = try AVAudioFile(forReading: url)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let frameCount = AVAudioFrameCount(
            Double(file.length) * (44100.0 / file.processingFormat.sampleRate)
        )

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(frameCount, 1)) else {
            throw NSError(domain: "SpinDeck", code: -1, userInfo: [NSLocalizedDescriptionKey: "Could not allocate audio buffer"])
        }

        // Convert to standard 44.1kHz stereo float buffer for reliable pitch/time processing
        if let converter = AVAudioConverter(from: file.processingFormat, to: format) {
            let sourceBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: sourceBuffer)
            var error: NSError?
            var hasRead = false
            converter.convert(to: buffer, error: &error) { _, outStatus in
                if hasRead {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                hasRead = true
                outStatus.pointee = .haveData
                return sourceBuffer
            }
            if let error { throw error }
        }

        self.audioFile = file
        self.pcmBuffer = buffer
        self.sampleRate = 44100
        self.totalFrames = AVAudioFramePosition(buffer.frameLength)
        self.duration = Double(totalFrames) / sampleRate
        self.currentTime = 0
        self.startFrameOffset = 0
        self.hotCues = [nil, nil, nil, nil]
        self.isLoopActive = false

        let waveform = extractWaveform(from: buffer, sampleCount: 160)
        let name = url.deletingPathExtension().lastPathComponent
        self.track = TrackInfo(
            title: name,
            artist: "Local Audio",
            duration: duration,
            bpm: 124.0,
            waveform: waveform
        )
    }

    func loadDemoTrack(_ preset: DemoTrackPreset) {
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

        self.audioFile = nil
        self.pcmBuffer = buffer
        self.sampleRate = sr
        self.totalFrames = AVAudioFramePosition(frameCount)
        self.duration = loopDuration
        self.currentTime = 0
        self.startFrameOffset = 0
        self.hotCues = [0.0, beatDuration * 8, beatDuration * 16, beatDuration * 24]
        self.isLoopActive = false

        let waveform = extractWaveform(from: buffer, sampleCount: 160)
        self.track = TrackInfo(
            title: preset.title,
            artist: preset.artist,
            duration: loopDuration,
            bpm: preset.bpm,
            waveform: waveform
        )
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
        guard pcmBuffer != nil else { return }
        if currentTime >= duration - 0.05 {
            seek(to: 0)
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
        let clamped = max(0, min(time, max(0, duration - 0.02)))
        currentTime = clamped
        startFrameOffset = AVAudioFramePosition(clamped * sampleRate)
        if isPlaying {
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
        guard index >= 0 && index < hotCues.count, pcmBuffer != nil else { return }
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
        loopBeats = beats
        if isLoopActive {
            isLoopActive = false
            return
        }
        guard pcmBuffer != nil else { return }
        let bpm = track?.bpm ?? 120.0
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
        guard isPlaying else { return }
        updateCurrentTimeFromNode()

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
        } else if currentTime >= duration - 0.05 {
            // Auto-loop demo tracks or stop at end
            pause()
            seek(to: 0)
        }
    }

    // MARK: - Private Helpers

    private func scheduleFromCurrentOffset() {
        guard let buffer = pcmBuffer else { return }
        scheduleGeneration += 1
        let gen = scheduleGeneration
        playerNode.stop()

        let startFrame = max(0, min(startFrameOffset, totalFrames - 1))
        let remainingFrames = AVAudioFrameCount(totalFrames - startFrame)
        guard remainingFrames > 0 else { return }

        guard let slice = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: remainingFrames) else { return }
        slice.frameLength = remainingFrames

        if let srcL = buffer.floatChannelData?[0],
           let srcR = buffer.floatChannelData?[1],
           let dstL = slice.floatChannelData?[0],
           let dstR = slice.floatChannelData?[1] {
            let offset = Int(startFrame)
            let count = Int(remainingFrames)
            dstL.update(from: srcL.advanced(by: offset), count: count)
            dstR.update(from: srcR.advanced(by: offset), count: count)
        }

        playerNode.scheduleBuffer(slice, at: nil, options: []) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.scheduleGeneration == gen else { return }
                // Natural completion handled by tick()
            }
        }
    }

    private func updateCurrentTimeFromNode() {
        guard let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime) else {
            return
        }
        let playedFrames = AVAudioFramePosition(playerTime.sampleTime)
        let currentFrame = startFrameOffset + playedFrames
        currentTime = min(duration, max(0, Double(currentFrame) / sampleRate))
    }

    private func updateRate() {
        timePitchNode.rate = playbackRate
        timePitchNode.pitch = isKeyLockEnabled ? 0 : (1200.0 * log2(playbackRate))
    }

    private func updateFilter() {
        let band = eqUnit.bands[3]
        if abs(filterValue) < 0.03 {
            band.bypass = true
        } else if filterValue < 0 {
            // Low-pass sweep from 18kHz down to 250Hz
            band.bypass = false
            band.filterType = .lowPass
            let normalized = Double(1.0 + filterValue) // 0.0 .. 1.0
            band.frequency = Float(250.0 * pow(72.0, normalized))
        } else {
            // High-pass sweep from 40Hz up to 5kHz
            band.bypass = false
            band.filterType = .highPass
            let normalized = Double(filterValue)
            band.frequency = Float(40.0 * pow(125.0, normalized))
        }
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
            // Stride by 8 for fast extraction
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
}
