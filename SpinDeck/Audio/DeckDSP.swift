import Foundation

// MARK: - Memory-Mapped / Planar Stereo Track Storage

final class RawStereoTrack: @unchecked Sendable {
    let frameCount: Int
    let sampleRate: Double
    private let backingDataL: Data?
    private let backingDataR: Data?
    private let ownedArrayL: [Float]?
    private let ownedArrayR: [Float]?

    init(left: [Float], right: [Float], sampleRate: Double = 44100.0) {
        let count = min(left.count, right.count)
        self.frameCount = count
        self.sampleRate = sampleRate
        self.backingDataL = nil
        self.backingDataR = nil
        self.ownedArrayL = left
        self.ownedArrayR = right
    }

    init?(leftURL: URL, rightURL: URL, sampleRate: Double = 44100.0) {
        guard let dataL = try? Data(contentsOf: leftURL, options: .mappedIfSafe),
              let dataR = try? Data(contentsOf: rightURL, options: .mappedIfSafe) else {
            return nil
        }
        let framesL = dataL.count / MemoryLayout<Float>.size
        let framesR = dataR.count / MemoryLayout<Float>.size
        let count = min(framesL, framesR)
        guard count > 0 else { return nil }
        self.frameCount = count
        self.sampleRate = sampleRate
        self.backingDataL = dataL
        self.backingDataR = dataR
        self.ownedArrayL = nil
        self.ownedArrayR = nil
    }

    @inline(__always)
    func sample(at index: Int) -> (Float, Float) {
        guard index >= 0 && index < frameCount else { return (0, 0) }
        if let arrL = ownedArrayL, let arrR = ownedArrayR {
            return (arrL[index], arrR[index])
        }
        if let dL = backingDataL, let dR = backingDataR {
            let offset = index * MemoryLayout<Float>.size
            let l: Float = dL.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Float.self) }
            let r: Float = dR.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Float.self) }
            return (l, r)
        }
        return (0, 0)
    }

    @inline(__always)
    func sampleInterpolated(at position: Double) -> (Float, Float) {
        if position < 0 || position >= Double(frameCount - 1) {
            return (0, 0)
        }
        let i0 = Int(position)
        let frac = Float(position - Double(i0))
        let s0 = sample(at: i0)
        let s1 = sample(at: i0 + 1)
        return (
            s0.0 + (s1.0 - s0.0) * frac,
            s0.1 + (s1.1 - s0.1) * frac
        )
    }

    /// Reads full planar Float32 arrays (used by CoreML stem separator).
    func readPlanarArrays() -> ([Float], [Float]) {
        if let arrL = ownedArrayL, let arrR = ownedArrayR {
            return (arrL, arrR)
        }
        var outL = [Float](repeating: 0, count: frameCount)
        var outR = [Float](repeating: 0, count: frameCount)
        if let dL = backingDataL, let dR = backingDataR {
            let byteCount = frameCount * MemoryLayout<Float>.size
            outL.withUnsafeMutableBytes { dst in
                dL.copyBytes(to: dst.bindMemory(to: UInt8.self), count: min(byteCount, dL.count))
            }
            outR.withUnsafeMutableBytes { dst in
                dR.copyBytes(to: dst.bindMemory(to: UInt8.self), count: min(byteCount, dR.count))
            }
        }
        return (outL, outR)
    }
}

// MARK: - Direct Form II Transposed Biquad Filter

struct BiquadFilter {
    private var b0: Float = 1, b1: Float = 0, b2: Float = 0
    private var a1: Float = 0, a2: Float = 0
    private var z1L: Float = 0, z2L: Float = 0
    private var z1R: Float = 0, z2R: Float = 0
    var bypassed: Bool = false

    mutating func reset() {
        z1L = 0; z2L = 0
        z1R = 0; z2R = 0
    }

    mutating func setIdentity() {
        b0 = 1; b1 = 0; b2 = 0; a1 = 0; a2 = 0
        bypassed = true
    }

