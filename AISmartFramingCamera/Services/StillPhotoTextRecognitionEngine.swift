import CoreGraphics
import CoreML
import Foundation
import UIKit
import Vision
import os

// MARK: - Per-Photo OCR Session Cache (Instant 0ms Re-Open)

public final class StillPhotoTextSessionCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedDocument: StillPhotoTextDocument?
    private var cachedFingerprint: Int = 0

    public init() {}

    public func document(for fingerprint: Int) -> StillPhotoTextDocument? {
        lock.lock()
        defer { lock.unlock() }
        guard cachedFingerprint == fingerprint else { return nil }
        return cachedDocument
    }

    public func store(_ document: StillPhotoTextDocument, for fingerprint: Int) {
        lock.lock()
        defer { lock.unlock() }
        cachedDocument = document
        cachedFingerprint = fingerprint
    }

    public func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        cachedDocument = nil
        cachedFingerprint = 0
    }
}

// MARK: - Lazy-Loaded VietOCR CoreML Encoder + C++20 NEON Bahdanau GRU Decoder

final class VietOCRCoreMLRecognizer: @unchecked Sendable {
    static let shared = VietOCRCoreMLRecognizer()

    private let lock = NSLock()
    private var encoderModel: MLModel?
    private var decoderBlob: Data?
    private var vocabChars: [Character] = []
    private var didFailLoad: Bool = false
    private var memoryWarningObserver: NSObjectProtocol?

    private static let supportedWidths: [Int] = [64, 96, 128, 192, 256, 320, 384, 512]
    private static let imageHeight: Int = 32
    private static let minLoadHeadroomBytes: Int = 120_000_000

