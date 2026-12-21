import Accelerate
import CoreML
import Foundation

struct SeparatedStemsResult: Sendable {
    let vocalsLeftURL: URL
    let vocalsRightURL: URL
    let instLeftURL: URL
    let instRightURL: URL
}

/// On-device AI Vocal / Instrumental Stem Separator powered by CoreML (`UVR_MDXNET_9482`, MIT)
/// on Apple Neural Engine / GPU / CPU with Accelerate/vDSP STFT & iSTFT.
///
/// Exact DSP contract for UVR_MDXNET_9482.mlpackage:
/// - n_fft = 4096, hop = 1024, dim_f = 2048 (Nyquist dropped), dim_t = 256
/// - periodic Hann window, center=True reflect padding, unnormalized STFT
/// - input/output: Float16 [1, 4, 2048, 256] planes [L_re, L_im, R_re, R_im]
/// - residual: instrumental = mix - vocals
final class NeuralStemSeparator {
    static let shared = NeuralStemSeparator()

    private let nFFT = 4096
    private let halfN = 2048 // dim_f (Nyquist dropped)
    private let hop = 1024
    private let dimT = 256
    private let chunkSamples = 1024 * 255 // 261,120 samples (~5.92s @ 44.1kHz)
    private let modelName = "UVR_MDXNET_9482"

    private let hannWindow: [Float]
    private var cachedModel: MLModel?
    private let modelLock = NSLock()

    private init() {
        var win = [Float](repeating: 0, count: 4096)
        // Periodic Hann window: 0.5 * (1 - cos(2*pi*n / N))
        for n in 0..<4096 {
            win[n] = 0.5 * (1.0 - cos(2.0 * Float.pi * Float(n) / 4096.0))
        }
        self.hannWindow = win
    }

    var isModelAvailable: Bool {
        locateModelURL() != nil
    }

    private func locateModelURL() -> URL? {
        if let compiled = Bundle.main.url(forResource: modelName, withExtension: "mlmodelc") {
            return compiled
        }
        if let pkg = Bundle.main.url(forResource: modelName, withExtension: "mlpackage") {
            return pkg
        }
        return nil
    }

    private func loadModel() throws -> MLModel {
        modelLock.lock()
        defer { modelLock.unlock() }

        if let existing = cachedModel {
            return existing
        }

        guard let url = locateModelURL() else {
            throw NSError(
                domain: "SpinDeckAI",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "AI model \(modelName) was not found inside the app bundle."]
            )
        }

        let compiledURL: URL
        if url.pathExtension == "mlmodelc" {
            compiledURL = url
        } else {
            compiledURL = try MLModel.compileModel(at: url)
        }