    mutating func configureHighPass(cutoffHz: Float, sampleRate: Float, q: Float = 0.7071) {
        let fc = max(20.0, min(sampleRate * 0.46, cutoffHz))
        let w0 = 2.0 * Float.pi * fc / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let alpha = sinW / (2.0 * q)
        let a0 = 1.0 + alpha
        b0 = ((1.0 + cosW) * 0.5) / a0
        b1 = (-(1.0 + cosW)) / a0
        b2 = ((1.0 + cosW) * 0.5) / a0
        a1 = (-2.0 * cosW) / a0
        a2 = (1.0 - alpha) / a0
        bypassed = false
    }

    mutating func configureLowPass(cutoffHz: Float, sampleRate: Float, q: Float = 0.7071) {
        let fc = max(40.0, min(sampleRate * 0.48, cutoffHz))
        let w0 = 2.0 * Float.pi * fc / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let alpha = sinW / (2.0 * q)
        let a0 = 1.0 + alpha
        b0 = ((1.0 - cosW) * 0.5) / a0
        b1 = (1.0 - cosW) / a0
        b2 = ((1.0 - cosW) * 0.5) / a0
        a1 = (-2.0 * cosW) / a0
        a2 = (1.0 - alpha) / a0
        bypassed = false
    }

    mutating func configureLowShelf(freqHz: Float, gainDB: Float, sampleRate: Float, slope: Float = 0.85) {
        if abs(gainDB) < 0.05 { setIdentity(); return }
        let A = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Float.pi * freqHz / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let alpha = sinW * 0.5 * sqrt(max(0.01, (A + 1.0 / A) * (1.0 / slope - 1.0) + 2.0))
        let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha
        let a0 = (A + 1.0) + (A - 1.0) * cosW + twoSqrtAAlpha
        b0 = (A * ((A + 1.0) - (A - 1.0) * cosW + twoSqrtAAlpha)) / a0
        b1 = (2.0 * A * ((A - 1.0) - (A + 1.0) * cosW)) / a0
        b2 = (A * ((A + 1.0) - (A - 1.0) * cosW - twoSqrtAAlpha)) / a0
        a1 = (-2.0 * ((A - 1.0) + (A + 1.0) * cosW)) / a0
        a2 = ((A + 1.0) + (A - 1.0) * cosW - twoSqrtAAlpha) / a0
        bypassed = false
    }

    mutating func configureHighShelf(freqHz: Float, gainDB: Float, sampleRate: Float, slope: Float = 0.85) {
        if abs(gainDB) < 0.05 { setIdentity(); return }
        let A = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Float.pi * freqHz / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let alpha = sinW * 0.5 * sqrt(max(0.01, (A + 1.0 / A) * (1.0 / slope - 1.0) + 2.0))
        let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha
        let a0 = (A + 1.0) - (A - 1.0) * cosW + twoSqrtAAlpha
        b0 = (A * ((A + 1.0) + (A - 1.0) * cosW + twoSqrtAAlpha)) / a0
        b1 = (-2.0 * A * ((A - 1.0) + (A + 1.0) * cosW)) / a0
        b2 = (A * ((A + 1.0) + (A - 1.0) * cosW - twoSqrtAAlpha)) / a0
        a1 = (2.0 * ((A - 1.0) - (A + 1.0) * cosW)) / a0
        a2 = ((A + 1.0) - (A - 1.0) * cosW - twoSqrtAAlpha) / a0
        bypassed = false
    }

    mutating func configurePeaking(freqHz: Float, gainDB: Float, q: Float, sampleRate: Float) {
        if abs(gainDB) < 0.05 { setIdentity(); return }
        let A = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Float.pi * freqHz / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let alpha = sinW / (2.0 * q)
        let a0 = 1.0 + alpha / A
        b0 = (1.0 + alpha * A) / a0
        b1 = (-2.0 * cosW) / a0
        b2 = (1.0 - alpha * A) / a0
        a1 = (-2.0 * cosW) / a0
        a2 = (1.0 - alpha / A) / a0
        bypassed = false
    }

    @inline(__always)
    mutating func process(left: Float, right: Float) -> (Float, Float) {
        if bypassed { return (left, right) }
        let outL = b0 * left + z1L
        z1L = b1 * left - a1 * outL + z2L
        z2L = b2 * left - a2 * outL

        let outR = b0 * right + z1R
        z1R = b1 * right - a1 * outR + z2R
        z2R = b2 * right - a2 * outR
        return (outL, outR)
    }
}

// MARK: - Damped Modulated Comb & Schroeder All-Pass (Pre-allocated Ring Buffers)