    private init() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.unload()
            }
        }
        CompositionMemoryBudget.registerCacheEvictor(id: "VietOCREncoder", priority: 15) {
            VietOCRCoreMLRecognizer.shared.unloadReturningWasLoaded()
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    @discardableResult
    func unloadReturningWasLoaded() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let hadLoaded = (encoderModel != nil || decoderBlob != nil)
        encoderModel = nil
        decoderBlob = nil
        return hadLoaded
    }

    func unload() {
        _ = unloadReturningWasLoaded()
    }

    private func locateResource(named name: String, withExtension ext: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext) {
            return url
        }
        if let envDir = ProcessInfo.processInfo.environment["AI_COMPOSE_RESOURCE_DIR"] {
            let url = URL(fileURLWithPath: envDir).appendingPathComponent("\(name).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    private func ensureLoadedLocked() -> (MLModel, Data, [Character])? {
        if let model = encoderModel, let blob = decoderBlob, !vocabChars.isEmpty {
            return (model, blob, vocabChars)
        }
        if didFailLoad { return nil }

        // Never risk Jetsam kill on constrained RAM devices
        let availableBytes = Int(os_proc_available_memory())
        if availableBytes > 0 && availableBytes < Self.minLoadHeadroomBytes {
            return nil
        }

        guard let encoderURL = locateResource(named: "VietOCREncoder", withExtension: "mlmodelc"),
              let decoderURL = locateResource(named: "VietOCRDecoder", withExtension: "bin"),
              let vocabURL = locateResource(named: "VietOCRVocab", withExtension: "json") else {
            didFailLoad = true
            return nil
        }

        do {
            let vocabData = try Data(contentsOf: vocabURL)
            struct VocabFile: Decodable {
                let vocabSize: Int
                let chars: String
            }
            let parsedVocab = try JSONDecoder().decode(VocabFile.self, from: vocabData)
            let chars = Array(parsedVocab.chars)
            guard parsedVocab.vocabSize == 233, chars.count == 229 else {
                didFailLoad = true
                return nil
            }

            let blob = try Data(contentsOf: decoderURL, options: [.mappedIfSafe])
            guard blob.count >= 32 else {
                didFailLoad = true
                return nil
            }

            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndNeuralEngine
            let model = try MLModel(contentsOf: encoderURL, configuration: config)

            self.encoderModel = model
            self.decoderBlob = blob
            self.vocabChars = chars
            return (model, blob, chars)
        } catch {
            // Do not permanently latch didFailLoad for transient runtime errors (e.g. backgrounded/ANE busy).
            return nil
        }
    }

    func recognize(
        rectifiedLuma: [UInt8],
        width: Int,
        height: Int
    ) -> (text: String, confidence: Float)? {
        guard width >= 8, height >= 8, rectifiedLuma.count >= width * height else { return nil }

        // Select smallest supported bucket width preserving aspect ratio at H=32
        let rawTargetW = Int(ceil(Double(Self.imageHeight * width) / Double(max(1, height))))
        let bucketW = Self.supportedWidths.first(where: { rawTargetW <= $0 }) ?? Self.supportedWidths.last ?? 512

        // Resize grayscale strip to (bucketW, 32) using high-quality CoreGraphics resampling
        guard let resizedLuma = Self.resizeGrayscale(
            src: rectifiedLuma,
            srcWidth: width,
            srcHeight: height,
            dstWidth: bucketW,
            dstHeight: Self.imageHeight
        ) else {
            return nil
        }

        // Build contiguous NCHW float32 [1, 3, 32, bucketW] in [0, 1] (matches VietOCR RGB/255.0)
        guard let inputArray = try? MLMultiArray(
            shape: [1, 3, NSNumber(value: Self.imageHeight), NSNumber(value: bucketW)],
            dataType: .float32
        ) else {
            return nil
        }

        let cStride = inputArray.strides.count >= 4 ? inputArray.strides[1].intValue : (Self.imageHeight * bucketW)
        let hStride = inputArray.strides.count >= 4 ? inputArray.strides[2].intValue : bucketW
        let wStride = inputArray.strides.count >= 4 ? inputArray.strides[3].intValue : 1
        guard cStride > 0, hStride > 0, wStride > 0 else { return nil }
        let dstFloat = inputArray.dataPointer.assumingMemoryBound(to: Float.self)
        let inv255: Float = 1.0 / 255.0
        for y in 0..<Self.imageHeight {
            let srcRow = y * bucketW
            let dstRow = y * hStride
            for x in 0..<bucketW {
                let v = Float(resizedLuma[srcRow + x]) * inv255
                let baseOff = dstRow + x * wStride
                dstFloat[baseOff] = v
                dstFloat[cStride + baseOff] = v
                dstFloat[2 * cStride + baseOff] = v
            }
        }

        // Acquire loaded model & serialize CoreML prediction cleanly
        lock.lock()
        guard let (model, blob, chars) = ensureLoadedLocked() else {
            lock.unlock()
            return nil
        }
        let predictionResult: MLFeatureProvider?
        do {
            let provider = try MLDictionaryFeatureProvider(dictionary: [
                "image": MLFeatureValue(multiArray: inputArray)
            ])
            predictionResult = try model.prediction(from: provider)
        } catch {
            predictionResult = nil
        }
        lock.unlock()

        guard let output = predictionResult,
              let encArray = output.featureValue(for: "encoder_outputs")?.multiArrayValue,
              let hidArray = output.featureValue(for: "init_hidden")?.multiArrayValue else {
            return nil
        }

        let srcLen = bucketW / 2
        let encDim = 512
        let hidDim = 256
        guard encArray.count >= srcLen * encDim, hidArray.count >= hidDim else {
            return nil
        }

        let encFlat = Self.extractContiguousFloat32(from: encArray, expectedCount: srcLen * encDim)
        let hidFlat = Self.extractContiguousFloat32(from: hidArray, expectedCount: hidDim)

        let maxSteps: Int32 = 96
        var outTokens = [Int32](repeating: 0, count: Int(maxSteps))
        var outCount: Int32 = 0
        var outConf: Float = 0

        let ok: Bool = blob.withUnsafeBytes { rawBlob in
            guard let basePtr = rawBlob.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return encFlat.withUnsafeBufferPointer { encBuf in
                hidFlat.withUnsafeBufferPointer { hidBuf in
                    outTokens.withUnsafeMutableBufferPointer { tokBuf in
                        guard let encP = encBuf.baseAddress,
                              let hidP = hidBuf.baseAddress,
                              let tokP = tokBuf.baseAddress else { return false }
                        return noc_vietocr_decode_greedy(
                            basePtr,
                            Int32(blob.count),
                            encP,
                            Int32(srcLen),
                            hidP,
                            maxSteps,
                            tokP,
                            &outCount,
                            &outConf
                        )
                    }
                }
            }
        }

        guard ok, outCount > 0 else { return nil }

        var decoded = ""
        decoded.reserveCapacity(Int(outCount))
        for i in 0..<Int(outCount) {
            let charIdx = Int(outTokens[i]) - 4
            if charIdx >= 0 && charIdx < chars.count {
                decoded.append(chars[charIdx])
            }
        }

        let cleaned = VietnamesePhoneticsAnalyzer.cleanLineWhitespace(decoded)
        guard !cleaned.isEmpty else { return nil }
        return (cleaned, outConf)
    }

    private static func resizeGrayscale(
        src: [UInt8],
        srcWidth: Int,
        srcHeight: Int,
        dstWidth: Int,
        dstHeight: Int
    ) -> [UInt8]? {
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let srcData = Data(src)
        guard let provider = CGDataProvider(data: srcData as CFData),
              let srcCG = CGImage(
                width: srcWidth,
                height: srcHeight,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: srcWidth,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }

        var dst = [UInt8](repeating: 255, count: dstWidth * dstHeight)
        let drew: Bool = dst.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: dstWidth,
                    height: dstHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: dstWidth,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(srcCG, in: CGRect(x: 0, y: 0, width: dstWidth, height: dstHeight))
            return true
        }
        return drew ? dst : nil
    }

    private static func extractContiguousFloat32(from array: MLMultiArray, expectedCount: Int) -> [Float] {
        // Fast path: packed row-major float32
        let shape = array.shape.map(\.intValue)
        let strides = array.strides.map(\.intValue)
        var isPacked = (array.dataType == .float32)
        if isPacked && !shape.isEmpty {
            var expectedStride = 1
            for dim in stride(from: shape.count - 1, through: 0, by: -1) {
                if strides[dim] != expectedStride {
                    isPacked = false
                    break
                }
                expectedStride *= max(1, shape[dim])
            }
        }
        if isPacked {
            let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
            return Array(UnsafeBufferPointer(start: ptr, count: expectedCount))
        }

        // Strided or FP16 fallback (handles CoreML padded row strides cleanly)
        var out = [Float](repeating: 0, count: expectedCount)
        if shape.count == 2 {
            let rows = shape[0]
            let cols = shape[1]
            let rStride = strides[0]
            let cStride = strides[1]
            if array.dataType == .float32 {
                let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
                var dstIdx = 0
                for r in 0..<rows {
                    let rowOff = r * rStride
                    for c in 0..<cols where dstIdx < expectedCount {
                        out[dstIdx] = ptr[rowOff + c * cStride]
                        dstIdx += 1
                    }
                }
                return out
            }
        }
        for i in 0..<expectedCount {
            out[i] = array[i].floatValue
        }
        return out
    }
}

