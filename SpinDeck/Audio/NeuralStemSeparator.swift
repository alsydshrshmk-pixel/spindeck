import Accelerate
import CoreML
import Foundation

struct SeparatedStemsResult: Sendable {
    let model: StemModelOption
    let vocalsLeftURL: URL
    let vocalsRightURL: URL
    let instLeftURL: URL
    let instRightURL: URL
}

/// On-device AI Vocal / Instrumental Stem Separator supporting BOTH high-res UVR MDX-Net CoreML models:
/// - `UVR-MDX-NET-Voc_FT` (~32 MB, MIT): predicts VOCALS (`inst = mix - out`)
/// - `UVR-MDX-NET-Inst_HQ_3` (~32 MB, MIT): predicts INSTRUMENTAL (`vocals = mix - out`)
///
/// Uses `vDSP_DFT_zrop_CreateSetup` (supports non-power-of-2 length `n_fft = 6144 = 3 * 2^11`),
/// 25% overlap with raised-cosine crossfade, stride-safe Float16 packing, and optional UVR shift-trick denoise.
final class NeuralStemSeparator {
    static let shared = NeuralStemSeparator()

    private var cachedModels: [StemModelOption: MLModel] = [:]
    private let modelLock = NSLock()

    private init() {}

    func isModelAvailable(_ option: StemModelOption) -> Bool {
        locateModelURL(for: option) != nil
    }

    var availableModels: [StemModelOption] {
        StemModelOption.allCases.filter { isModelAvailable($0) }
    }

    private func locateModelURL(for option: StemModelOption) -> URL? {
        if let compiled = Bundle.main.url(forResource: option.rawValue, withExtension: "mlmodelc") {
            return compiled
        }
        if let pkg = Bundle.main.url(forResource: option.rawValue, withExtension: "mlpackage") {
            return pkg
        }
        return nil
    }