private final class CombLine {
    let buffer: UnsafeMutablePointer<Float>
    let size: Int
    let maxDelay: Float
    var writeIndex: Int = 0
    var filterStore: Float = 0
    var feedback: Float = 0.85
    var damping: Float = 0.34
    let modDepth: Float

    init(size: Int, modDepth: Float = 0.0) {
        self.modDepth = max(0, modDepth)
        let extra = Int(ceil(self.modDepth)) + 4
        self.size = max(32, size + extra)
        self.maxDelay = Float(size)
        self.buffer = .allocate(capacity: self.size)
        self.buffer.initialize(repeating: 0, count: self.size)
    }

    deinit {
        buffer.deallocate()
    }

    func reset() {
        buffer.initialize(repeating: 0, count: size)
        writeIndex = 0
        filterStore = 0
    }

    @inline(__always)
    func process(_ input: Float, lfo: Float) -> Float {
        let output: Float
        if modDepth > 0.01 {
            // Smooth fractional read pointer (Valhalla / Lexicon style shimmer modulation)
            var readPos = Float(writeIndex) - (maxDelay + lfo * modDepth)
            while readPos < 0 { readPos += Float(size) }
            while readPos >= Float(size) { readPos -= Float(size) }
            let i0 = Int(readPos)
            let i1 = (i0 + 1 >= size) ? 0 : (i0 + 1)
            let frac = readPos - Float(i0)
            output = buffer[i0] + (buffer[i1] - buffer[i0]) * frac
        } else {
            var readIdx = writeIndex - Int(maxDelay)
            if readIdx < 0 { readIdx += size }
            output = buffer[readIdx]
        }

        filterStore = output * (1.0 - damping) + filterStore * damping
        var writeVal = input + filterStore * feedback
        if abs(writeVal) < 1e-18 || !writeVal.isFinite { writeVal = 0 }
        buffer[writeIndex] = writeVal
        writeIndex += 1
        if writeIndex >= size { writeIndex = 0 }
        return output
    }
}

private final class AllPassLine {
    let buffer: UnsafeMutablePointer<Float>
    let size: Int
    var index: Int = 0
    let feedback: Float = 0.54

    init(size: Int) {
        self.size = max(8, size)
        self.buffer = .allocate(capacity: self.size)
        self.buffer.initialize(repeating: 0, count: self.size)
    }

    deinit {
        buffer.deallocate()
    }

    func reset() {
        buffer.initialize(repeating: 0, count: size)
        index = 0
    }

    @inline(__always)
    func process(_ input: Float) -> Float {
        let bufOut = buffer[index]
        var writeVal = input + bufOut * feedback
        if abs(writeVal) < 1e-18 || !writeVal.isFinite { writeVal = 0 }
        buffer[index] = writeVal
        index += 1
        if index >= size { index = 0 }
        // True unity-gain Schroeder all-pass: H(z) = (-g + z^-D) / (1 - g z^-D)
        return bufOut - feedback * input
    }
}

// MARK: - Studio Modulated Stereo Hall / Cathedral Reverb (Early Reflections + Wet HPF/LPF + Soft Ducking)

final class StereoHallReverb {
    private let sampleRate: Float
    private let preDelayBufferL: UnsafeMutablePointer<Float>
    private let preDelayBufferR: UnsafeMutablePointer<Float>
    private let preDelayCapacity: Int
    private var preDelayWriteIdx: Int = 0
    private var preDelaySamples: Int = 1200

    // Early reflections stereo taps (ms -> asymmetric samples)
    private let erBufferL: UnsafeMutablePointer<Float>
    private let erBufferR: UnsafeMutablePointer<Float>
    private let erCapacity: Int
    private var erWriteIdx: Int = 0
    private let erTaps: [(samples: Int, gainL: Float, gainR: Float)]

    private let combsL: [CombLine]
    private let combsR: [CombLine]
    private let allPassesL: [AllPassLine]
    private let allPassesR: [AllPassLine]

    // Quadrature LFO oscillators for subtle velvet chorus movement
    private var lfoPhaseA: Float = 0.0
    private var lfoPhaseB: Float = 0.35
    private let lfoIncA: Float
    private let lfoIncB: Float