        let config = MLModelConfiguration()
        config.computeUnits = .all // Apple Neural Engine -> GPU -> CPU
        let model = try MLModel(contentsOf: compiledURL, configuration: config)
        cachedModel = model
        return model
    }

    static func stemsDirectory() throws -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("SpinDeckStems", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func separate(
        left: [Float],
        right: [Float],
        cacheKey: String,
        onProgress: @escaping @Sendable (Float) -> Void
    ) async throws -> SeparatedStemsResult {
        let dir = try Self.stemsDirectory()
        let safeKey = cacheKey.replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "_", options: .regularExpression)
        let vocLURL = dir.appendingPathComponent("\(safeKey)_vocL.f32")
        let vocRURL = dir.appendingPathComponent("\(safeKey)_vocR.f32")
        let instLURL = dir.appendingPathComponent("\(safeKey)_instL.f32")
        let instRURL = dir.appendingPathComponent("\(safeKey)_instR.f32")

        let fm = FileManager.default
        if fm.fileExists(atPath: vocLURL.path),
           fm.fileExists(atPath: vocRURL.path),
           fm.fileExists(atPath: instLURL.path),
           fm.fileExists(atPath: instRURL.path) {
            onProgress(1.0)
            return SeparatedStemsResult(
                vocalsLeftURL: vocLURL,
                vocalsRightURL: vocRURL,
                instLeftURL: instLURL,
                instRightURL: instRURL
            )
        }

        let model = try loadModel()
        let total = min(left.count, right.count)
        guard total > 0 else {
            throw NSError(
                domain: "SpinDeckAI",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Track has no audio frames to separate."]
            )
        }

        guard let fftSetup = vDSP_create_fftsetup(vDSP_Length(12), FFTRadix(kFFTRadix2)) else {
            throw NSError(
                domain: "SpinDeckAI",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "Failed to initialize vDSP FFT setup."]
            )
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        let overlap = chunkSamples / 10 // ~10% overlap
        let stride = chunkSamples - overlap
        let totalChunks = max(1, Int(ceil(Double(max(0, total - overlap)) / Double(stride))))

        var outVocL = [Float](repeating: 0, count: total)
        var outVocR = [Float](repeating: 0, count: total)
        var outWeight = [Float](repeating: 0, count: total)

        let inputArray = try MLMultiArray(
            shape: [1, 4, NSNumber(value: halfN), NSNumber(value: dimT)],
            dataType: .float16
        )

        var chunkIdx = 0
        var start = 0
        while start < total {
            try Task.checkCancellation()
            let validLen = min(chunkSamples, total - start)

            var cL = [Float](repeating: 0, count: chunkSamples)
            var cR = [Float](repeating: 0, count: chunkSamples)
            var peak: Float = 0

            for i in 0..<validLen {
                let l = left[start + i]
                let r = right[start + i]
                cL[i] = l
                cR[i] = r
                let a = max(abs(l), abs(r))
                if a > peak { peak = a }
            }

            // Keep input safely below fp16 ceiling
            let normScale: Float = peak > 0.99 ? peak : 1.0
            if normScale > 1.0 {
                let inv = 1.0 / normScale
                var scaleVal = inv
                vDSP_vsmul(cL, 1, &scaleVal, &cL, 1, vDSP_Length(chunkSamples))
                vDSP_vsmul(cR, 1, &scaleVal, &cR, 1, vDSP_Length(chunkSamples))
            }

            // Perform STFT -> pack -> CoreML MDX-Net prediction -> unpack -> iSTFT
            let (vocChunkL, vocChunkR) = try autoreleasepool {
                try self.runChunk(
                    left: cL,
                    right: cR,
                    model: model,
                    inputArray: inputArray,
                    fftSetup: fftSetup
                )
            }

            // Crossfade overlap-add across chunk boundaries
            let fadeLen = min(overlap, validLen / 2)
            for i in 0..<validLen {
                var w: Float = 1.0
                if start > 0 && i < fadeLen {
                    w = Float(i) / Float(max(1, fadeLen))
                } else if start + chunkSamples < total && i >= validLen - fadeLen {
                    w = Float(validLen - 1 - i) / Float(max(1, fadeLen))
                }
                let idx = start + i
                outVocL[idx] += vocChunkL[i] * normScale * w
                outVocR[idx] += vocChunkR[i] * normScale * w
                outWeight[idx] += w
            }

            chunkIdx += 1
            let progress = min(0.98, Float(chunkIdx) / Float(totalChunks))
            onProgress(progress)

            if start + chunkSamples >= total { break }
            start += stride
        }

        // Normalize overlap weights and compute exact residual: instrumental = mix - vocals
        var instL = [Float](repeating: 0, count: total)
        var instR = [Float](repeating: 0, count: total)
        for i in 0..<total {
            let w = outWeight[i] > 1e-6 ? outWeight[i] : 1.0
            let vL = max(-1.0, min(1.0, outVocL[i] / w))
            let vR = max(-1.0, min(1.0, outVocR[i] / w))
            outVocL[i] = vL
            outVocR[i] = vR
            instL[i] = max(-1.0, min(1.0, left[i] - vL))
            instR[i] = max(-1.0, min(1.0, right[i] - vR))
        }

        // Persist planar Float32 stem tracks to cache for memory-mapped playback
        try writeFloatArray(outVocL, to: vocLURL)
        try writeFloatArray(outVocR, to: vocRURL)
        try writeFloatArray(instL, to: instLURL)
        try writeFloatArray(instR, to: instRURL)

        onProgress(1.0)
        return SeparatedStemsResult(
            vocalsLeftURL: vocLURL,
            vocalsRightURL: vocRURL,
            instLeftURL: instLURL,
            instRightURL: instRURL
        )
    }

    private func runChunk(
        left: [Float],
        right: [Float],
        model: MLModel,
        inputArray: MLMultiArray,
        fftSetup: FFTSetup
    ) throws -> ([Float], [Float]) {
        let pad = halfN // 2048
        let paddedLen = chunkSamples + nFFT

        var padL = reflectPad(left, pad: pad)
        var padR = reflectPad(right, pad: pad)

        // Reuse split buffers across frames
        var realBuf = [Float](repeating: 0, count: halfN)
        var imagBuf = [Float](repeating: 0, count: halfN)
        var frameBuf = [Float](repeating: 0, count: nFFT)

        let inPtr = inputArray.dataPointer.bindMemory(to: Float16.self, capacity: inputArray.count)
        let inS1 = inputArray.strides[1].intValue // plane stride
        let inS2 = inputArray.strides[2].intValue // bin stride
        let inS3 = inputArray.strides[3].intValue // frame stride

        // Forward STFT & pack [L_re, L_im, R_re, R_im]
        for ch in 0..<2 {
            let signal = ch == 0 ? padL : padR
            let planeRe = ch * 2
            let planeIm = ch * 2 + 1

            for t in 0..<dimT {
                let offset = t * hop
                // Apply periodic Hann window
                signal.withUnsafeBufferPointer { sPtr in
                    hannWindow.withUnsafeBufferPointer { wPtr in
                        vDSP_vmul(sPtr.baseAddress! + offset, 1, wPtr.baseAddress!, 1, &frameBuf, 1, vDSP_Length(nFFT))
                    }
                }

                realBuf.withUnsafeMutableBufferPointer { rPtr in
                    imagBuf.withUnsafeMutableBufferPointer { iPtr in
                        var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                        frameBuf.withUnsafeBufferPointer { fPtr in
                            fPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                                vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfN))
                            }
                        }
                        vDSP_fft_zrip(fftSetup, &split, 1, vDSP_Length(12), FFTDirection(FFT_FORWARD))

                        let baseRe = planeRe * inS1 + t * inS3
                        let baseIm = planeIm * inS1 + t * inS3
                        // vDSP_fft_zrip scales by 2.0; multiply by 0.5 to match torch.stft(normalized=False)
                        inPtr[baseRe] = Float16(rPtr[0] * 0.5)
                        inPtr[baseIm] = 0
                        for bin in 1..<halfN {
                            let idxRe = baseRe + bin * inS2
                            let idxIm = baseIm + bin * inS2
                            inPtr[idxRe] = Float16(rPtr[bin] * 0.5)
                            inPtr[idxIm] = Float16(iPtr[bin] * 0.5)
                        }
                    }
                }
            }
        }

        // Run CoreML Neural Network on ANE/GPU/CPU
        let provider = try MLDictionaryFeatureProvider(dictionary: ["input": inputArray])
        let prediction = try model.prediction(from: provider)
        guard let outputArray = prediction.featureValue(for: "output")?.multiArrayValue else {
            throw NSError(
                domain: "SpinDeckAI",
                code: -4,
                userInfo: [NSLocalizedDescriptionKey: "CoreML model did not return expected 'output' tensor."]
            )
        }

        let outPtr = outputArray.dataPointer.bindMemory(to: Float16.self, capacity: outputArray.count)
        let outS1 = outputArray.strides[1].intValue
        let outS2 = outputArray.strides[2].intValue
        let outS3 = outputArray.strides[3].intValue

        // Clear padL / padR to reuse as iSTFT overlap-add accumulators
        padL.removeAll(keepingCapacity: true)
        padR.removeAll(keepingCapacity: true)

        var outPaddedL = [Float](repeating: 0, count: paddedLen)
        var outPaddedR = [Float](repeating: 0, count: paddedLen)
        var winSum = [Float](repeating: 0, count: paddedLen)
        var winSq = [Float](repeating: 0, count: nFFT)
        for n in 0..<nFFT {
            let w = hannWindow[n]
            winSq[n] = w * w
        }

        let invScale: Float = 1.0 / Float(nFFT)
        for ch in 0..<2 {
            let planeRe = ch * 2
            let planeIm = ch * 2 + 1

            for t in 0..<dimT {
                let baseRe = planeRe * outS1 + t * outS3
                let baseIm = planeIm * outS1 + t * outS3

                realBuf[0] = Float(outPtr[baseRe])
                imagBuf[0] = 0 // Nyquist bin dropped -> 0
                for bin in 1..<halfN {
                    realBuf[bin] = Float(outPtr[baseRe + bin * outS2])
                    imagBuf[bin] = Float(outPtr[baseIm + bin * outS2])
                }

                realBuf.withUnsafeMutableBufferPointer { rPtr in
                    imagBuf.withUnsafeMutableBufferPointer { iPtr in
                        var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                        vDSP_fft_zrip(fftSetup, &split, 1, vDSP_Length(12), FFTDirection(FFT_INVERSE))
                        frameBuf.withUnsafeMutableBufferPointer { fPtr in
                            fPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                                vDSP_ztoc(&split, 1, cPtr, 2, vDSP_Length(halfN))
                            }
                        }
                    }
                }

                let offset = t * hop
                if ch == 0 {
                    for n in 0..<nFFT {
                        outPaddedL[offset + n] += frameBuf[n] * invScale * hannWindow[n]
                        winSum[offset + n] += winSq[n]
                    }
                } else {
                    for n in 0..<nFFT {
                        outPaddedR[offset + n] += frameBuf[n] * invScale * hannWindow[n]
                    }
                }
            }
        }

        var vocL = [Float](repeating: 0, count: chunkSamples)
        var vocR = [Float](repeating: 0, count: chunkSamples)
        for i in 0..<chunkSamples {
            let ws = winSum[pad + i]
            let div = ws > 1e-8 ? ws : 1.0
            vocL[i] = outPaddedL[pad + i] / div
            vocR[i] = outPaddedR[pad + i] / div
        }

        return (vocL, vocR)
    }

    private func reflectPad(_ src: [Float], pad: Int) -> [Float] {
        let len = src.count
        var out = [Float](repeating: 0, count: len + pad * 2)
        guard len > 1 else { return out }
        // Left reflect pad matching PyTorch F.pad(..., mode='reflect')
        for i in 0..<pad {
            let srcIdx = min(len - 1, abs(pad - i))
            out[i] = src[srcIdx]
        }
        // Center signal
        for i in 0..<len {
            out[pad + i] = src[i]
        }
        // Right reflect pad
        for i in 0..<pad {
            let raw = len - 2 - i
            let srcIdx = max(0, min(len - 1, raw))
            out[pad + len + i] = src[srcIdx]
        }
        return out
    }

    private func writeFloatArray(_ array: [Float], to url: URL) throws {
        let data = array.withUnsafeBytes { Data($0) }
        try data.write(to: url, options: .atomic)
    }
}