    private func loadModel(for option: StemModelOption) throws -> MLModel {
        modelLock.lock()
        defer { modelLock.unlock() }

        if let existing = cachedModels[option] {
            return existing
        }

        guard let url = locateModelURL(for: option) else {
            throw NSError(
                domain: "SpinDeckAI",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "AI model \(option.shortName) (\(option.rawValue)) was not found inside the app bundle."]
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
        cachedModels[option] = model
        return model
    }

    static func stemsDirectory() throws -> URL {
        let dir = CacheManager.stemsDirectory
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func cacheURLs(for cacheKey: String, model: StemModelOption, denoise: Bool) throws -> SeparatedStemsResult {
        let dir = try Self.stemsDirectory()
        let rawKey = "\(cacheKey)_\(model.rawValue)_\(denoise ? "dn" : "std")"
        let safeKey = rawKey.replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "_", options: .regularExpression)
        return SeparatedStemsResult(
            model: model,
            vocalsLeftURL: dir.appendingPathComponent("\(safeKey)_vocL.f32"),
            vocalsRightURL: dir.appendingPathComponent("\(safeKey)_vocR.f32"),
            instLeftURL: dir.appendingPathComponent("\(safeKey)_instL.f32"),
            instRightURL: dir.appendingPathComponent("\(safeKey)_instR.f32")
        )
    }

    func cachedStemsIfExists(
        cacheKey: String,
        model: StemModelOption,
        denoise: Bool,
        onlyPrimaryStem: Bool = true
    ) -> SeparatedStemsResult? {
        guard let urls = try? cacheURLs(for: cacheKey, model: model, denoise: denoise) else { return nil }
        let fm = FileManager.default
        if onlyPrimaryStem {
            if model.outputsInstrumental {
                if fm.fileExists(atPath: urls.instLeftURL.path),
                   fm.fileExists(atPath: urls.instRightURL.path) {
                    return urls
                }
            } else {
                if fm.fileExists(atPath: urls.vocalsLeftURL.path),
                   fm.fileExists(atPath: urls.vocalsRightURL.path) {
                    return urls
                }
            }
            return nil
        }

        if fm.fileExists(atPath: urls.vocalsLeftURL.path),
           fm.fileExists(atPath: urls.vocalsRightURL.path),
           fm.fileExists(atPath: urls.instLeftURL.path),
           fm.fileExists(atPath: urls.instRightURL.path) {
            return urls
        }
        return nil
    }

    func separate(
        left: [Float],
        right: [Float],
        cacheKey: String,
        modelOption: StemModelOption,
        denoise: Bool,
        onlyPrimaryStem: Bool = true,
        protectedPaths: Set<String> = [],
        onProgress: @escaping @Sendable (Float) -> Void
    ) async throws -> SeparatedStemsResult {
        let urls = try cacheURLs(for: cacheKey, model: modelOption, denoise: denoise)
        if let existing = cachedStemsIfExists(cacheKey: cacheKey, model: modelOption, denoise: denoise, onlyPrimaryStem: onlyPrimaryStem) {
            onProgress(1.0)
            return existing
        }

        let model = try loadModel(for: modelOption)
        let nFFT = modelOption.nFFT        // 6144 = 3 * 2^11
        let halfN = modelOption.dimF       // 3072 (Nyquist dropped)
        let hop = modelOption.hop          // 1024
        let dimT = modelOption.dimT        // 256
        let chunkSamples = hop * (dimT - 1) // 261,120 samples (~5.92s @ 44.1kHz)

        let total = min(left.count, right.count)
        guard total > 0 else {
            throw NSError(
                domain: "SpinDeckAI",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Track has no audio frames to separate."]
            )
        }

        // vDSP_DFT_zrop supports non-power-of-2 length 6144 (3 * 2^11)!
        guard let forwardDFT = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(nFFT), .FORWARD),
              let inverseDFT = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(nFFT), .INVERSE) else {
            throw NSError(
                domain: "SpinDeckAI",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "Failed to initialize vDSP DFT setup for n_fft=\(nFFT)."]
            )
        }
        defer {
            vDSP_DFT_DestroySetup(forwardDFT)
            vDSP_DFT_DestroySetup(inverseDFT)
        }

        // Periodic Hann window (denominator = nFFT)
        var hannWindow = [Float](repeating: 0, count: nFFT)
        var winSq = [Float](repeating: 0, count: nFFT)
        for n in 0..<nFFT {
            let w = 0.5 * (1.0 - cos(2.0 * Float.pi * Float(n) / Float(nFFT)))
            hannWindow[n] = w
            winSq[n] = w * w
        }

        // 25% overlap with raised-cosine fade eliminates chunk seams completely
        let overlap = chunkSamples / 4
        let stride = chunkSamples - overlap
        let totalChunks = max(1, Int(ceil(Double(max(0, total - overlap)) / Double(stride))))

        var outPredL = [Float](repeating: 0, count: total)
        var outPredR = [Float](repeating: 0, count: total)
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

            // Normalize safely for fp16 input stability
            let normScale: Float = peak > 0.99 ? peak : 1.0
            if normScale > 1.0 {
                var inv = 1.0 / normScale
                vDSP_vsmul(cL, 1, &inv, &cL, 1, vDSP_Length(chunkSamples))
                vDSP_vsmul(cR, 1, &inv, &cR, 1, vDSP_Length(chunkSamples))
            }

            let (predChunkL, predChunkR) = try autoreleasepool {
                try self.runChunk(
                    left: cL,
                    right: cR,
                    nFFT: nFFT,
                    halfN: halfN,
                    hop: hop,
                    dimT: dimT,
                    chunkSamples: chunkSamples,
                    hannWindow: hannWindow,
                    winSq: winSq,
                    forwardDFT: forwardDFT,
                    inverseDFT: inverseDFT,
                    model: model,
                    inputArray: inputArray,
                    denoise: denoise
                )
            }

            // Smooth raised-cosine crossfade over 25% overlap region
            let fadeLen = min(overlap, validLen / 2)
            for i in 0..<validLen {
                var w: Float = 1.0
                if start > 0 && i < fadeLen {
                    let t = Float(i) / Float(max(1, fadeLen))
                    w = 0.5 * (1.0 - cos(Float.pi * t))
                } else if start + chunkSamples < total && i >= validLen - fadeLen {
                    let t = Float(validLen - 1 - i) / Float(max(1, fadeLen))
                    w = 0.5 * (1.0 - cos(Float.pi * t))
                }
                let idx = start + i
                outPredL[idx] += predChunkL[i] * normScale * w
                outPredR[idx] += predChunkR[i] * normScale * w
                outWeight[idx] += w
            }

            chunkIdx += 1
            onProgress(min(0.98, Float(chunkIdx) / Float(totalChunks)))

            if start + chunkSamples >= total { break }
            start += stride
        }

        // Save ONLY the optimal primary stem per model in Hybrid mode (cuts disk usage in HALF: ~170MB instead of ~340MB/song!)
        if onlyPrimaryStem {
            if modelOption.outputsInstrumental {
                var outInstL = [Float](repeating: 0, count: total)
                var outInstR = [Float](repeating: 0, count: total)
                for i in 0..<total {
                    let w = outWeight[i] > 1e-6 ? outWeight[i] : 1.0
                    outInstL[i] = max(-1.0, min(1.0, outPredL[i] / w))
                    outInstR[i] = max(-1.0, min(1.0, outPredR[i] / w))
                }
                try writeFloatArray(outInstL, to: urls.instLeftURL)
                try writeFloatArray(outInstR, to: urls.instRightURL)
                // Remove any legacy unused residual files if present
                try? FileManager.default.removeItem(at: urls.vocalsLeftURL)
                try? FileManager.default.removeItem(at: urls.vocalsRightURL)
            } else {
                var outVocL = [Float](repeating: 0, count: total)
                var outVocR = [Float](repeating: 0, count: total)
                for i in 0..<total {
                    let w = outWeight[i] > 1e-6 ? outWeight[i] : 1.0
                    outVocL[i] = max(-1.0, min(1.0, outPredL[i] / w))
                    outVocR[i] = max(-1.0, min(1.0, outPredR[i] / w))
                }
                try writeFloatArray(outVocL, to: urls.vocalsLeftURL)
                try writeFloatArray(outVocR, to: urls.vocalsRightURL)
                try? FileManager.default.removeItem(at: urls.instLeftURL)
                try? FileManager.default.removeItem(at: urls.instRightURL)
            }
        } else {
            var outVocL = [Float](repeating: 0, count: total)
            var outVocR = [Float](repeating: 0, count: total)
            var outInstL = [Float](repeating: 0, count: total)
            var outInstR = [Float](repeating: 0, count: total)

            if modelOption.outputsInstrumental {
                for i in 0..<total {
                    let w = outWeight[i] > 1e-6 ? outWeight[i] : 1.0
                    let iL = max(-1.0, min(1.0, outPredL[i] / w))
                    let iR = max(-1.0, min(1.0, outPredR[i] / w))
                    outInstL[i] = iL
                    outInstR[i] = iR
                    outVocL[i] = max(-1.0, min(1.0, left[i] - iL))
                    outVocR[i] = max(-1.0, min(1.0, right[i] - iR))
                }
            } else {
                for i in 0..<total {
                    let w = outWeight[i] > 1e-6 ? outWeight[i] : 1.0
                    let vL = max(-1.0, min(1.0, outPredL[i] / w))
                    let vR = max(-1.0, min(1.0, outPredR[i] / w))
                    outVocL[i] = vL
                    outVocR[i] = vR
                    outInstL[i] = max(-1.0, min(1.0, left[i] - vL))
                    outInstR[i] = max(-1.0, min(1.0, right[i] - vR))
                }
            }

            try writeFloatArray(outVocL, to: urls.vocalsLeftURL)
            try writeFloatArray(outVocR, to: urls.vocalsRightURL)
            try writeFloatArray(outInstL, to: urls.instLeftURL)
            try writeFloatArray(outInstR, to: urls.instRightURL)
        }

        // Enforce strict 350 MB LRU disk cap so AI stems never balloon to 5 GB
        var keep = protectedPaths
        keep.insert(urls.vocalsLeftURL.standardizedFileURL.path)
        keep.insert(urls.vocalsRightURL.standardizedFileURL.path)
        keep.insert(urls.instLeftURL.standardizedFileURL.path)
        keep.insert(urls.instRightURL.standardizedFileURL.path)
        CacheManager.enforceStemCacheLimit(maxBytes: CacheManager.maxStemCacheBytes, protectedPaths: keep)

        onProgress(1.0)
        return urls
    }

    private func runChunk(
        left: [Float],
        right: [Float],
        nFFT: Int,
        halfN: Int,
        hop: Int,
        dimT: Int,
        chunkSamples: Int,
        hannWindow: [Float],
        winSq: [Float],
        forwardDFT: vDSP_DFT_Setup,
        inverseDFT: vDSP_DFT_Setup,
        model: MLModel,
        inputArray: MLMultiArray,
        denoise: Bool
    ) throws -> ([Float], [Float]) {
        let pad = halfN
        let paddedLen = chunkSamples + nFFT

        var padL = reflectPad(left, pad: pad)
        var padR = reflectPad(right, pad: pad)

        // Separate input & output split buffers (vDSP_DFT_Execute requires non-aliased buffers!)
        var inReal = [Float](repeating: 0, count: halfN)
        var inImag = [Float](repeating: 0, count: halfN)
        var outReal = [Float](repeating: 0, count: halfN)
        var outImag = [Float](repeating: 0, count: halfN)
        var frameBuf = [Float](repeating: 0, count: nFFT)

        let inPtr = inputArray.dataPointer.bindMemory(to: Float16.self, capacity: inputArray.count)
        let inS1 = inputArray.strides[1].intValue
        let inS2 = inputArray.strides[2].intValue
        let inS3 = inputArray.strides[3].intValue

        // Forward STFT & pack [L_re, L_im, R_re, R_im]
        for ch in 0..<2 {
            let signal = ch == 0 ? padL : padR
            let planeRe = ch * 2
            let planeIm = ch * 2 + 1

            for t in 0..<dimT {
                let offset = t * hop
                signal.withUnsafeBufferPointer { sPtr in
                    hannWindow.withUnsafeBufferPointer { wPtr in
                        vDSP_vmul(sPtr.baseAddress! + offset, 1, wPtr.baseAddress!, 1, &frameBuf, 1, vDSP_Length(nFFT))
                    }
                }

                inReal.withUnsafeMutableBufferPointer { irPtr in
                    inImag.withUnsafeMutableBufferPointer { iiPtr in
                        var inSplit = DSPSplitComplex(realp: irPtr.baseAddress!, imagp: iiPtr.baseAddress!)
                        frameBuf.withUnsafeBufferPointer { fPtr in
                            fPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                                vDSP_ctoz(cPtr, 2, &inSplit, 1, vDSP_Length(halfN))
                            }
                        }

                        vDSP_DFT_Execute(forwardDFT, irPtr.baseAddress!, iiPtr.baseAddress!, &outReal, &outImag)

                        let baseRe = planeRe * inS1 + t * inS3
                        let baseIm = planeIm * inS1 + t * inS3
                        // vDSP_DFT_zrop scales forward output by 2.0 -> multiply by 0.5 to match torch.stft(normalized=False)
                        inPtr[baseRe] = Float16(outReal[0] * 0.5)
                        inPtr[baseIm] = 0
                        for bin in 1..<halfN {
                            inPtr[baseRe + bin * inS2] = Float16(outReal[bin] * 0.5)
                            inPtr[baseIm + bin * inS2] = Float16(outImag[bin] * 0.5)
                        }
                    }
                }
            }
        }

        // Run positive pass: model(x)
        let providerPos = try MLDictionaryFeatureProvider(dictionary: ["input": inputArray])
        let predPos = try model.prediction(from: providerPos)
        guard let outPos = predPos.featureValue(for: "output")?.multiArrayValue else {
            throw NSError(
                domain: "SpinDeckAI",
                code: -4,
                userInfo: [NSLocalizedDescriptionKey: "CoreML model did not return expected 'output' tensor."]
            )
        }

        let posPtr = outPos.dataPointer.bindMemory(to: Float16.self, capacity: outPos.count)
        let outS1 = outPos.strides[1].intValue
        let outS2 = outPos.strides[2].intValue
        let outS3 = outPos.strides[3].intValue

        // Optional UVR shift-trick denoise: 0.5 * model(x) - 0.5 * model(-x)
        // Reuses the already-computed STFT by simply negating the packed tensor!
        var negArrayRef: MLMultiArray?
        var negPtr: UnsafeMutablePointer<Float16>?
        var negS1 = outS1, negS2 = outS2, negS3 = outS3
        if denoise {
            let count = inputArray.count
            for i in 0..<count {
                inPtr[i] = -inPtr[i]
            }
            let providerNeg = try MLDictionaryFeatureProvider(dictionary: ["input": inputArray])
            let predNeg = try model.prediction(from: providerNeg)
            if let outNeg = predNeg.featureValue(for: "output")?.multiArrayValue {
                negArrayRef = outNeg
                negPtr = outNeg.dataPointer.bindMemory(to: Float16.self, capacity: outNeg.count)
                negS1 = outNeg.strides[1].intValue
                negS2 = outNeg.strides[2].intValue
                negS3 = outNeg.strides[3].intValue
            }
        }

        padL.removeAll(keepingCapacity: true)
        padR.removeAll(keepingCapacity: true)

        var outPaddedL = [Float](repeating: 0, count: paddedLen)
        var outPaddedR = [Float](repeating: 0, count: paddedLen)
        var winSum = [Float](repeating: 0, count: paddedLen)

        let invScale: Float = 1.0 / Float(nFFT)
        for ch in 0..<2 {
            let planeRe = ch * 2
            let planeIm = ch * 2 + 1

            for t in 0..<dimT {
                let baseRe = planeRe * outS1 + t * outS3
                let baseIm = planeIm * outS1 + t * outS3

                if let np = negPtr {
                    let nBaseRe = planeRe * negS1 + t * negS3
                    let nBaseIm = planeIm * negS1 + t * negS3
                    inReal[0] = 0.5 * (Float(posPtr[baseRe]) - Float(np[nBaseRe]))
                    inImag[0] = 0
                    for bin in 1..<halfN {
                        let pR = Float(posPtr[baseRe + bin * outS2])
                        let pI = Float(posPtr[baseIm + bin * outS2])
                        let nR = Float(np[nBaseRe + bin * negS2])
                        let nI = Float(np[nBaseIm + bin * negS2])
                        inReal[bin] = 0.5 * (pR - nR)
                        inImag[bin] = 0.5 * (pI - nI)
                    }
                } else {
                    inReal[0] = Float(posPtr[baseRe])
                    inImag[0] = 0
                    for bin in 1..<halfN {
                        inReal[bin] = Float(posPtr[baseRe + bin * outS2])
                        inImag[bin] = Float(posPtr[baseIm + bin * outS2])
                    }
                }

                // Inverse DFT (out-of-place)
                vDSP_DFT_Execute(inverseDFT, inReal, inImag, &outReal, &outImag)

                outReal.withUnsafeMutableBufferPointer { orPtr in
                    outImag.withUnsafeMutableBufferPointer { oiPtr in
                        var outSplit = DSPSplitComplex(realp: orPtr.baseAddress!, imagp: oiPtr.baseAddress!)
                        frameBuf.withUnsafeMutableBufferPointer { fPtr in
                            fPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                                vDSP_ztoc(&outSplit, 1, cPtr, 2, vDSP_Length(halfN))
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

        _ = negArrayRef // keep alive until loop finishes

        var resL = [Float](repeating: 0, count: chunkSamples)
        var resR = [Float](repeating: 0, count: chunkSamples)
        for i in 0..<chunkSamples {
            let ws = winSum[pad + i]
            let div = ws > 1e-8 ? ws : 1.0
            resL[i] = outPaddedL[pad + i] / div
            resR[i] = outPaddedR[pad + i] / div
        }
        return (resL, resR)
    }

    private func reflectPad(_ src: [Float], pad: Int) -> [Float] {
        let len = src.count
        var out = [Float](repeating: 0, count: len + pad * 2)
        guard len > 1 else { return out }
        for i in 0..<pad {
            let srcIdx = min(len - 1, abs(pad - i))
            out[i] = src[srcIdx]
        }
        for i in 0..<len {
            out[pad + i] = src[i]
        }
        for i in 0..<pad {
            let srcIdx = max(0, min(len - 1, len - 2 - i))
            out[pad + len + i] = src[srcIdx]
        }
        return out
    }

    private func writeFloatArray(_ array: [Float], to url: URL) throws {
        let data = array.withUnsafeBytes { Data($0) }
        try data.write(to: url, options: .atomic)
    }
}