    // Soft sidechain ducking envelope follower (8ms attack / 240ms release)
    private var dryEnv: Float = 0.0
    private let duckAttack: Float
    private let duckRelease: Float

    private var wetHPF = BiquadFilter()
    private var wetLPF = BiquadFilter()
    private var lastLowCut: Float = -1
    private var lastHighCut: Float = -1
    private var lastRT60: Float = -1
    private var lastDamping: Float = -1
    private var tankGain: Float = 0.56

    init(sampleRate: Double = 44100.0) {
        let sr = Float(sampleRate)
        self.sampleRate = sr
        let scale = sr / 44100.0

        self.preDelayCapacity = max(256, Int(sr * 0.12)) // up to 120 ms
        self.preDelayBufferL = .allocate(capacity: preDelayCapacity)
        self.preDelayBufferR = .allocate(capacity: preDelayCapacity)
        self.preDelayBufferL.initialize(repeating: 0, count: preDelayCapacity)
        self.preDelayBufferR.initialize(repeating: 0, count: preDelayCapacity)

        self.erCapacity = max(512, Int(sr * 0.065)) // up to 65 ms early reflections
        self.erBufferL = .allocate(capacity: erCapacity)
        self.erBufferR = .allocate(capacity: erCapacity)
        self.erBufferL.initialize(repeating: 0, count: erCapacity)
        self.erBufferR.initialize(repeating: 0, count: erCapacity)

        // 6 asymmetric stereo early reflection taps for instant 3D width
        let tapSpecs: [(Float, Float, Float)] = [
            (7.2,  0.34, 0.12),
            (13.4, 0.10, 0.30),
            (19.1, 0.25, 0.14),
            (27.3, 0.12, 0.22),
            (36.8, 0.18, 0.10),
            (48.5, 0.08, 0.15)
        ]
        self.erTaps = tapSpecs.map { ms, gL, gR in
            (samples: max(8, Int(ms * sr / 1000.0)), gainL: gL, gainR: gR)
        }

        self.lfoIncA = (2.0 * Float.pi * 0.53) / sr
        self.lfoIncB = (2.0 * Float.pi * 0.77) / sr
        self.duckAttack = 1.0 - exp(-1.0 / (sr * 0.008))   // 8 ms
        self.duckRelease = 1.0 - exp(-1.0 / (sr * 0.240))  // 240 ms

        // Classic Freeverb-Pro prime-like tunings with subtle LFO modulation on longer combs
        let combTunings = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
        let modDepths: [Float] = [3.5, 5.0, 6.5, 8.0, 9.5, 11.0, 13.0, 15.0]
        let allPassTunings = [556, 441, 341, 225]
        let stereoSpread = 23

        self.combsL = zip(combTunings, modDepths).map { CombLine(size: Int(Float($0) * scale), modDepth: $1 * scale) }
        self.combsR = zip(combTunings, modDepths).map { CombLine(size: Int(Float($0 + stereoSpread) * scale), modDepth: $1 * scale) }
        self.allPassesL = allPassTunings.map { AllPassLine(size: Int(Float($0) * scale)) }
        self.allPassesR = allPassTunings.map { AllPassLine(size: Int(Float($0 + stereoSpread) * scale)) }

        updateParameters(rt60: 3.2, damping: 0.36, preDelaySec: 0.028, lowCutHz: 250, highCutHz: 7800, gainDB: 0.0)
    }

    deinit {
        preDelayBufferL.deallocate()
        preDelayBufferR.deallocate()
        erBufferL.deallocate()
        erBufferR.deallocate()
    }

    func reset() {
        preDelayBufferL.initialize(repeating: 0, count: preDelayCapacity)
        preDelayBufferR.initialize(repeating: 0, count: preDelayCapacity)
        preDelayWriteIdx = 0
        erBufferL.initialize(repeating: 0, count: erCapacity)
        erBufferR.initialize(repeating: 0, count: erCapacity)
        erWriteIdx = 0
        dryEnv = 0
        wetHPF.reset()
        wetLPF.reset()
        for c in combsL { c.reset() }
        for c in combsR { c.reset() }
        for a in allPassesL { a.reset() }
        for a in allPassesR { a.reset() }
    }