// MARK: - 3-Tier Hybrid Vietnamese + English OCR Engine

public enum StillPhotoTextRecognitionEngine {

    private static let maxPassADimension: Int = 2560
    private static let maxHighResOpticalRescueLines: Int = 12
    private static let maxVietOCRNeuralRescueLines: Int = 8

    public static func clearCaches() {
        VietOCRCoreMLRecognizer.shared.unload()
    }

    public static func imageFingerprint(displayCG: CGImage, fullResCG: CGImage) -> Int {
        var hasher = Hasher()
        hasher.combine(ObjectIdentifier(displayCG))
        hasher.combine(ObjectIdentifier(fullResCG))
        hasher.combine(displayCG.width)
        hasher.combine(displayCG.height)
        hasher.combine(fullResCG.width)
        hasher.combine(fullResCG.height)
        return hasher.finalize()
    }

    /// Ultra-fast C++20 zero-heap text likelihood pre-screen (< 0.25ms) around a normalized touch point.
    /// Allows long-pressing directly on text to fall back into Text Selection Mode without hurting non-text photos.
    public static func hasLikelyTextNearTouch(
        displayCG: CGImage,
        normalizedTouchPoint: CGPoint
    ) -> Bool {
        let w = displayCG.width
        let h = displayCG.height
        guard w >= 32, h >= 32,
              normalizedTouchPoint.x.isFinite, normalizedTouchPoint.y.isFinite else { return false }

        let patchFraction: CGFloat = 0.24
        let cropW = max(48, min(w, Int(round(CGFloat(w) * patchFraction))))
        let cropH = max(48, min(h, Int(round(CGFloat(h) * patchFraction))))
        let clampedNX = max(0.0, min(1.0, normalizedTouchPoint.x))
        let clampedNY = max(0.0, min(1.0, normalizedTouchPoint.y))
        let cx = Int(round(clampedNX * CGFloat(w)))
        let cy = Int(round(clampedNY * CGFloat(h)))
        let x0 = max(0, min(w - cropW, cx - cropW / 2))
        let y0 = max(0, min(h - cropH, cy - cropH / 2))

        guard let cropped = displayCG.cropping(to: CGRect(x: x0, y: y0, width: cropW, height: cropH)) else {
            return false
        }

        let targetSide = 192
        var luma = [UInt8](repeating: 0, count: targetSide * targetSide)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let rendered: Bool = luma.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: targetSide,
                    height: targetSide,
                    bitsPerComponent: 8,
                    bytesPerRow: targetSide,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: targetSide, height: targetSide))
            return true
        }
        guard rendered else { return false }

        var score: Float = 0
        let likely: Bool = luma.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return false }
            return noc_ocr_estimate_text_likelihood_luma(
                ptr,
                Int32(targetSide),
                Int32(targetSide),
                Int32(targetSide),
                &score
            )
        }
        return likely
    }

    /// Executes full 3-tier hybrid OCR:
    /// Pass A: Apple Vision Rev3 (`vi-VN`, `en-US`, `.accurate`, word boxes)
    /// Pass B: 48MP C++20 NEON optical line restoration (homography deskew + shadow removal + dark-mode invert)
    /// Pass C: Selective VietOCR ANE CoreML Encoder + C++20 NEON Bahdanau GRU Decoder
    /// Final: Phonotactic ensemble arbitration + XY-Cut / tabular layout reconstruction + VN smart entities.
    public static func recognizeDocument(
        displayCG: CGImage,
        fullResCG: CGImage,
        sessionCache: StillPhotoTextSessionCache? = nil
    ) -> StillPhotoTextDocument {
        let fingerprint = imageFingerprint(displayCG: displayCG, fullResCG: fullResCG)
        if let cached = sessionCache?.document(for: fingerprint) {
            return cached
        }

        let startTime = CFAbsoluteTimeGetCurrent()
        let span = CameraLogger.beginTrace(
            "STILL_OCR_HYBRID_START",
            detail: "disp=\(displayCG.width)x\(displayCG.height) full=\(fullResCG.width)x\(fullResCG.height)",
            category: .capture
        )

        // Pass A: choose sharp working CGImage (up to 2560px long edge for crisp diacritics without 48MP Vision stalls)
        let passAImage = preparePassAImage(displayCG: displayCG, fullResCG: fullResCG)
        let passAObservations = runVisionFullPagePassA(on: passAImage)

        guard !passAObservations.isEmpty else {
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0
            let emptyDoc = StillPhotoTextDocument(
                blocks: [],
                lines: [],
                allWords: [],
                fullText: "",
                smartEntities: [],
                processingMilliseconds: elapsedMs,
                usedHighResRescueCount: 0,
                usedVietOCRRescueCount: 0
            )
            sessionCache?.store(emptyDoc, for: fingerprint)
            CameraLogger.endTrace(span, detail: "lines=0 ms=\(Int(elapsedMs))")
            return emptyDoc
        }

        // Convert Pass A observations into working line records
        struct WorkingLine {
            let quad: StillPhotoTextQuad
            let passATopText: String
            let passATopConfidence: Float
            let passASecondaryCandidates: [(String, Float)]
            let passAWords: [(text: String, quad: StillPhotoTextQuad, confidence: Float)]
            let assessment: VietnamesePhoneticsAnalyzer.LineAssessment
            let priorityScore: Float
        }

        let fullResHasMoreDetail = max(fullResCG.width, fullResCG.height) > Int(Double(max(passAImage.width, passAImage.height)) * 1.25)

        let workingLines: [WorkingLine] = passAObservations.compactMap { obs in
            let cands = obs.topCandidates(3)
            guard let top = cands.first else { return nil }
            let cleanedTop = VietnamesePhoneticsAnalyzer.cleanLineWhitespace(top.string)
            guard !cleanedTop.isEmpty else { return nil }

            let lineQuad = StillPhotoTextQuad(
                topLeft: CGPoint(x: obs.topLeft.x, y: 1.0 - obs.topLeft.y),
                topRight: CGPoint(x: obs.topRight.x, y: 1.0 - obs.topRight.y),
                bottomRight: CGPoint(x: obs.bottomRight.x, y: 1.0 - obs.bottomRight.y),
                bottomLeft: CGPoint(x: obs.bottomLeft.x, y: 1.0 - obs.bottomLeft.y)
            )
            let wordBoxes = extractWordQuads(from: top, fallbackQuad: lineQuad)
            let secondary = cands.dropFirst().map { (VietnamesePhoneticsAnalyzer.cleanLineWhitespace($0.string), $0.confidence) }
            let assessment = VietnamesePhoneticsAnalyzer.assessLine(cleanedTop, ocrConfidence: top.confidence)

            let isSmallFinePrint = lineQuad.edgeHeight < 0.022 && fullResHasMoreDetail
            let isSkewed = abs(lineQuad.baselineAngleRadians) > 0.14
            var priority: Float = 0
            if assessment.impossibleVietnameseCount > 0 { priority += 3.0 }
            if assessment.suspiciousUnaccentedCount > 0 { priority += 1.8 }
            if top.confidence < 0.84 { priority += (1.0 - top.confidence) * 2.5 }
            if isSmallFinePrint { priority += 1.1 }
            if isSkewed { priority += 0.9 }

            return WorkingLine(
                quad: lineQuad,
                passATopText: cleanedTop,
                passATopConfidence: top.confidence,
                passASecondaryCandidates: secondary,
                passAWords: wordBoxes,
                assessment: assessment,
                priorityScore: priority
            )
        }

        // Select bounded top-K hard lines for Pass B (48MP C++20 optical rescue) & Pass C (VietOCR neural rescue)
        let rescueCandidateIndices = workingLines.enumerated()
            .filter { _, line in
                line.priorityScore >= 0.65 || line.assessment.needsNeuralRescue
            }
            .sorted { $0.element.priorityScore > $1.element.priorityScore }
            .prefix(maxHighResOpticalRescueLines)
            .map(\.offset)
        let rescueIndexSet = Set(rescueCandidateIndices)

        var highResUsed = 0
        var vietOCRUsed = 0
        var finalRawLines: [StillPhotoTextLayoutEngine.RawLineInput] = []
        finalRawLines.reserveCapacity(workingLines.count)

        for (idx, line) in workingLines.enumerated() {
            var candidates: [VietnamesePhoneticsAnalyzer.CandidateInput] = [
                .init(text: line.passATopText, confidence: line.passATopConfidence, source: .visionStandard)
            ]
            for sec in line.passASecondaryCandidates where !sec.0.isEmpty {
                candidates.append(.init(text: sec.0, confidence: sec.1 * 0.96, source: .visionStandard))
            }

            var wasDarkInverted = false

            if rescueIndexSet.contains(idx), !Task.isCancelled {
                if let rectified = extractAndRectifyLineFromFullRes(fullResCG: fullResCG, lineQuad: line.quad) {
                    wasDarkInverted = rectified.wasDarkInverted

                    // Pass B: Vision single-line re-OCR on 48MP optically restored strip
                    let preferNoLangCorrection = line.assessment.isCodeOrNumericDominant
                    if let restoredVision = runVisionSingleLinePassB(
                        rectifiedLuma: rectified.luma,
                        width: rectified.width,
                        height: rectified.height,
                        usesLanguageCorrection: !preferNoLangCorrection
                    ) {
                        candidates.append(.init(
                            text: restoredVision.text,
                            confidence: restoredVision.confidence,
                            source: .visionHighRes48MP
                        ))
                    }

                    // Pass C: VietOCR ANE CoreML + C++20 NEON Decoder for hard Vietnamese / inverted / curved lines
                    let currentBestPreNeural = VietnamesePhoneticsAnalyzer.chooseBestCandidate(from: candidates)
                    let preAssess = currentBestPreNeural.map {
                        VietnamesePhoneticsAnalyzer.assessLine($0.text, ocrConfidence: $0.confidence)
                    } ?? line.assessment

                    let shouldInvokeVietOCR = vietOCRUsed < maxVietOCRNeuralRescueLines
                        && !preAssess.isCodeOrNumericDominant
                        && (preAssess.needsNeuralRescue || wasDarkInverted || (currentBestPreNeural?.confidence ?? 0) < 0.86)

                    if shouldInvokeVietOCR {
                        if let neural = VietOCRCoreMLRecognizer.shared.recognize(
                            rectifiedLuma: rectified.luma,
                            width: rectified.width,
                            height: rectified.height
                        ) {
                            candidates.append(.init(
                                text: neural.text,
                                confidence: neural.confidence,
                                source: .vietOCRNeural
                            ))
                        }
                    }
                }
            }

            let winner = VietnamesePhoneticsAnalyzer.chooseBestCandidate(from: candidates)
                ?? .init(text: line.passATopText, confidence: line.passATopConfidence, source: .visionStandard)

            if winner.source == .visionHighRes48MP {
                highResUsed += 1
            } else if winner.source == .vietOCRNeural {
                vietOCRUsed += 1
            }

            // Preserve exact Vision per-word quads whenever token count aligns; otherwise project proportionally
            let finalWords: [(text: String, quad: StillPhotoTextQuad, confidence: Float)]
            let winnerTokens = winner.text.split(separator: " ").map(String.init)
            if winner.text == line.passATopText && !line.passAWords.isEmpty {
                finalWords = line.passAWords
            } else if winnerTokens.count == line.passAWords.count && !winnerTokens.isEmpty {
                finalWords = zip(winnerTokens, line.passAWords).map { tok, origWord in
                    (tok, origWord.quad, winner.confidence)
                }
            } else {
                finalWords = StillPhotoTextLayoutEngine.synthesizeWords(
                    for: winner.text,
                    in: line.quad,
                    confidence: winner.confidence
                )
            }

            finalRawLines.append(StillPhotoTextLayoutEngine.RawLineInput(
                text: winner.text,
                quad: line.quad,
                words: finalWords,
                confidence: winner.confidence,
                source: winner.source,
                wasDarkModeInverted: wasDarkInverted
            ))
        }

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0
        let document = StillPhotoTextLayoutEngine.buildDocument(
            from: finalRawLines,
            processingMilliseconds: elapsedMs,
            usedHighResRescueCount: highResUsed,
            usedVietOCRRescueCount: vietOCRUsed
        )

        sessionCache?.store(document, for: fingerprint)
        CameraLogger.endTrace(
            span,
            detail: "lines=\(document.lines.count) words=\(document.allWords.count) hiRes=\(highResUsed) vietOCR=\(vietOCRUsed) entities=\(document.smartEntities.count) ms=\(Int(elapsedMs))"
        )
        return document
    }

    // MARK: - Private Pipeline Helpers

    private static func preparePassAImage(displayCG: CGImage, fullResCG: CGImage) -> CGImage {
        let fullMax = max(fullResCG.width, fullResCG.height)
        if fullMax <= maxPassADimension {
            return fullResCG
        }
        let dispMax = max(displayCG.width, displayCG.height)
        if dispMax >= 1800 && dispMax <= maxPassADimension {
            return displayCG
        }

        let scale = CGFloat(maxPassADimension) / CGFloat(max(1, fullMax))
        let targetW = max(1, Int(round(CGFloat(fullResCG.width) * scale)))
        let targetH = max(1, Int(round(CGFloat(fullResCG.height) * scale)))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return displayCG
        }
        ctx.interpolationQuality = .high
        ctx.draw(fullResCG, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? displayCG
    }

    private static func runVisionFullPagePassA(on cgImage: CGImage) -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["vi-VN", "en-US"]
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.006

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            return request.results ?? []
        } catch {
            return []
        }
    }

    private static func extractWordQuads(
        from candidate: VNRecognizedText,
        fallbackQuad: StillPhotoTextQuad
    ) -> [(text: String, quad: StillPhotoTextQuad, confidence: Float)] {
        let raw = candidate.string
        guard !raw.isEmpty else { return [] }

        var results: [(String, StillPhotoTextQuad, Float)] = []
        var cursor = raw.startIndex

        while cursor < raw.endIndex {
            while cursor < raw.endIndex && raw[cursor].isWhitespace {
                cursor = raw.index(after: cursor)
            }
            guard cursor < raw.endIndex else { break }

            var end = cursor
            while end < raw.endIndex && !raw[end].isWhitespace {
                end = raw.index(after: end)
            }

            let range = cursor..<end
            let token = VietnamesePhoneticsAnalyzer.normalizeNFC(String(raw[range]))
            if !token.isEmpty {
                if let rectObs = try? candidate.boundingBox(for: range) {
                    let q = StillPhotoTextQuad(
                        topLeft: CGPoint(x: rectObs.topLeft.x, y: 1.0 - rectObs.topLeft.y),
                        topRight: CGPoint(x: rectObs.topRight.x, y: 1.0 - rectObs.topRight.y),
                        bottomRight: CGPoint(x: rectObs.bottomRight.x, y: 1.0 - rectObs.bottomRight.y),
                        bottomLeft: CGPoint(x: rectObs.bottomLeft.x, y: 1.0 - rectObs.bottomLeft.y)
                    )
                    results.append((token, q, candidate.confidence))
                }
            }
            cursor = end
        }

        if results.isEmpty {
            return StillPhotoTextLayoutEngine.synthesizeWords(
                for: VietnamesePhoneticsAnalyzer.cleanLineWhitespace(raw),
                in: fallbackQuad,
                confidence: candidate.confidence
            )
        }
        return results
    }

    private static func extractAndRectifyLineFromFullRes(
        fullResCG: CGImage,
        lineQuad: StillPhotoTextQuad
    ) -> (luma: [UInt8], width: Int, height: Int, wasDarkInverted: Bool)? {
        let imgW = CGFloat(fullResCG.width)
        let imgH = CGFloat(fullResCG.height)
        guard imgW >= 32, imgH >= 32 else { return nil }

        // Expand quad slightly vertically (20%) & horizontally (6%) to protect stacked Vietnamese diacritics
        func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        let tlPx = CGPoint(x: lineQuad.topLeft.x * imgW, y: lineQuad.topLeft.y * imgH)
        let trPx = CGPoint(x: lineQuad.topRight.x * imgW, y: lineQuad.topRight.y * imgH)
        let brPx = CGPoint(x: lineQuad.bottomRight.x * imgW, y: lineQuad.bottomRight.y * imgH)
        let blPx = CGPoint(x: lineQuad.bottomLeft.x * imgW, y: lineQuad.bottomLeft.y * imgH)

        let topMid = lerp(tlPx, trPx, 0.5)
        let botMid = lerp(blPx, brPx, 0.5)
        let upVec = CGPoint(x: (topMid.x - botMid.x) * 0.22, y: (topMid.y - botMid.y) * 0.22)
        let rightVec = CGPoint(x: (trPx.x - tlPx.x) * 0.04, y: (trPx.y - tlPx.y) * 0.04)

        let pTL = CGPoint(x: tlPx.x + upVec.x - rightVec.x, y: tlPx.y + upVec.y - rightVec.y)
        let pTR = CGPoint(x: trPx.x + upVec.x + rightVec.x, y: trPx.y + upVec.y + rightVec.y)
        let pBR = CGPoint(x: brPx.x - upVec.x + rightVec.x, y: brPx.y - upVec.y + rightVec.y)
        let pBL = CGPoint(x: blPx.x - upVec.x - rightVec.x, y: blPx.y - upVec.y - rightVec.y)
        guard pTL.x.isFinite, pTL.y.isFinite, pTR.x.isFinite, pTR.y.isFinite,
              pBR.x.isFinite, pBR.y.isFinite, pBL.x.isFinite, pBL.y.isFinite else { return nil }

        let rawMinX = min(min(pTL.x, pTR.x), min(pBR.x, pBL.x))
        let rawMinY = min(min(pTL.y, pTR.y), min(pBR.y, pBL.y))
        let rawMaxX = max(max(pTL.x, pTR.x), max(pBR.x, pBL.x))
        let rawMaxY = max(max(pTL.y, pTR.y), max(pBR.y, pBL.y))
        let minX = max(0, Int(floor(max(0, min(imgW, rawMinX)))) - 2)
        let minY = max(0, Int(floor(max(0, min(imgH, rawMinY)))) - 2)
        let maxX = min(fullResCG.width, Int(ceil(max(0, min(imgW, rawMaxX)))) + 2)
        let maxY = min(fullResCG.height, Int(ceil(max(0, min(imgH, rawMaxY)))) + 2)

        let cropW = maxX - minX
        let cropH = maxY - minY
        guard cropW >= 8, cropH >= 8 else { return nil }

        // Cap local crop patch so a giant full-frame diagonal line never allocates > 6MB
        let maxPatchSide = 1600
        let patchScale: CGFloat = (max(cropW, cropH) > maxPatchSide)
            ? (CGFloat(maxPatchSide) / CGFloat(max(cropW, cropH)))
            : 1.0
        let bufW = max(8, Int(round(CGFloat(cropW) * patchScale)))
        let bufH = max(8, Int(round(CGFloat(cropH) * patchScale)))

        guard let cropped = fullResCG.cropping(to: CGRect(x: minX, y: minY, width: cropW, height: cropH)) else {
            return nil
        }

        let rowBytes = bufW * 4
        var rgba = [UInt8](repeating: 0, count: bufH * rowBytes)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let rendered: Bool = rgba.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: bufW,
                    height: bufH,
                    bitsPerComponent: 8,
                    bytesPerRow: rowBytes,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: bufW, height: bufH))
            return true
        }
        guard rendered else { return nil }

        // Transform expanded corners into local patch pixel coordinates
        let quadLocal: [Float] = [
            Float((pTL.x - CGFloat(minX)) * patchScale), Float((pTL.y - CGFloat(minY)) * patchScale),
            Float((pTR.x - CGFloat(minX)) * patchScale), Float((pTR.y - CGFloat(minY)) * patchScale),
            Float((pBR.x - CGFloat(minX)) * patchScale), Float((pBR.y - CGFloat(minY)) * patchScale),
            Float((pBL.x - CGFloat(minX)) * patchScale), Float((pBL.y - CGFloat(minY)) * patchScale),
        ]

        let edgeW = max(8.0, hypot(pTR.x - pTL.x, pTR.y - pTL.y))
        let edgeH = max(8.0, hypot(pBL.x - pTL.x, pBL.y - pTL.y))
        let dstH = 64
        let dstW = max(64, min(1408, Int(round((edgeW / edgeH) * CGFloat(dstH)))))

        var dstLuma = [UInt8](repeating: 255, count: dstW * dstH)
        var wasInverted = false

        let ok: Bool = rgba.withUnsafeBufferPointer { srcBuf in
            quadLocal.withUnsafeBufferPointer { qBuf in
                dstLuma.withUnsafeMutableBufferPointer { dstBuf in
                    guard let sP = srcBuf.baseAddress,
                          let qP = qBuf.baseAddress,
                          let dP = dstBuf.baseAddress else { return false }
                    return noc_ocr_rectify_and_enhance_luma(
                        sP,
                        Int32(bufW),
                        Int32(bufH),
                        Int32(rowBytes),
                        false,
                        qP,
                        dP,
                        Int32(dstW),
                        Int32(dstH),
                        &wasInverted
                    )
                }
            }
        }

        guard ok else { return nil }
        return (dstLuma, dstW, dstH, wasInverted)
    }

    private static func runVisionSingleLinePassB(
        rectifiedLuma: [UInt8],
        width: Int,
        height: Int,
        usesLanguageCorrection: Bool
    ) -> (text: String, confidence: Float)? {
        // Add quiet white margin around rectified line strip so Vision never clips first/last letters
        let padX = 16
        let padY = 12
        let outW = width + padX * 2
        let outH = height + padY * 2
        var padded = [UInt8](repeating: 244, count: outW * outH)
        for y in 0..<height {
            let srcOff = y * width
            let dstOff = (y + padY) * outW + padX
            padded.replaceSubrange(dstOff..<(dstOff + width), with: rectifiedLuma[srcOff..<(srcOff + width)])
        }

        let data = Data(padded)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let provider = CGDataProvider(data: data as CFData),
              let stripCG = CGImage(
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: outW,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }

        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["vi-VN", "en-US"]
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = usesLanguageCorrection
        request.minimumTextHeight = 0.05

        let handler = VNImageRequestHandler(cgImage: stripCG, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observations = request.results,
              !observations.isEmpty else {
            return nil
        }

        // Sort left-to-right if Vision split the single strip into fragments
        let sorted = observations.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        var pieces: [String] = []
        var confSum: Float = 0
        for obs in sorted {
            if let top = obs.topCandidates(1).first {
                let s = VietnamesePhoneticsAnalyzer.cleanLineWhitespace(top.string)
                if !s.isEmpty {
                    pieces.append(s)
                    confSum += top.confidence
                }
            }
        }
        guard !pieces.isEmpty else { return nil }
        return (pieces.joined(separator: " "), confSum / Float(pieces.count))
    }
}