    func updateParameters(
        rt60: Float,
        damping: Float,
        preDelaySec: Float,
        lowCutHz: Float,
        highCutHz: Float,
        gainDB: Float
    ) {
        let clampedPre = max(0.001, min(0.10, preDelaySec))
        preDelaySamples = min(preDelayCapacity - 2, max(1, Int(clampedPre * sampleRate)))

        if abs(rt60 - lastRT60) > 0.01 || abs(damping - lastDamping) > 0.005 {
            lastRT60 = rt60
            lastDamping = damping
            let safeRT = max(0.35, min(9.0, rt60))
            for i in 0..<combsL.count {
                let gL = pow(10.0, -3.0 * (Float(combsL[i].maxDelay) / sampleRate) / safeRT)
                let gR = pow(10.0, -3.0 * (Float(combsR[i].maxDelay) / sampleRate) / safeRT)
                combsL[i].feedback = min(0.968, max(0.30, gL))
                combsR[i].feedback = min(0.968, max(0.30, gR))
                combsL[i].damping = min(0.75, max(0.10, damping))
                combsR[i].damping = min(0.75, max(0.10, damping))
            }
        }

        if abs(lowCutHz - lastLowCut) > 1.0 {
            lastLowCut = lowCutHz
            wetHPF.configureHighPass(cutoffHz: lowCutHz, sampleRate: sampleRate, q: 0.7071)
        }
        if abs(highCutHz - lastHighCut) > 5.0 {
            lastHighCut = highCutHz
            wetLPF.configureLowPass(cutoffHz: highCutHz, sampleRate: sampleRate, q: 0.7071)
        }

        tankGain = 0.56 * pow(10.0, gainDB / 20.0)
    }

    /// Processes a post-fader send sample with early reflections, modulated comb tank,
    /// wet-only HPF/LPF, stereo widening, and soft dry-driven ducking.
    @inline(__always)
    func process(
        sendLeft: Float,
        sendRight: Float,
        dryLeft: Float,
        dryRight: Float,
        duckAmount: Float
    ) -> (Float, Float) {
        // Track dry envelope for smooth sidechain ducking (keeps kicks/vocals crystal crisp!)
        let dryAbs = max(abs(dryLeft), abs(dryRight))
        if dryAbs > dryEnv {
            dryEnv += (dryAbs - dryEnv) * duckAttack
        } else {
            dryEnv += (dryAbs - dryEnv) * duckRelease
        }
        let duckAtten = max(0.35, 1.0 - min(1.0, dryEnv * 1.45) * min(1.0, max(0.0, duckAmount)) * 0.58)

        // 1. Pre-delay keeps dry transients punchy right up front
        preDelayBufferL[preDelayWriteIdx] = sendLeft
        preDelayBufferR[preDelayWriteIdx] = sendRight
        var readIdx = preDelayWriteIdx - preDelaySamples
        if readIdx < 0 { readIdx += preDelayCapacity }
        let pdL = preDelayBufferL[readIdx]
        let pdR = preDelayBufferR[readIdx]
        preDelayWriteIdx += 1
        if preDelayWriteIdx >= preDelayCapacity { preDelayWriteIdx = 0 }

        // 2. Wet-path-only Bandpass (~250 Hz HPF + ~7–9 kHz LPF — dry track is 100% untouched!)
        let hp = wetHPF.process(left: pdL, right: pdR)
        let bp = wetLPF.process(left: hp.0, right: hp.1)

        // 3. Stereo Early Reflections tap network (instant spacious 3D room aura)
        erBufferL[erWriteIdx] = bp.0
        erBufferR[erWriteIdx] = bp.1
        var erOutL: Float = 0
        var erOutR: Float = 0
        for tap in erTaps {
            var idx = erWriteIdx - tap.samples
            if idx < 0 { idx += erCapacity }
            erOutL += erBufferL[idx] * tap.gainL + erBufferR[idx] * (tap.gainR * 0.25)
            erOutR += erBufferR[idx] * tap.gainR + erBufferL[idx] * (tap.gainL * 0.25)
        }
        erWriteIdx += 1
        if erWriteIdx >= erCapacity { erWriteIdx = 0 }

        // 4. Advance quadrature chorus LFOs
        lfoPhaseA += lfoIncA
        if lfoPhaseA > 2.0 * Float.pi { lfoPhaseA -= 2.0 * Float.pi }
        lfoPhaseB += lfoIncB
        if lfoPhaseB > 2.0 * Float.pi { lfoPhaseB -= 2.0 * Float.pi }
        let lfoA = sin(lfoPhaseA)
        let lfoB = sin(lfoPhaseB)

        // Feed diffused early reflections + send into modulated comb tank
        let inL = (bp.0 * 0.65 + bp.1 * 0.22 + erOutL * 0.28) * 0.16
        let inR = (bp.1 * 0.65 + bp.0 * 0.22 + erOutR * 0.28) * 0.16

        var accL: Float = 0
        var accR: Float = 0
        for i in 0..<combsL.count {
            let lfoL = (i & 1 == 0) ? lfoA : lfoB
            let lfoR = (i & 1 == 0) ? -lfoB : lfoA
            accL += combsL[i].process(inL, lfo: lfoL)
            accR += combsR[i].process(inR, lfo: lfoR)
        }

        // 5. Series Schroeder all-pass diffusers for silky grain-free tail
        var diffL = accL
        var diffR = accR
        for i in 0..<allPassesL.count {
            diffL = allPassesL[i].process(diffL)
            diffR = allPassesR[i].process(diffR)
        }

        // 6. Subtle Mid/Side stereo widening on the late tail + soft ducking gain
        let mid = 0.5 * (diffL + diffR)
        let side = 0.5 * (diffL - diffR) * 1.18
        let lateL = (mid + side) * tankGain
        let lateR = (mid - side) * tankGain

        let outL = (lateL + erOutL * 0.26) * duckAtten
        let outR = (lateR + erOutR * 0.26) * duckAtten
        return (outL, outR)
    }
}

// MARK: - Post-Fader Warm BPM-Synced Stereo Echo Delay

final class StereoEchoDelay {
    private let bufferL: UnsafeMutablePointer<Float>
    private let bufferR: UnsafeMutablePointer<Float>
    private let capacity: Int
    private var writeIdx: Int = 0
    private var dampL: Float = 0
    private var dampR: Float = 0
    private let sampleRate: Float

    init(sampleRate: Double = 44100.0) {
        self.sampleRate = Float(sampleRate)
        self.capacity = max(1024, Int(sampleRate * 2.2)) // up to 2.2s delay
        self.bufferL = .allocate(capacity: capacity)
        self.bufferR = .allocate(capacity: capacity)
        self.bufferL.initialize(repeating: 0, count: capacity)
        self.bufferR.initialize(repeating: 0, count: capacity)
    }

    deinit {
        bufferL.deallocate()
        bufferR.deallocate()
    }

    func reset() {
        bufferL.initialize(repeating: 0, count: capacity)
        bufferR.initialize(repeating: 0, count: capacity)
        writeIdx = 0
        dampL = 0
        dampR = 0
    }

    @inline(__always)
    func process(sendLeft: Float, sendRight: Float, delaySeconds: Float, feedback: Float) -> (Float, Float) {
        let dSamples = min(capacity - 4, max(64, Int(delaySeconds * sampleRate)))
        var readIdx = writeIdx - dSamples
        if readIdx < 0 { readIdx += capacity }

        let delayedL = bufferL[readIdx]
        let delayedR = bufferR[readIdx]

        // Warm low-pass damping inside echo feedback loop (~5.5 kHz character)
        dampL = dampL * 0.42 + delayedL * 0.58
        dampR = dampR * 0.42 + delayedR * 0.58

        let fb = min(0.84, max(0.0, feedback))
        // Subtle stereo ping-pong warmth
        var nextL = sendLeft + (dampL * 0.85 + dampR * 0.15) * fb
        var nextR = sendRight + (dampR * 0.85 + dampL * 0.15) * fb
        if abs(nextL) < 1e-18 || !nextL.isFinite { nextL = 0 }
        if abs(nextR) < 1e-18 || !nextR.isFinite { nextR = 0 }

        bufferL[writeIdx] = nextL
        bufferR[writeIdx] = nextR
        writeIdx += 1
        if writeIdx >= capacity { writeIdx = 0 }

        return (dampL, dampR)
    }
}

// MARK: - On-Device AI Audio Quality Enhancer (Smart Mastering DSP)

/// Zero-allocation real-time mastering chain designed to restore clarity, punch,
/// air, and stereo width to compressed MP3s or mobile recordings without clipping.
/// Crossfades smoothly between dry and enhanced paths for click-free A/B toggling.
final class StereoMasterEnhancer {
    private var subHPF = BiquadFilter()
    private var lowPunch = BiquadFilter()
    private var mudCut = BiquadFilter()
    private var vocalPresence = BiquadFilter()
    private var airShelf = BiquadFilter()
    private var exciterHPF = BiquadFilter()

    private var smoothedMix: Float = 0.0
    private var envelope: Float = 0.0
    private let envAttack: Float
    private let envRelease: Float
    private let sampleRate: Float

    init(sampleRate: Double = 44100.0) {
        self.sampleRate = Float(sampleRate)
        self.envAttack = exp(-1.0 / Float(sampleRate * 0.004))
        self.envRelease = exp(-1.0 / Float(sampleRate * 0.095))

        // Studio mastering curve tuned for modern Arabic & Pop/EDM tracks
        subHPF.configureHighPass(cutoffHz: 30.0, sampleRate: self.sampleRate, q: 0.7071)
        lowPunch.configureLowShelf(freqHz: 85.0, gainDB: 2.6, sampleRate: self.sampleRate, slope: 0.75)
        mudCut.configurePeaking(freqHz: 340.0, gainDB: -1.7, q: 1.15, sampleRate: self.sampleRate)
        vocalPresence.configurePeaking(freqHz: 3200.0, gainDB: 2.3, q: 0.90, sampleRate: self.sampleRate)
        airShelf.configureHighShelf(freqHz: 10500.0, gainDB: 3.1, sampleRate: self.sampleRate, slope: 0.75)
        exciterHPF.configureHighPass(cutoffHz: 4600.0, sampleRate: self.sampleRate, q: 0.7071)
    }

    func reset() {
        subHPF.reset()
        lowPunch.reset()
        mudCut.reset()
        vocalPresence.reset()
        airShelf.reset()
        exciterHPF.reset()
        smoothedMix = 0.0
        envelope = 0.0
    }

    @inline(__always)
    func process(left: Float, right: Float, enabled: Bool, amount: Float) -> (Float, Float) {
        let targetMix: Float = enabled ? min(1.0, max(0.0, amount)) : 0.0
        smoothedMix += (targetMix - smoothedMix) * 0.0022 // ~10ms click-free fade

        if smoothedMix < 0.001 {
            return (left, right)
        }

        // 1. Clean sub-rumble & apply clarity mastering EQ curve
        let s0 = subHPF.process(left: left, right: right)
        let s1 = lowPunch.process(left: s0.0, right: s0.1)
        let s2 = mudCut.process(left: s1.0, right: s1.1)
        let s3 = vocalPresence.process(left: s2.0, right: s2.1)
        let s4 = airShelf.process(left: s3.0, right: s3.1)

        // 2. Subtle high-band harmonic exciter restores lost MP3 sheen & sparkle
        let hi = exciterHPF.process(left: s4.0, right: s4.1)
        let exL = tanh(hi.0 * 1.9) * 0.11
        let exR = tanh(hi.1 * 1.9) * 0.11
        var procL = s4.0 + exL
        var procR = s4.1 + exR

        // 3. Gentle Mid/Side stereo widening (preserves tight centered kick & vocal)
        let mid = 0.5 * (procL + procR)
        let side = 0.5 * (procL - procR) * 1.18
        procL = mid + side
        procR = mid - side

        // 4. Transparent RMS/peak glue compressor + makeup gain for fuller loudness
        let peak = max(abs(procL), abs(procR))
        if peak > envelope {
            envelope = envAttack * envelope + (1.0 - envAttack) * peak
        } else {
            envelope = envRelease * envelope + (1.0 - envRelease) * peak
        }

        let threshold: Float = 0.48
        var compGain: Float = 1.12 // subtle +1 dB clarity lift
        if envelope > threshold {
            let over = envelope / threshold
            compGain *= pow(over, -0.32) // gentle ~1.5:1 glue compression
        }

        let enhL = procL * compGain
        let enhR = procR * compGain

        // 5. Smooth wet/dry crossfade
        let outL = left + (enhL - left) * smoothedMix
        let outR = right + (enhR - right) * smoothedMix
        return (outL, outR)
    }
}

