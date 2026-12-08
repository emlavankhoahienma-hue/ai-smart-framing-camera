import Foundation
import CoreGraphics
import CoreImage
import CoreText
import CoreVideo
import ImageIO
import Vision
import Accelerate

/// Kết quả phân tích khuôn mặt & vùng trống siêu nhẹ (chạy trực tiếp bằng Apple Vision Neural Engine, 0 MB dung lượng phụ).
public struct PhotoboothSlotSemanticMap: Sendable {
    public struct FaceAnchors: Sendable {
        public let faceBoxInStrip: CGRect       // Tọa độ chuẩn hóa [0...1] trên toàn dải ảnh
        public let headCrown: CGPoint           // Trên đỉnh đầu (tai thỏ, tai mèo, vương miện)
        public let eyeBridge: CGPoint           // Sống mũi giữa 2 mắt (kính râm)
        public let leftTemple: CGPoint          // Kẹp tóc / thái dương trái
        public let rightTemple: CGPoint         // Kẹp tóc / thái dương phải
        public let leftCheek: CGPoint           // Gò má trái ngoài (dấu son, tim nhỏ, cherry)
        public let rightCheek: CGPoint          // Gò má phải ngoài
        public let leftShoulder: CGPoint        // Vai trái (cánh, gấu bông)
        public let rightShoulder: CGPoint       // Vai phải
        public let faceWidthInStrip: CGFloat    // Độ rộng khuôn mặt theo tỷ lệ chiều rộng dải ảnh
        public let rollDegrees: Double          // Góc nghiêng đầu thực tế (-38...38 độ)
        public let openSideIsRight: Bool        // Phía nào có khoảng trống rộng hơn trong khung
        public let interPupillaryDistancePx: CGFloat // Khoảng cách giữa 2 đồng tử trong không gian pixel dải ảnh
        public let yawDegrees: Double           // Góc xoay ngang đầu (độ, tuyệt đối để kiểm tra góc nghiêng mặt)
        public let confidence: Float            // Độ tin cậy kết hợp của khuôn mặt & landmarks [0...1]
        public let supportsHeadAndEyeProps: Bool // Cờ cho phép gắn kính / vương miện / tai nghe (yaw <= 35° & tin cậy cao)

        public init(
            faceBoxInStrip: CGRect,
            headCrown: CGPoint,
            eyeBridge: CGPoint,
            leftTemple: CGPoint,
            rightTemple: CGPoint,
            leftCheek: CGPoint,
            rightCheek: CGPoint,
            leftShoulder: CGPoint,
            rightShoulder: CGPoint,
            faceWidthInStrip: CGFloat,
            rollDegrees: Double,
            openSideIsRight: Bool,
            interPupillaryDistancePx: CGFloat = 0,
            yawDegrees: Double = 0,
            confidence: Float = 1.0,
            supportsHeadAndEyeProps: Bool = true
        ) {
            self.faceBoxInStrip = faceBoxInStrip
            self.headCrown = headCrown
            self.eyeBridge = eyeBridge
            self.leftTemple = leftTemple
            self.rightTemple = rightTemple
            self.leftCheek = leftCheek
            self.rightCheek = rightCheek
            self.leftShoulder = leftShoulder
            self.rightShoulder = rightShoulder
            self.faceWidthInStrip = faceWidthInStrip
            self.rollDegrees = rollDegrees
            self.openSideIsRight = openSideIsRight
            self.interPupillaryDistancePx = interPupillaryDistancePx
            self.yawDegrees = yawDegrees
            self.confidence = confidence
            self.supportsHeadAndEyeProps = supportsHeadAndEyeProps
        }
    }

    public let slotIndex: Int
    public let slotRectInStrip: CGRect
    public let faces: [FaceAnchors]
    public let safeCornersInStrip: [CGPoint]    // Các góc trống đã chấm điểm xa khuôn mặt nhất (không gian pixel)

    public init(
        slotIndex: Int,
        slotRectInStrip: CGRect,
        faces: [FaceAnchors],
        safeCornersInStrip: [CGPoint]
    ) {
        self.slotIndex = slotIndex
        self.slotRectInStrip = slotRectInStrip
        self.faces = faces
        self.safeCornersInStrip = safeCornersInStrip
    }
}

/// Bộ AI on-device cho Photobooth:
/// 1) Đánh giá chất lượng ảnh chụp (Vision Face Capture Quality + Eye Aspect Ratio + Smile + Frontal + Accelerate/vImage Laplacian & Sobel sharpness)
/// 2) Xếp hạng & gợi ý chọn N ảnh đẹp nhất trong kho ảnh (Take Pool) theo thứ tự thời gian tự nhiên
/// 3) Tách nền chủ thể & đổi phông Studio Hàn (VNGenerateForegroundInstanceMaskRequest + fallback PersonSegmentation + cache mask theo takeID)
/// 4) Định vị Sticker thông minh theo mốc khuôn mặt 2D chuẩn pixel & bố cục đối xứng 2 dải trên `.twin2x4`
public enum PhotoboothSmartPlacementEngine {

    // MARK: - Thread-Safe Shared Render Context & Bounded Foreground Mask Cache

    private struct SendableCGImage: @unchecked Sendable {
        let cgImage: CGImage
    }

    private final class BackdropRenderContext: @unchecked Sendable {
        let context: CIContext

        init() {
            let options: [CIContextOption: Any] = [
                .cacheIntermediates: false,
                .highQualityDownsample: true
            ]
            self.context = CIContext(options: options)
        }

        func clearCaches() {
            context.clearCaches()
        }
    }

    private final class BackdropMaskCache: @unchecked Sendable {
        private struct Entry {
            let maskCG: CGImage
            let sourceWidth: Int
            let sourceHeight: Int
        }

        private let lock = NSLock()
        private let maxEntries: Int
        private var storage: [UUID: Entry] = [:]
        private var lruOrder: [UUID] = []

        init(maxEntries: Int = 12) {
            self.maxEntries = max(1, maxEntries)
        }

        func mask(for takeID: UUID, expectedWidth: Int, expectedHeight: Int) -> CGImage? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = storage[takeID],
                  entry.sourceWidth == expectedWidth,
                  entry.sourceHeight == expectedHeight else {
                return nil
            }
            if let idx = lruOrder.firstIndex(of: takeID) {
                lruOrder.remove(at: idx)
            }
            lruOrder.append(takeID)
            return entry.maskCG
        }

        func store(_ maskCG: CGImage, for takeID: UUID, sourceWidth: Int, sourceHeight: Int) {
            lock.lock()
            defer { lock.unlock() }
            storage[takeID] = Entry(maskCG: maskCG, sourceWidth: sourceWidth, sourceHeight: sourceHeight)
            if let idx = lruOrder.firstIndex(of: takeID) {
                lruOrder.remove(at: idx)
            }
            lruOrder.append(takeID)
            while lruOrder.count > maxEntries {
                let evicted = lruOrder.removeFirst()
                storage.removeValue(forKey: evicted)
            }
        }

        func clear() {
            lock.lock()
            defer { lock.unlock() }
            storage.removeAll(keepingCapacity: false)
            lruOrder.removeAll(keepingCapacity: false)
        }
    }

    private static let sharedRenderContext = BackdropRenderContext()
    private static let backdropMaskCache = BackdropMaskCache(maxEntries: 12)

    // MARK: - 1. Đánh giá chất lượng ảnh on-device (Vision + Accelerate/vImage)

    public static func evaluateTakeQuality(image: CGImage) async -> PhotoboothTakeQualityScore {
        let box = SendableCGImage(cgImage: image)
        return await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                evaluateTakeQualitySync(cgImage: box.cgImage)
            }
        }.value
    }

    public static func rankAndSelectBestTakes(
        _ takes: [PhotoboothCaptureTake],
        count: Int
    ) async -> (scoresByTakeID: [UUID: PhotoboothTakeQualityScore], recommendedIDs: [UUID]) {
        guard !takes.isEmpty else {
            return ([:], [])
        }

        let targetCount = max(0, min(count, takes.count))
        var scoresByTakeID: [UUID: PhotoboothTakeQualityScore] = [:]
        scoresByTakeID.reserveCapacity(takes.count)

        var missingTakes: [(id: UUID, image: SendableCGImage)] = []
        for take in takes {
            if let existing = take.quality {
                scoresByTakeID[take.id] = existing
            } else {
                missingTakes.append((id: take.id, image: SendableCGImage(cgImage: take.originalImage)))
            }
        }

        // Chạy tuần tự trong một Task nền + autoreleasepool để tránh contention trên Vision/CoreML thread pool và giữ ổn định RAM
        let pendingTakes = missingTakes
        if !pendingTakes.isEmpty {
            let computedScores: [(UUID, PhotoboothTakeQualityScore)] = await Task.detached(priority: .userInitiated) {
                var results: [(UUID, PhotoboothTakeQualityScore)] = []
                results.reserveCapacity(pendingTakes.count)
                for item in pendingTakes {
                    if Task.isCancelled { break }
                    let score = autoreleasepool {
                        evaluateTakeQualitySync(cgImage: item.image.cgImage)
                    }
                    results.append((item.id, score))
                }
                return results
            }.value

            for (takeID, score) in computedScores {
                scoresByTakeID[takeID] = score
            }
        }

        guard targetCount > 0 else {
            return (scoresByTakeID, [])
        }

        struct RankedItem {
            let id: UUID
            let index: Int
            let capturedAt: Date
            let rankScore: Float
        }

        let ranked: [RankedItem] = takes.enumerated().map { idx, take in
            let score = scoresByTakeID[take.id] ?? PhotoboothTakeQualityScore(overallScore: 0.0)
            return RankedItem(
                id: take.id,
                index: idx,
                capturedAt: take.capturedAt,
                rankScore: selectionRankScore(for: score)
            )
        }

        let topSelected = ranked.sorted { lhs, rhs in
            if abs(lhs.rankScore - rhs.rankScore) > 1e-5 {
                return lhs.rankScore > rhs.rankScore
            }
            if lhs.capturedAt != rhs.capturedAt {
                return lhs.capturedAt < rhs.capturedAt
            }
            return lhs.index < rhs.index
        }.prefix(targetCount)

        // Trả về danh sách ID theo đúng thứ tự thời gian chụp tự nhiên
        let chronologicalIDs = topSelected.sorted { lhs, rhs in
            if lhs.capturedAt != rhs.capturedAt {
                return lhs.capturedAt < rhs.capturedAt
            }
            return lhs.index < rhs.index
        }.map(\.id)

        return (scoresByTakeID, chronologicalIDs)
    }

    // MARK: - 2. Đổi phông nền Studio Hàn on-device (Vision Foreground Mask + CIGuidedFilter + Buồng chụp AI + Cache theo takeID)

    public static func applyStudioBackdrop(
        to image: CGImage,
        takeID: UUID,
        backdrop: PhotoboothStudioBackdrop,
        backdropImageURL: URL? = nil
    ) async -> CGImage? {
        if backdrop == .original {
            return image
        }
        guard let backdropRGB = backdrop.backdropRGB else {
            return image
        }
        let imgBox = SendableCGImage(cgImage: image)
        let keyLightIntensity = backdrop.keyLightIntensity
        let lightWrapStrength = CGFloat(backdrop.lightWrapStrength)
        let bundledFilename = backdrop.bundledImageFilename
        let resolvedBackdropURL = backdropImageURL ?? resolveStudioBackdropFileURL(filename: bundledFilename)

        return await Task.detached(priority: .userInitiated) {
            let cg = imgBox.cgImage
            let w = cg.width
            let h = cg.height
            guard w >= 8, h >= 8 else { return nil }

            let maskCG: CGImage
            if let cached = backdropMaskCache.mask(for: takeID, expectedWidth: w, expectedHeight: h) {
                maskCG = cached
            } else if let extracted = extractForegroundMaskSync(cgImage: cg) {
                backdropMaskCache.store(extracted, for: takeID, sourceWidth: w, sourceHeight: h)
                maskCG = extracted
            } else {
                // Không thể tách chủ thể rõ ràng — trả về nil trung thực để UI thông báo cho người dùng
                return nil
            }

            let backdropPhotoCG: CGImage? = resolvedBackdropURL.flatMap { loadCGImageFromURL($0) }

            return compositeStudioBackdropSync(
                sourceCG: cg,
                maskCG: maskCG,
                backdropPhotoCG: backdropPhotoCG,
                backdropRGB: backdropRGB,
                keyLightIntensity: keyLightIntensity,
                lightWrapStrength: lightWrapStrength
            )
        }.value
    }

    private static func resolveStudioBackdropFileURL(filename: String?) -> URL? {
        guard let filename, !filename.isEmpty else { return nil }
        let normalized = filename.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let nsPath = normalized as NSString
        let subDir = nsPath.deletingLastPathComponent
        let leaf = nsPath.lastPathComponent as NSString
        let baseName = leaf.deletingPathExtension
        let ext = leaf.pathExtension

        var dirs: [String] = []
        if !subDir.isEmpty && subDir != "." {
            dirs.append("PhotoboothAssets/\(subDir)")
            dirs.append(subDir)
        } else {
            dirs.append("PhotoboothAssets/StudioBackdrops")
            dirs.append("StudioBackdrops")
        }
        dirs.append("PhotoboothAssets")

        for dir in dirs {
            if let found = Bundle.main.url(forResource: baseName, withExtension: ext, subdirectory: dir) {
                return found
            }
        }
        if let rootFound = Bundle.main.url(forResource: baseName, withExtension: ext) {
            return rootFound
        }
        if let resURL = Bundle.main.resourceURL {
            let direct = resURL.appendingPathComponent("PhotoboothAssets").appendingPathComponent(normalized)
            if FileManager.default.fileExists(atPath: direct.path) { return direct }
            let alt = resURL.appendingPathComponent(normalized)
            if FileManager.default.fileExists(atPath: alt.path) { return alt }
        }
        return nil
    }

    private static func loadCGImageFromURL(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    public static func clearBackdropMaskCache() {
        backdropMaskCache.clear()
        sharedRenderContext.clearCaches()
    }

    // MARK: - 3. Phân tích toàn bộ các khung ảnh (Vision Face Landmarks + Pixel-Space Negative Space)

    public static func analyzeSlots(
        slots: [PhotoboothSlotPhoto?],
        config: PhotoboothStripConfig
    ) async -> [PhotoboothSlotSemanticMap] {
        let canvasSize = config.layout.canvasSize
        let slotRects = config.layout.slotRects(in: canvasSize, marginScale: config.marginScale)
        let layout = config.layout

        struct SlotInput: @unchecked Sendable {
            let rectIndex: Int
            let photoIndex: Int
            let image: CGImage
            let isMirrored: Bool
            let cropOffsetX: CGFloat
            let cropOffsetY: CGFloat
            let zoomScale: CGFloat
            let rect: CGRect
        }

        var inputs: [SlotInput] = []
        inputs.reserveCapacity(slotRects.count)
        for rectIdx in 0..<slotRects.count {
            let photoIdx = layout.photoIndex(forRenderedRectIndex: rectIdx)
            if photoIdx < slots.count, let slot = slots[photoIdx] {
                inputs.append(
                    SlotInput(
                        rectIndex: rectIdx,
                        photoIndex: photoIdx,
                        image: slot.displayImage,
                        isMirrored: slot.isMirrored,
                        cropOffsetX: slot.cropOffsetX,
                        cropOffsetY: slot.cropOffsetY,
                        zoomScale: slot.zoomScale,
                        rect: slotRects[rectIdx]
                    )
                )
            }
        }

        let capturedInputs = inputs
        return await Task.detached(priority: .userInitiated) {
            var maps: [PhotoboothSlotSemanticMap] = []
            maps.reserveCapacity(capturedInputs.count)

            // Trên `.twin2x4`, cột phải (rectIndex 4..7) dùng y hệt ảnh cột trái (0..3) dịch +0.5X -> tránh chạy Vision 2 lần & bảo đảm đồng bộ tuyệt đối
            var twinLeftCacheByPhotoIndex: [Int: PhotoboothSlotSemanticMap] = [:]

            for item in capturedInputs {
                if Task.isCancelled { break }
                if layout == .twin2x4,
                   item.rect.midX >= canvasSize.width * 0.5,
                   let leftMap = twinLeftCacheByPhotoIndex[item.photoIndex] {
                    maps.append(translatedTwinRightMap(from: leftMap, newSlotIndex: item.rectIndex))
                    continue
                }

                let map = autoreleasepool {
                    analyzeSingleSlotSync(
                        slotIndex: item.rectIndex,
                        cgImage: item.image,
                        isMirrored: item.isMirrored,
                        cropOffsetX: item.cropOffsetX,
                        cropOffsetY: item.cropOffsetY,
                        zoomScale: item.zoomScale,
                        slotRect: item.rect,
                        canvasSize: canvasSize,
                        isTwinLayout: layout == .twin2x4
                    )
                }
                maps.append(map)

                if layout == .twin2x4, item.rect.midX < canvasSize.width * 0.5 {
                    twinLeftCacheByPhotoIndex[item.photoIndex] = map
                }
            }
            return maps
        }.value
    }

    // MARK: - 4. Tính vị trí chuẩn xác cho 1 Sticker khi người dùng chạm chọn

    public static func suggestPlacement(
        for asset: PhotoboothStickerAsset,
        maps: [PhotoboothSlotSemanticMap],
        existingStickers: [PlacedPhotoboothSticker],
        config: PhotoboothStripConfig
    ) -> PlacedPhotoboothSticker {
        let canvasSize = config.layout.canvasSize
        let preferredZone = effectiveAnchorZone(for: asset)
        let isTwin = (config.layout == .twin2x4)
        let restrictToLeftHalf = isTwin && !maps.isEmpty && maps.allSatisfy { $0.slotRectInStrip.midX < 0.5 }
        return suggestPlacementInternal(
            for: asset,
            preferredZone: preferredZone,
            maps: maps,
            allMapsForFaceCheck: maps,
            existingStickers: existingStickers,
            config: config,
            canvasSize: canvasSize,
            restrictToLeftHalf: restrictToLeftHalf,
            forAutoDecorate: false
        )
    }

    // MARK: - 5. Tự động trang trí trọn dải ảnh 1 chạm (Hỗ trợ cả 36 `pb_*` và 34 `pb_fluent_*` + đối xứng `.twin2x4`)

    public static func generateAutoDecoratedStickers(
        style: PhotoboothAutoDecorateStyle,
        maps: [PhotoboothSlotSemanticMap],
        availableAssets: [PhotoboothStickerAsset],
        config: PhotoboothStripConfig
    ) -> [PlacedPhotoboothSticker] {
        let chosenAssets = selectCuratedAssets(for: style, from: availableAssets)
        guard !chosenAssets.isEmpty else { return [] }

        let canvasSize = config.layout.canvasSize

        if config.layout == .twin2x4 {
            let leftMaps: [PhotoboothSlotSemanticMap] = {
                let directLeft = maps.filter { $0.slotRectInStrip.midX < 0.5 }
                if !directLeft.isEmpty {
                    return directLeft
                }
                return maps.map { map in
                    if map.slotRectInStrip.midX >= 0.5 {
                        return translatedMap(map, dxNorm: -0.5, newSlotIndex: map.slotIndex)
                    }
                    return map
                }
            }()

            let leftSlotCount = max(config.layout.slotCount, leftMaps.count)
            let pairTargetCount = min(chosenAssets.count, max(3, min(4, leftSlotCount)))
            var leftPlaced: [PlacedPhotoboothSticker] = []
            leftPlaced.reserveCapacity(pairTargetCount)

            for idx in 0..<pairTargetCount {
                let asset = chosenAssets[idx]
                let zone = effectiveAnchorZone(for: asset)
                let rotatedMaps = rotateMaps(leftMaps, shift: idx)
                let preferredMaps = rotatedMaps.isEmpty ? leftMaps : [rotatedMaps[0]]

                var candidate = suggestPlacementInternal(
                    for: asset,
                    preferredZone: zone,
                    maps: preferredMaps,
                    allMapsForFaceCheck: leftMaps,
                    existingStickers: leftPlaced,
                    config: config,
                    canvasSize: canvasSize,
                    restrictToLeftHalf: true,
                    forAutoDecorate: true
                )

                let candidatePt = CGPoint(x: candidate.normalizedX, y: candidate.normalizedY)
                if pixelOverlapPenalty(
                    candidateCenter: candidatePt,
                    candidateScale: candidate.scale,
                    existing: leftPlaced,
                    canvasSize: canvasSize
                ) > 0.30 {
                    candidate = suggestPlacementInternal(
                        for: asset,
                        preferredZone: zone,
                        maps: rotatedMaps,
                        allMapsForFaceCheck: leftMaps,
                        existingStickers: leftPlaced,
                        config: config,
                        canvasSize: canvasSize,
                        restrictToLeftHalf: true,
                        forAutoDecorate: true
                    )
                }

                let clampedLeftX = max(0.035, min(0.465, candidate.normalizedX))
                let leftSticker = PlacedPhotoboothSticker(
                    assetID: candidate.assetID,
                    assetSource: candidate.assetSource,
                    normalizedX: clampedLeftX,
                    normalizedY: max(0.035, min(0.965, candidate.normalizedY)),
                    scale: candidate.scale,
                    rotationDegrees: candidate.rotationDegrees,
                    opacity: candidate.opacity
                )
                leftPlaced.append(leftSticker)
            }

            var symmetricResult: [PlacedPhotoboothSticker] = []
            symmetricResult.reserveCapacity(leftPlaced.count * 2)
            for left in leftPlaced {
                symmetricResult.append(left)
                symmetricResult.append(
                    PlacedPhotoboothSticker(
                        assetID: left.assetID,
                        assetSource: left.assetSource,
                        normalizedX: max(0.535, min(0.965, left.normalizedX + 0.5)),
                        normalizedY: left.normalizedY,
                        scale: left.scale,
                        rotationDegrees: left.rotationDegrees,
                        opacity: left.opacity
                    )
                )
            }
            return symmetricResult
        }

        let renderedCount = max(config.layout.slotCount, maps.count)
        let targetCount = min(chosenAssets.count, max(2, min(6, renderedCount)))
        var placed: [PlacedPhotoboothSticker] = []
        placed.reserveCapacity(targetCount)

        for idx in 0..<targetCount {
            let asset = chosenAssets[idx]
            let zone = effectiveAnchorZone(for: asset)
            let rotatedMaps = rotateMaps(maps, shift: idx)
            let preferredMaps = rotatedMaps.isEmpty ? maps : [rotatedMaps[0]]

            var candidate = suggestPlacementInternal(
                for: asset,
                preferredZone: zone,
                maps: preferredMaps,
                allMapsForFaceCheck: maps,
                existingStickers: placed,
                config: config,
                canvasSize: canvasSize,
                restrictToLeftHalf: false,
                forAutoDecorate: true
            )

            let candidatePt = CGPoint(x: candidate.normalizedX, y: candidate.normalizedY)
            if pixelOverlapPenalty(
                candidateCenter: candidatePt,
                candidateScale: candidate.scale,
                existing: placed,
                canvasSize: canvasSize
            ) > 0.30 {
                candidate = suggestPlacementInternal(
                    for: asset,
                    preferredZone: zone,
                    maps: rotatedMaps,
                    allMapsForFaceCheck: maps,
                    existingStickers: placed,
                    config: config,
                    canvasSize: canvasSize,
                    restrictToLeftHalf: false,
                    forAutoDecorate: true
                )
            }
            placed.append(candidate)
        }

        return placed
    }

    // MARK: - Private Take Quality & Sharpness Implementation

    private static func evaluateTakeQualitySync(cgImage: CGImage) -> PhotoboothTakeQualityScore {
        let imgW = cgImage.width
        let imgH = cgImage.height
        guard imgW >= 8, imgH >= 8 else {
            return PhotoboothTakeQualityScore(
                overallScore: 0.0,
                faceQuality: 0.0,
                sharpnessScore: 0.0,
                eyeOpennessScore: 1.0,
                smileScore: 0.0,
                faceCount: 0,
                isBlinkSuspected: false,
                isBlurrySuspected: true,
                hintLabel: "Hơi mờ"
            )
        }

        let imageSize = CGSize(width: imgW, height: imgH)
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])

        let qualityRequest = VNDetectFaceCaptureQualityRequest()
        let landmarksRequest = VNDetectFaceLandmarksRequest()

        // Thực thi tách biệt trên cùng handler để một request lỗi không làm mất kết quả request kia
        try? handler.perform([qualityRequest])
        try? handler.perform([landmarksRequest])

        let qualityFaces = qualityRequest.results ?? []
        let landmarkFaces = (landmarksRequest.results ?? []).sorted {
            ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height)
        }

        let faceCount = max(landmarkFaces.count, qualityFaces.count)
        let primaryBoundingBox = landmarkFaces.first?.boundingBox ?? qualityFaces.max(by: {
            ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
        })?.boundingBox

        let sharpnessScore = computeSharpnessScore(in: cgImage, faceBoundingBox: primaryBoundingBox)
        let isBlurrySuspected = sharpnessScore < 0.34

        guard faceCount > 0 else {
            let overall = clampFloat(sharpnessScore * 0.85, min: 0.0, max: 1.0)
            let hint: String?
            if isBlurrySuspected {
                hint = "Hơi mờ"
            } else if overall >= 0.72 {
                hint = "Rõ nét"
            } else {
                hint = nil
            }
            return PhotoboothTakeQualityScore(
                overallScore: overall,
                faceQuality: 0.0,
                sharpnessScore: sharpnessScore,
                eyeOpennessScore: 1.0,
                smileScore: 0.0,
                faceCount: 0,
                isBlinkSuspected: false,
                isBlurrySuspected: isBlurrySuspected,
                hintLabel: hint
            )
        }

        // Lọc các khuôn mặt chính (diện tích >= 35% khuôn mặt lớn nhất, tối đa 4 người trong buồng chụp)
        let primaryFaces = Array(landmarkFaces.prefix(4))
        let maxFaceArea = max(0.0001, primaryFaces.first.map { $0.boundingBox.width * $0.boundingBox.height } ?? 0.0001)
        let significantFaces = primaryFaces.filter {
            ($0.boundingBox.width * $0.boundingBox.height) >= maxFaceArea * 0.35
        }

        var weightedQualitySum: Double = 0.0
        var weightedFrontalSum: Double = 0.0
        var areaWeightSum: Double = 0.0
        var smileSum: Double = 0.0
        var smileSamples = 0
        var minEyeOpenness: Float = 1.0
        var anyBlinkSuspected = false

        if !significantFaces.isEmpty {
            for face in significantFaces {
                let area = Double(max(0.0001, face.boundingBox.width * face.boundingBox.height))
                areaWeightSum += area

                let matchedQuality = bestMatchingFaceCaptureQuality(for: face.boundingBox, in: qualityFaces)
                    ?? face.faceCaptureQuality
                    ?? 0.55
                weightedQualitySum += Double(clampFloat(matchedQuality, min: 0.0, max: 1.0)) * area

                let frontal = computeFrontalScore(for: face)
                weightedFrontalSum += Double(frontal) * area

                let eyeEval = evaluateEyesAndSmile(for: face, imageSize: imageSize)
                if eyeEval.eyeOpenness < minEyeOpenness {
                    minEyeOpenness = eyeEval.eyeOpenness
                }
                if eyeEval.isBlinkSuspected {
                    anyBlinkSuspected = true
                }
                if let smile = eyeEval.smileScore {
                    smileSum += Double(smile)
                    smileSamples += 1
                }
            }
        } else {
            // Fallback khi chỉ có kết quả từ VNDetectFaceCaptureQualityRequest
            for qFace in qualityFaces.prefix(4) {
                let area = Double(max(0.0001, qFace.boundingBox.width * qFace.boundingBox.height))
                areaWeightSum += area
                let qVal = clampFloat(qFace.faceCaptureQuality ?? 0.55, min: 0.0, max: 1.0)
                weightedQualitySum += Double(qVal) * area
                weightedFrontalSum += Double(computeFrontalScore(for: qFace)) * area
            }
        }

        let avgFaceQuality = areaWeightSum > 0 ? clampFloat(Float(weightedQualitySum / areaWeightSum), min: 0.0, max: 1.0) : 0.55
        let avgFrontalScore = areaWeightSum > 0 ? clampFloat(Float(weightedFrontalSum / areaWeightSum), min: 0.0, max: 1.0) : 0.80
        let avgSmileScore = smileSamples > 0 ? clampFloat(Float(smileSum / Double(smileSamples)), min: 0.0, max: 1.0) : 0.0
        let eyeOpennessScore = clampFloat(minEyeOpenness, min: 0.0, max: 1.0)

        var overall = 0.32 * avgFaceQuality
            + 0.28 * sharpnessScore
            + 0.22 * eyeOpennessScore
            + 0.10 * avgFrontalScore
            + 0.08 * avgSmileScore

        if anyBlinkSuspected {
            overall *= 0.45
        }
        if isBlurrySuspected {
            overall *= 0.55
        }
        overall = clampFloat(overall, min: 0.0, max: 1.0)

        let hintLabel: String?
        if anyBlinkSuspected {
            hintLabel = "Nhắm mắt"
        } else if isBlurrySuspected {
            hintLabel = "Hơi mờ"
        } else if overall >= 0.72 {
            hintLabel = "Rõ nét"
        } else {
            hintLabel = nil
        }

        return PhotoboothTakeQualityScore(
            overallScore: overall,
            faceQuality: avgFaceQuality,
            sharpnessScore: sharpnessScore,
            eyeOpennessScore: eyeOpennessScore,
            smileScore: avgSmileScore,
            faceCount: faceCount,
            isBlinkSuspected: anyBlinkSuspected,
            isBlurrySuspected: isBlurrySuspected,
            hintLabel: hintLabel
        )
    }

    private static func bestMatchingFaceCaptureQuality(
        for targetBox: CGRect,
        in qualityFaces: [VNFaceObservation]
    ) -> Float? {
        var bestIoU: Double = 0.20
        var bestQuality: Float?
        for candidate in qualityFaces {
            let iou = rectIoU(targetBox, candidate.boundingBox)
            if iou > bestIoU, let q = candidate.faceCaptureQuality {
                bestIoU = iou
                bestQuality = q
            }
        }
        return bestQuality
    }

    private static func computeFrontalScore(for face: VNFaceObservation) -> Float {
        let yawDeg = abs((face.yaw?.doubleValue ?? 0.0) * 180.0 / .pi)
        var pitchDeg = 0.0
        if #available(iOS 15.0, macOS 12.0, *) {
            pitchDeg = abs((face.pitch?.doubleValue ?? 0.0) * 180.0 / .pi)
        }
        let rollDeg = abs((face.roll?.doubleValue ?? 0.0) * 180.0 / .pi)

        let yawScore = clampDouble(1.0 - max(0.0, yawDeg - 8.0) / 42.0, min: 0.0, max: 1.0)
        let pitchScore = clampDouble(1.0 - max(0.0, pitchDeg - 10.0) / 35.0, min: 0.0, max: 1.0)
        let rollScore = clampDouble(1.0 - max(0.0, rollDeg - 15.0) / 45.0, min: 0.0, max: 1.0)
        return Float(0.50 * yawScore + 0.30 * pitchScore + 0.20 * rollScore)
    }

    private static func evaluateEyesAndSmile(
        for face: VNFaceObservation,
        imageSize: CGSize
    ) -> (eyeOpenness: Float, isBlinkSuspected: Bool, smileScore: Float?) {
        guard let landmarks = face.landmarks else {
            return (0.85, false, nil)
        }

        let leftPts = landmarks.leftEye?.pointsInImage(imageSize: imageSize) ?? []
        let rightPts = landmarks.rightEye?.pointsInImage(imageSize: imageSize) ?? []

        let leftCenter = centroid(of: leftPts)
        let rightCenter = centroid(of: rightPts)

        // Tính trục ngang mắt (rx, ry) & trục đứng (ux, uy) trong hệ tọa độ ảnh Vision (+Y hướng lên trên)
        let rx: CGFloat
        let ry: CGFloat
        let ipdPx: CGFloat
        if let lc = leftCenter, let rc = rightCenter {
            let orderedL = lc.x <= rc.x ? lc : rc
            let orderedR = lc.x <= rc.x ? rc : lc
            let dx = orderedR.x - orderedL.x
            let dy = orderedR.y - orderedL.y
            let dist = hypot(dx, dy)
            if dist >= 4.0 {
                rx = dx / dist
                ry = dy / dist
                ipdPx = dist
            } else {
                rx = 1.0
                ry = 0.0
                ipdPx = max(12.0, face.boundingBox.width * imageSize.width * 0.44)
            }
        } else {
            let roll = CGFloat(face.roll?.doubleValue ?? 0.0)
            rx = cos(roll)
            ry = sin(roll)
            ipdPx = max(12.0, face.boundingBox.width * imageSize.width * 0.44)
        }
        let ux = -ry
        let uy = rx

        func eyeAspectRatio(_ pts: [CGPoint]) -> Double? {
            guard pts.count >= 4 else { return nil }
            var minU = CGFloat.greatestFiniteMagnitude
            var maxU = -CGFloat.greatestFiniteMagnitude
            var minV = CGFloat.greatestFiniteMagnitude
            var maxV = -CGFloat.greatestFiniteMagnitude
            for p in pts {
                let u = p.x * rx + p.y * ry
                let v = p.x * ux + p.y * uy
                if u < minU { minU = u }
                if u > maxU { maxU = u }
                if v < minV { minV = v }
                if v > maxV { maxV = v }
            }
            let width = maxU - minU
            let height = maxV - minV
            guard width >= 3.0 else { return nil }
            return Double(height / width)
        }

        let leftEAR = eyeAspectRatio(leftPts)
        let rightEAR = eyeAspectRatio(rightPts)
        let yawDeg = abs((face.yaw?.doubleValue ?? 0.0) * 180.0 / .pi)

        let eyeOpenness: Float
        let isBlinkSuspected: Bool
        if let lEAR = leftEAR, let rEAR = rightEAR {
            let minEAR = min(lEAR, rEAR)
            let maxEAR = max(lEAR, rEAR)
            let avgEAR = 0.5 * (lEAR + rEAR)
            // Phân biệt chớp mắt thật (cả 2 mắt khép) với tạo dáng nháy 1 mắt (1 mắt mở to >= 0.25)
            let isIntentionalWink = (maxEAR >= 0.25 && minEAR < 0.17)
            isBlinkSuspected = !isIntentionalWink && (avgEAR < 0.175 || (minEAR < 0.135 && maxEAR < 0.215))
            let effectiveEAR = isIntentionalWink
                ? (0.35 * minEAR + 0.65 * maxEAR)
                : (0.65 * minEAR + 0.35 * maxEAR)
            eyeOpenness = clampFloat(Float((effectiveEAR - 0.10) / 0.22), min: 0.0, max: 1.0)
        } else if let singleEAR = leftEAR ?? rightEAR {
            isBlinkSuspected = (yawDeg <= 40.0) && (singleEAR < 0.165)
            eyeOpenness = clampFloat(Float((singleEAR - 0.10) / 0.22), min: 0.0, max: 1.0)
        } else {
            isBlinkSuspected = false
            eyeOpenness = 0.85
        }

        // Chấm điểm nụ cười từ độ rộng khóe môi (`outerLips`) và độ nâng 2 khóe miệng so với tâm môi
        var smileScore: Float?
        if let lipsPts = landmarks.outerLips?.pointsInImage(imageSize: imageSize), lipsPts.count >= 6 {
            var projected: [(u: CGFloat, v: CGFloat)] = []
            projected.reserveCapacity(lipsPts.count)
            var minU = CGFloat.greatestFiniteMagnitude
            var maxU = -CGFloat.greatestFiniteMagnitude
            for p in lipsPts {
                let u = p.x * rx + p.y * ry
                let v = p.x * ux + p.y * uy
                projected.append((u: u, v: v))
                if u < minU { minU = u }
                if u > maxU { maxU = u }
            }
            let lipWidth = maxU - minU
            if lipWidth >= 4.0 {
                let widthToIPD = Double(lipWidth / max(1.0, ipdPx))
                let cornerBand = lipWidth * 0.14
                let midU = (minU + maxU) * 0.5
                let centerBand = lipWidth * 0.18

                var cornerVSum: CGFloat = 0
                var cornerCount = 0
                var centerVSum: CGFloat = 0
                var centerCount = 0
                for pt in projected {
                    if pt.u <= minU + cornerBand || pt.u >= maxU - cornerBand {
                        cornerVSum += pt.v
                        cornerCount += 1
                    }
                    if abs(pt.u - midU) <= centerBand {
                        centerVSum += pt.v
                        centerCount += 1
                    }
                }
                let cornerLift: Double
                if cornerCount > 0 && centerCount > 0 {
                    let avgCornerV = cornerVSum / CGFloat(cornerCount)
                    let avgCenterV = centerVSum / CGFloat(centerCount)
                    cornerLift = Double((avgCornerV - avgCenterV) / lipWidth)
                } else {
                    cornerLift = 0.0
                }

                let widthCue = clampDouble((widthToIPD - 0.72) / 0.32, min: 0.0, max: 1.0)
                let liftCue = clampDouble((cornerLift + 0.03) / 0.14, min: 0.0, max: 1.0)
                smileScore = clampFloat(Float(0.55 * widthCue + 0.45 * liftCue), min: 0.0, max: 1.0)
            }
        }

        return (eyeOpenness, isBlinkSuspected, smileScore)
    }

    /// Đo độ nét thực bằng Accelerate/vImage Laplacian + Sobel Tenengrad trên vùng khuôn mặt (hoặc 60% trung tâm khi không có mặt).
    private static func computeSharpnessScore(in cgImage: CGImage, faceBoundingBox: CGRect?) -> Float {
        let imgW = cgImage.width
        let imgH = cgImage.height
        guard imgW >= 8, imgH >= 8 else { return 0.0 }

        let fullBounds = CGRect(x: 0, y: 0, width: imgW, height: imgH)
        let cropRectTopLeft: CGRect
        if let bb = faceBoundingBox, bb.width > 0.02, bb.height > 0.02 {
            let padX = bb.width * 0.15
            let padY = bb.height * 0.15
            let vx0 = max(0.0, bb.minX - padX)
            let vx1 = min(1.0, bb.maxX + padX)
            let vy0 = max(0.0, bb.minY - padY)
            let vy1 = min(1.0, bb.maxY + padY)
            let x = floor(vx0 * CGFloat(imgW))
            let y = floor((1.0 - vy1) * CGFloat(imgH))
            let w = ceil((vx1 - vx0) * CGFloat(imgW))
            let h = ceil((vy1 - vy0) * CGFloat(imgH))
            cropRectTopLeft = CGRect(x: x, y: y, width: w, height: h).intersection(fullBounds)
        } else {
            let x = floor(CGFloat(imgW) * 0.20)
            let y = floor(CGFloat(imgH) * 0.20)
            let w = floor(CGFloat(imgW) * 0.60)
            let h = floor(CGFloat(imgH) * 0.60)
            cropRectTopLeft = CGRect(x: x, y: y, width: max(8.0, w), height: max(8.0, h)).intersection(fullBounds)
        }

        let roiCG: CGImage
        if cropRectTopLeft.width >= 8, cropRectTopLeft.height >= 8,
           let cropped = cgImage.cropping(to: cropRectTopLeft) {
            roiCG = cropped
        } else {
            roiCG = cgImage
        }

        // Giữ nguyên tỉ lệ pixel native tới 384px để giữ trung thực độ mờ quang học mà vẫn siêu nhanh (~<1ms)
        let maxWorkSide: CGFloat = 384.0
        let rawW = CGFloat(max(1, roiCG.width))
        let rawH = CGFloat(max(1, roiCG.height))
        let scale = min(1.0, maxWorkSide / max(rawW, rawH))
        let roiW = max(8, Int((rawW * scale).rounded()))
        let roiH = max(8, Int((rawH * scale).rounded()))
        let pixelCount = roiW * roiH

        let graySpace = CGColorSpaceCreateDeviceGray()
        var grayBytes = [UInt8](repeating: 0, count: pixelCount)
        let renderedGray: Bool = grayBytes.withUnsafeMutableBytes { rawBuf in
            guard let baseAddr = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: baseAddr,
                      width: roiW,
                      height: roiH,
                      bitsPerComponent: 8,
                      bytesPerRow: roiW,
                      space: graySpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(roiCG, in: CGRect(x: 0, y: 0, width: roiW, height: roiH))
            return true
        }
        guard renderedGray else { return 0.0 }

        var lumaFloat = [Float](repeating: 0, count: pixelCount)
        vDSP_vfltu8(grayBytes, 1, &lumaFloat, 1, vDSP_Length(pixelCount))

        var lapOut = [Float](repeating: 0, count: pixelCount)
        var sobelXOut = [Float](repeating: 0, count: pixelCount)
        var sobelYOut = [Float](repeating: 0, count: pixelCount)

        let lapKernel: [Float] = [
             0, -1,  0,
            -1,  4, -1,
             0, -1,  0
        ]
        let sobelXKernel: [Float] = [
            -1, 0, 1,
            -2, 0, 2,
            -1, 0, 1
        ]
        let sobelYKernel: [Float] = [
            -1, -2, -1,
             0,  0,  0,
             1,  2,  1
        ]

        let rowBytes = roiW * MemoryLayout<Float>.stride
        let flags = vImage_Flags(kvImageEdgeExtend)

        func convolve3x3(
            srcBuffer: vImage_Buffer,
            dstArray: inout [Float],
            kernel: [Float]
        ) -> Bool {
            dstArray.withUnsafeMutableBytes { dstRaw in
                guard let dstBase = dstRaw.baseAddress else { return false }
                let dstBuffer = vImage_Buffer(
                    data: dstBase,
                    height: vImagePixelCount(roiH),
                    width: vImagePixelCount(roiW),
                    rowBytes: rowBytes
                )
                return kernel.withUnsafeBufferPointer { kPtr in
                    guard let kBase = kPtr.baseAddress else { return false }
                    return withUnsafePointer(to: srcBuffer) { srcPtr in
                        withUnsafePointer(to: dstBuffer) { dstPtr in
                            let err = vImageConvolve_PlanarF(
                                srcPtr,
                                dstPtr,
                                nil,
                                vImagePixelCount(0),
                                vImagePixelCount(0),
                                kBase,
                                UInt32(3),
                                UInt32(3),
                                Float(0.0),
                                flags
                            )
                            return err == kvImageNoError
                        }
                    }
                }
            }
        }

        let convolvedOK: Bool = lumaFloat.withUnsafeMutableBytes { srcRaw in
            guard let srcBase = srcRaw.baseAddress else { return false }
            let srcBuffer = vImage_Buffer(
                data: srcBase,
                height: vImagePixelCount(roiH),
                width: vImagePixelCount(roiW),
                rowBytes: rowBytes
            )
            guard convolve3x3(srcBuffer: srcBuffer, dstArray: &lapOut, kernel: lapKernel),
                  convolve3x3(srcBuffer: srcBuffer, dstArray: &sobelXOut, kernel: sobelXKernel),
                  convolve3x3(srcBuffer: srcBuffer, dstArray: &sobelYOut, kernel: sobelYKernel) else {
                return false
            }
            return true
        }
        guard convolvedOK else { return 0.0 }

        let n = vDSP_Length(pixelCount)
        var lapMean: Float = 0.0
        var lapMeanSq: Float = 0.0
        vDSP_meanv(lapOut, 1, &lapMean, n)
        vDSP_measqv(lapOut, 1, &lapMeanSq, n)
        let lapVariance = max(Float(0.0), lapMeanSq - lapMean * lapMean)

        var gxMeanSq: Float = 0.0
        var gyMeanSq: Float = 0.0
        vDSP_measqv(sobelXOut, 1, &gxMeanSq, n)
        vDSP_measqv(sobelYOut, 1, &gyMeanSq, n)
        let sobelEnergy = max(Float(0.0), (gxMeanSq + gyMeanSq) / 16.0)

        let lapNorm = lapVariance / (lapVariance + 85.0)
        let sobelNorm = sobelEnergy / (sobelEnergy + 140.0)
        let combined = 0.65 * lapNorm + 0.35 * sobelNorm
        return clampFloat(combined.isFinite ? combined : 0.0, min: 0.0, max: 1.0)
    }

    private static func selectionRankScore(for score: PhotoboothTakeQualityScore) -> Float {
        var rank = score.overallScore
        if score.isBlinkSuspected {
            rank -= 0.35
        }
        if score.isBlurrySuspected {
            rank -= 0.25
        }
        rank += score.eyeOpennessScore * 0.04 + score.sharpnessScore * 0.03
        return rank
    }

    // MARK: - Private Studio Backdrop Segmentation & Straight-Alpha Compositing

    private static func extractForegroundMaskSync(cgImage: CGImage) -> CGImage? {
        let srcCI = CIImage(cgImage: cgImage)
        let srcExtent = srcCI.extent
        guard srcExtent.width >= 8, srcExtent.height >= 8 else { return nil }

        let ctx = sharedRenderContext.context
        let maskColorSpace = CGColorSpace(name: CGColorSpace.linearGray) ?? CGColorSpaceCreateDeviceGray()

        // 1. Ưu tiên VNGeneratePersonSegmentationRequest (.accurate): mô hình tách người & sợi tóc chuyên dụng của Apple
        // (không kéo nhầm rèm/ghế/đèn phòng ngủ vào tiền cảnh, giữ biên alpha tóc tự nhiên nhất cho Photobooth).
        if #available(iOS 15.0, macOS 12.0, *) {
            let handler = VNImageRequestHandler(ciImage: srcCI, orientation: .up, options: [.ciContext: ctx])
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .accurate
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            if (try? handler.perform([request])) != nil,
               let maskBuffer = request.results?.first?.pixelBuffer {
                let rawMaskCI = CIImage(cvPixelBuffer: maskBuffer, options: [.colorSpace: NSNull()])
                if let validMask = renderValidatedMaskCGImage(
                    from: rawMaskCI,
                    targetExtent: rawMaskCI.extent,
                    colorSpace: maskColorSpace,
                    context: ctx
                ) {
                    return validMask
                }
            }
        }

        // 2. Fallback: iOS 17+ / macOS 14+ VNGenerateForegroundInstanceMaskRequest khi ảnh chụp thú cưng / đồ vật (không có người)
        if #available(iOS 17.0, macOS 14.0, *) {
            let handler = VNImageRequestHandler(ciImage: srcCI, orientation: .up, options: [.ciContext: ctx])
            let request = VNGenerateForegroundInstanceMaskRequest()
            if (try? handler.perform([request])) != nil,
               let observation = request.results?.first,
               !observation.allInstances.isEmpty,
               let scaledMaskBuffer = try? observation.generateScaledMaskForImage(
                   forInstances: observation.allInstances,
                   from: handler
               ) {
                let rawMaskCI = CIImage(cvPixelBuffer: scaledMaskBuffer, options: [.colorSpace: NSNull()])
                if let validMask = renderValidatedMaskCGImage(
                    from: rawMaskCI,
                    targetExtent: srcExtent,
                    colorSpace: maskColorSpace,
                    context: ctx
                ) {
                    return validMask
                }
            }
        }

        return nil
    }

    private static func renderValidatedMaskCGImage(
        from rawMaskCI: CIImage,
        targetExtent: CGRect,
        colorSpace: CGColorSpace,
        context: CIContext
    ) -> CGImage? {
        let rawExtent = rawMaskCI.extent
        guard rawExtent.width > 0, rawExtent.height > 0 else { return nil }

        let sx = targetExtent.width / rawExtent.width
        let sy = targetExtent.height / rawExtent.height
        let alignedMask = rawMaskCI
            .transformed(by: CGAffineTransform(translationX: -rawExtent.minX, y: -rawExtent.minY))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .cropped(to: targetExtent)

        guard let maskCG = context.createCGImage(
            alignedMask,
            from: targetExtent,
            format: .L8,
            colorSpace: colorSpace
        ) else {
            return nil
        }

        let coverage = estimateMaskForegroundFraction(maskCG)
        guard coverage >= 0.008 else {
            return nil
        }
        return maskCG
    }

    private static func estimateMaskForegroundFraction(_ maskCG: CGImage) -> Double {
        let sampleW = 32
        let sampleH = 32
        var bytes = [UInt8](repeating: 0, count: sampleW * sampleH)
        let cs = CGColorSpaceCreateDeviceGray()
        let ok: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: sampleW,
                      height: sampleH,
                      bitsPerComponent: 8,
                      bytesPerRow: sampleW,
                      space: cs,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(maskCG, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
            return true
        }
        guard ok else { return 0.0 }
        var total = 0
        for byte in bytes {
            total += Int(byte)
        }
        return Double(total) / Double(sampleW * sampleH * 255)
    }

    private static func compositeStudioBackdropSync(
        sourceCG: CGImage,
        maskCG: CGImage,
        backdropPhotoCG: CGImage?,
        backdropRGB: (CGFloat, CGFloat, CGFloat),
        keyLightIntensity: CGFloat,
        lightWrapStrength: CGFloat
    ) -> CGImage? {
        let srcCI = CIImage(cgImage: sourceCG)
        let extent = srcCI.extent
        guard extent.width >= 8, extent.height >= 8 else { return nil }

        // 1. Matte thẳng (straight alpha tuyến tính) + TRUE CIGuidedFilter nâng phân giải theo ảnh gốc xóa răng cưa tuyệt đối
        let rawMaskCI = CIImage(cgImage: maskCG, options: [.colorSpace: NSNull()])
        let maskExtent = rawMaskCI.extent
        let normalizedRawMaskCI = rawMaskCI
            .transformed(by: CGAffineTransform(translationX: -maskExtent.minX, y: -maskExtent.minY))
            .cropped(to: CGRect(x: 0, y: 0, width: maskExtent.width, height: maskExtent.height))

        let sizeScale = min(1.8, max(0.35, min(extent.width, extent.height) / 640.0))

        // Nếu mask gốc có độ phân giải nhỏ hơn hoặc bằng ảnh thật, đưa trực tiếp vào CIGuidedFilter
        // để thuật toán guided upsampling bám chính xác từng sợi tóc và vai trên ảnh gốc!
        let guidedMaskCI: CIImage
        let maskFitsForGuided = (maskExtent.width <= extent.width + 0.5 && maskExtent.height <= extent.height + 0.5)
        if maskFitsForGuided, let guided = CIFilter(name: "CIGuidedFilter") {
            let radius = Float(max(3.0, min(8.0, 5.5 * sizeScale)))
            guided.setValue(normalizedRawMaskCI, forKey: kCIInputImageKey)
            guided.setValue(srcCI, forKey: "inputGuideImage")
            guided.setValue(radius, forKey: "inputRadius")
            guided.setValue(Float(0.004), forKey: "inputEpsilon")
            guidedMaskCI = guided.outputImage?.cropped(to: extent) ?? normalizedRawMaskCI
                .transformed(by: CGAffineTransform(scaleX: extent.width / max(1.0, maskExtent.width),
                                                   y: extent.height / max(1.0, maskExtent.height)))
                .cropped(to: extent)
        } else {
            guidedMaskCI = normalizedRawMaskCI
                .transformed(by: CGAffineTransform(scaleX: extent.width / max(1.0, maskExtent.width),
                                                   y: extent.height / max(1.0, maskExtent.height)))
                .cropped(to: extent)
        }

        // Gọt viền rất nhẹ (0.35px) + làm mượt 0.75px để không ăn mất tóc tơ mà vẫn sạch biên
        let erodeRadius = 0.35 * Double(min(1.2, sizeScale))
        let featherRadius = 0.75 * Double(min(1.2, sizeScale))

        let erodedMask = guidedMaskCI
            .clampedToExtent()
            .applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: erodeRadius])
            .cropped(to: extent)
        let refinedMask = erodedMask
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: featherRadius])
            .cropped(to: extent)

        // 2. Dựng phông nền Studio: ưu tiên ảnh buồng chụp AI thật (aspect-fill chuẩn tỷ lệ), fallback gradient softbox
        let backdropCI: CIImage
        if let photoCG = backdropPhotoCG {
            let rawBG = CIImage(cgImage: photoCG)
            let bgExt = rawBG.extent
            let sx = extent.width / max(1.0, bgExt.width)
            let sy = extent.height / max(1.0, bgExt.height)
            let fillScale = max(sx, sy)
            let scaledW = bgExt.width * fillScale
            let scaledH = bgExt.height * fillScale
            let ox = extent.minX + (extent.width - scaledW) * 0.5
            let oy = extent.minY + (extent.height - scaledH) * 0.5
            backdropCI = rawBG
                .transformed(by: CGAffineTransform(translationX: -bgExt.minX, y: -bgExt.minY))
                .transformed(by: CGAffineTransform(scaleX: fillScale, y: fillScale))
                .transformed(by: CGAffineTransform(translationX: ox, y: oy))
                .cropped(to: extent)
        } else {
            let baseR = max(0.0, min(1.0, backdropRGB.0))
            let baseG = max(0.0, min(1.0, backdropRGB.1))
            let baseB = max(0.0, min(1.0, backdropRGB.2))
            let keyStrength = max(0.0, min(1.0, keyLightIntensity))

            let lift = keyStrength * 0.42
            let keyR = min(1.0, baseR + (1.0 - baseR) * lift)
            let keyG = min(1.0, baseG + (1.0 - baseG) * lift)
            let keyB = min(1.0, baseB + (1.0 - baseB) * lift)

            let edgeFalloff = 1.0 - (0.09 + keyStrength * 0.18)
            let edgeR = max(0.0, baseR * edgeFalloff)
            let edgeG = max(0.0, baseG * edgeFalloff)
            let edgeB = max(0.0, baseB * edgeFalloff)

            if let radial = CIFilter(name: "CIRadialGradient") {
                let centerX = extent.minX + extent.width * 0.50
                let centerY = extent.minY + extent.height * (1.0 - 0.38)
                radial.setValue(CIVector(x: centerX, y: centerY), forKey: "inputCenter")
                radial.setValue(min(extent.width, extent.height) * 0.08, forKey: "inputRadius0")
                radial.setValue(hypot(extent.width * 0.62, extent.height * 0.68), forKey: "inputRadius1")
                radial.setValue(CIColor(red: keyR, green: keyG, blue: keyB, alpha: 1.0), forKey: "inputColor0")
                radial.setValue(CIColor(red: edgeR, green: edgeG, blue: edgeB, alpha: 1.0), forKey: "inputColor1")
                backdropCI = radial.outputImage?.cropped(to: extent)
                    ?? CIImage(color: CIColor(red: baseR, green: baseG, blue: baseB, alpha: 1.0)).cropped(to: extent)
            } else {
                backdropCI = CIImage(color: CIColor(red: baseR, green: baseG, blue: baseB, alpha: 1.0)).cropped(to: extent)
            }
        }

        // 3. Hòa sáng viền Studio Light-Wrap nhẹ lên mép tóc/vai để chủ thể ăn khớp ánh đèn buồng chụp tự nhiên
        let fgForComposite: CIImage
        let wrapStrength = max(0.0, min(0.22, lightWrapStrength))
        if wrapStrength > 0.01,
           let wrapBlur = CIFilter(name: "CIGaussianBlur"),
           let edgeInvert = CIFilter(name: "CIColorInvert"),
           let edgeMult = CIFilter(name: "CIMultiplyCompositing"),
           let edgeScale = CIFilter(name: "CIColorMatrix"),
           let fgWrapBlend = CIFilter(name: "CIBlendWithMask") {
            let wrapRadius = max(4.0, min(18.0, extent.width * 0.012))
            wrapBlur.setValue(backdropCI.clampedToExtent(), forKey: kCIInputImageKey)
            wrapBlur.setValue(wrapRadius, forKey: kCIInputRadiusKey)
            let softBG = wrapBlur.outputImage?.cropped(to: extent) ?? backdropCI

            // Tạo mặt nạ dải biên ngoài: (1 - erodedInnerMask) * refinedMask
            let innerChoke = refinedMask
                .clampedToExtent()
                .applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: max(2.0, 3.2 * Double(min(1.5, sizeScale)))])
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1.5, 2.5 * Double(min(1.5, sizeScale)))])
                .cropped(to: extent)
            edgeInvert.setValue(innerChoke, forKey: kCIInputImageKey)
            if let invertedInner = edgeInvert.outputImage?.cropped(to: extent) {
                edgeMult.setValue(refinedMask, forKey: kCIInputImageKey)
                edgeMult.setValue(invertedInner, forKey: kCIInputBackgroundImageKey)
                if let rimMask = edgeMult.outputImage?.cropped(to: extent) {
                    edgeScale.setValue(rimMask, forKey: kCIInputImageKey)
                    edgeScale.setValue(CIVector(x: wrapStrength, y: 0, z: 0, w: 0), forKey: "inputRVector")
                    edgeScale.setValue(CIVector(x: 0, y: wrapStrength, z: 0, w: 0), forKey: "inputGVector")
                    edgeScale.setValue(CIVector(x: 0, y: 0, z: wrapStrength, w: 0), forKey: "inputBVector")
                    edgeScale.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
                    if let scaledRim = edgeScale.outputImage?.cropped(to: extent) {
                        fgWrapBlend.setValue(softBG, forKey: kCIInputImageKey)
                        fgWrapBlend.setValue(srcCI, forKey: kCIInputBackgroundImageKey)
                        fgWrapBlend.setValue(scaledRim, forKey: kCIInputMaskImageKey)
                        fgForComposite = fgWrapBlend.outputImage?.cropped(to: extent) ?? srcCI
                    } else {
                        fgForComposite = srcCI
                    }
                } else {
                    fgForComposite = srcCI
                }
            } else {
                fgForComposite = srcCI
            }
        } else {
            fgForComposite = srcCI
        }

        guard let blend = CIFilter(name: "CIBlendWithMask") else { return nil }
        blend.setValue(fgForComposite, forKey: kCIInputImageKey)
        blend.setValue(backdropCI, forKey: kCIInputBackgroundImageKey)
        blend.setValue(refinedMask, forKey: kCIInputMaskImageKey)
        guard let composited = blend.outputImage?.cropped(to: extent) else { return nil }

        let outputColorSpace: CGColorSpace = {
            if let cs = sourceCG.colorSpace, cs.model == .rgb {
                return cs
            }
            return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        }()

        return sharedRenderContext.context.createCGImage(
            composited,
            from: extent,
            format: .RGBA8,
            colorSpace: outputColorSpace
        )
    }

    // MARK: - Private Vision & Pixel-Space Landmark Geometry

    private static func analyzeSingleSlotSync(
        slotIndex: Int,
        cgImage: CGImage,
        isMirrored: Bool,
        cropOffsetX: CGFloat,
        cropOffsetY: CGFloat,
        zoomScale: CGFloat,
        slotRect: CGRect,
        canvasSize: CGSize,
        isTwinLayout: Bool
    ) -> PhotoboothSlotSemanticMap {
        let imgW = CGFloat(max(1, cgImage.width))
        let imgH = CGFloat(max(1, cgImage.height))
        let canvasW = max(1.0, canvasSize.width)
        let canvasH = max(1.0, canvasSize.height)

        let normSlotRect = CGRect(
            x: slotRect.minX / canvasW,
            y: slotRect.minY / canvasH,
            width: slotRect.width / canvasW,
            height: slotRect.height / canvasH
        )

        // Chính xác toán học Aspect-Fill (+ pan/zoom của từng ô) từ tọa độ ảnh gốc [0,1] (top-left) -> tọa độ pixel dải ảnh
        let effectiveZoom = max(1.0, min(2.0, zoomScale))
        let clampedPanX = min(1.0, max(-1.0, cropOffsetX))
        let clampedPanY = min(1.0, max(-1.0, cropOffsetY))
        let fillScale = max(slotRect.width / imgW, slotRect.height / imgH) * effectiveZoom
        let drawW = imgW * fillScale
        let drawH = imgH * fillScale
        let maxPanX = max(0.0, (drawW - slotRect.width) * 0.5)
        let maxPanY = max(0.0, (drawH - slotRect.height) * 0.5)
        let offsetX = (slotRect.width - drawW) * 0.5 + clampedPanX * maxPanX
        let offsetY = (slotRect.height - drawH) * 0.5 + clampedPanY * maxPanY

        func imageTopLeftToStripPx(_ pt: CGPoint) -> CGPoint {
            let mx = isMirrored ? (1.0 - pt.x) : pt.x
            let pxInSlot = offsetX + mx * drawW
            let pyInSlot = offsetY + pt.y * drawH
            return CGPoint(x: slotRect.minX + pxInSlot, y: slotRect.minY + pyInSlot)
        }

        func visionNormToStripPx(_ visionPt: CGPoint) -> CGPoint {
            imageTopLeftToStripPx(CGPoint(x: visionPt.x, y: 1.0 - visionPt.y))
        }

        func stripPxToNorm(_ px: CGPoint) -> CGPoint {
            CGPoint(x: px.x / canvasW, y: px.y / canvasH)
        }

        // Giới hạn ngang theo cột dải trên `.twin2x4` để phụ kiện không vượt đường cắt đôi ở x = 0.5
        let columnMinXNorm: CGFloat
        let columnMaxXNorm: CGFloat
        if isTwinLayout {
            if normSlotRect.midX < 0.5 {
                columnMinXNorm = 0.035
                columnMaxXNorm = 0.465
            } else {
                columnMinXNorm = 0.535
                columnMaxXNorm = 0.965
            }
        } else {
            columnMinXNorm = 0.04
            columnMaxXNorm = 0.96
        }

        func clampHeadOrTemple(_ px: CGPoint) -> CGPoint {
            let minX = max(columnMinXNorm, normSlotRect.minX + normSlotRect.width * 0.04)
            let maxX = min(columnMaxXNorm, normSlotRect.maxX - normSlotRect.width * 0.04)
            // Cho phép đỉnh đầu / tai thỏ vượt lên trên mép ô tới 22% chiều cao ô (không bao giờ ép tụt xuống trán)
            let minY = max(0.035, normSlotRect.minY - normSlotRect.height * 0.22)
            let maxY = min(0.965, normSlotRect.maxY + normSlotRect.height * 0.06)
            let nx = max(minX, min(maxX, px.x / canvasW))
            let ny = max(minY, min(maxY, px.y / canvasH))
            return CGPoint(x: nx, y: ny)
        }

        func clampWithinSlotMargin(_ px: CGPoint, verticalPaddingRatio: CGFloat = 0.06) -> CGPoint {
            let minX = max(columnMinXNorm, normSlotRect.minX + normSlotRect.width * 0.05)
            let maxX = min(columnMaxXNorm, normSlotRect.maxX - normSlotRect.width * 0.05)
            let minY = max(0.035, normSlotRect.minY - normSlotRect.height * verticalPaddingRatio)
            let maxY = min(0.965, normSlotRect.maxY + normSlotRect.height * verticalPaddingRatio)
            let nx = max(minX, min(maxX, px.x / canvasW))
            let ny = max(minY, min(maxY, px.y / canvasH))
            return CGPoint(x: nx, y: ny)
        }

        var detectedFaces: [PhotoboothSlotSemanticMap.FaceAnchors] = []

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        let faceRequest = VNDetectFaceLandmarksRequest()
        try? handler.perform([faceRequest])

        let observations = (faceRequest.results ?? [])
            .sorted { ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height) }
            .prefix(6)

        for face in observations {
            let bb = face.boundingBox
            let tlPx = visionNormToStripPx(CGPoint(x: bb.minX, y: bb.maxY))
            let brPx = visionNormToStripPx(CGPoint(x: bb.maxX, y: bb.minY))
            let boxMinXPx = min(tlPx.x, brPx.x)
            let boxMaxXPx = max(tlPx.x, brPx.x)
            let boxMinYPx = min(tlPx.y, brPx.y)
            let boxMaxYPx = max(tlPx.y, brPx.y)

            let faceBoxStrip = CGRect(
                x: boxMinXPx / canvasW,
                y: boxMinYPx / canvasH,
                width: max(0.02, (boxMaxXPx - boxMinXPx) / canvasW),
                height: max(0.02, (boxMaxYPx - boxMinYPx) / canvasH)
            )

            guard faceBoxStrip.intersects(normSlotRect) else { continue }

            func regionPointsPx(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
                guard let region, region.pointCount > 0 else { return [] }
                return region.normalizedPoints.map { p in
                    visionNormToStripPx(CGPoint(x: bb.origin.x + p.x * bb.size.width, y: bb.origin.y + p.y * bb.size.height))
                }
            }

            let leftEyePtsPx = regionPointsPx(face.landmarks?.leftEye)
            let rightEyePtsPx = regionPointsPx(face.landmarks?.rightEye)
            let leftBrowPtsPx = regionPointsPx(face.landmarks?.leftEyebrow)
            let rightBrowPtsPx = regionPointsPx(face.landmarks?.rightEyebrow)
            let noseCrestPtsPx = regionPointsPx(face.landmarks?.noseCrest)
            let outerLipsPtsPx = regionPointsPx(face.landmarks?.outerLips)
            let contourPtsPx = regionPointsPx(face.landmarks?.faceContour)

            let faceWPx = max(8.0, boxMaxXPx - boxMinXPx)

            let detectedEyeLPx = centroid(of: leftEyePtsPx)
            let detectedEyeRPx = centroid(of: rightEyePtsPx)

            let rawEyeLPx = detectedEyeLPx
                ?? CGPoint(x: boxMinXPx + faceWPx * 0.32, y: boxMinYPx + (boxMaxYPx - boxMinYPx) * 0.38)
            let rawEyeRPx = detectedEyeRPx
                ?? CGPoint(x: boxMinXPx + faceWPx * 0.68, y: boxMinYPx + (boxMaxYPx - boxMinYPx) * 0.38)

            // Chuẩn hóa mắt trái/phải theo trục ngang hiển thị sau khi xét lật gương
            let eyeLeftPx = rawEyeLPx.x <= rawEyeRPx.x ? rawEyeLPx : rawEyeRPx
            let eyeRightPx = rawEyeLPx.x <= rawEyeRPx.x ? rawEyeRPx : rawEyeLPx

            let dxPx = eyeRightPx.x - eyeLeftPx.x
            let dyPx = eyeRightPx.y - eyeLeftPx.y
            let measuredIpdPx = hypot(dxPx, dyPx)
            let ipdPx = max(measuredIpdPx, faceWPx * 0.38)

            let rollRad = atan2(dyPx, max(1.0, dxPx))
            let rollDeg = max(-38.0, min(38.0, Double(rollRad * 180.0 / .pi)))

            // Hệ cơ sở trực chuẩn trong không gian pixel dải ảnh (+X sang phải, +Y hướng xuống)
            let rx = cos(rollRad)
            let ry = sin(rollRad)
            let ux = sin(rollRad)
            let uy = -cos(rollRad)

            let eyeMidPx = CGPoint(x: (eyeLeftPx.x + eyeRightPx.x) * 0.5, y: (eyeLeftPx.y + eyeRightPx.y) * 0.5)

            func projRight(_ pt: CGPoint) -> CGFloat {
                (pt.x - eyeMidPx.x) * rx + (pt.y - eyeMidPx.y) * ry
            }
            func projUp(_ pt: CGPoint) -> CGFloat {
                (pt.x - eyeMidPx.x) * ux + (pt.y - eyeMidPx.y) * uy
            }
            func offsetFromEyeMid(right: CGFloat, up: CGFloat) -> CGPoint {
                CGPoint(
                    x: eyeMidPx.x + right * rx + up * ux,
                    y: eyeMidPx.y + right * ry + up * uy
                )
            }

            // 1) Sống mũi / tâm kính (`eyeBridge`) tinh chỉnh theo điểm trên cùng của `noseCrest` nếu gần tâm 2 mắt
            var eyeBridgePx = eyeMidPx
            if let topNoseBridge = noseCrestPtsPx.max(by: { projUp($0) < projUp($1) }) {
                let distToMid = hypot(topNoseBridge.x - eyeMidPx.x, topNoseBridge.y - eyeMidPx.y)
                if distToMid <= ipdPx * 0.45 {
                    eyeBridgePx = CGPoint(
                        x: eyeMidPx.x * 0.75 + topNoseBridge.x * 0.25,
                        y: eyeMidPx.y * 0.75 + topNoseBridge.y * 0.25
                    )
                }
            }

            // 2) Đỉnh đầu (`headCrown`) dọc pháp tuyến hướng lên ~1.35-1.55 * IPD trên tâm 2 mắt (KHÔNG bị ép tụt xuống trán!)
            let allBrowPtsPx = leftBrowPtsPx + rightBrowPtsPx
            let crownUpPx: CGFloat
            if let maxBrowUp = allBrowPtsPx.map(projUp).max() {
                let clampedBrowUp = max(ipdPx * 0.28, min(ipdPx * 0.55, maxBrowUp))
                crownUpPx = max(ipdPx * 1.35, min(ipdPx * 1.55, clampedBrowUp + ipdPx * 1.05))
            } else {
                crownUpPx = ipdPx * 1.45
            }
            let headCrownPx = offsetFromEyeMid(right: 0, up: crownUpPx)

            // 3) Nửa chiều rộng đường viền khuôn mặt (`faceContour`) cho thái dương, gò má & vai
            let contourHalfWidthPx: CGFloat
            if !contourPtsPx.isEmpty {
                let absRights = contourPtsPx.map { abs(projRight($0)) }
                let maxContourHalf = absRights.max() ?? (ipdPx * 1.15)
                contourHalfWidthPx = max(ipdPx * 0.92, min(ipdPx * 1.45, maxContourHalf))
            } else {
                contourHalfWidthPx = max(ipdPx * 1.10, faceWPx * 0.50)
            }

            // 4) Thái dương (kẹp tóc / nơ) ở 2 bên chân tóc phía trên đuôi mày
            let templeRightPx = max(ipdPx * 0.96, contourHalfWidthPx * 0.95)
            let templeUpPx = crownUpPx * 0.64
            let leftTemplePx = offsetFromEyeMid(right: -templeRightPx, up: templeUpPx)
            let rightTemplePx = offsetFromEyeMid(right: templeRightPx, up: templeUpPx)

            // 5) Gò má (`±0.65 * ipd`, `+0.45 * ipd` hướng xuống -> `up = -0.45 * ipd`), kiểm tra không đè lên `outerLips`
            let cheekRightPx = min(ipdPx * 0.65, contourHalfWidthPx * 0.85)
            let cheekUpPx: CGFloat
            if let lipsCenterPx = centroid(of: outerLipsPtsPx) {
                let lipsUp = projUp(lipsCenterPx)
                // Đặt gò má nằm gọn giữa đường mắt (0) và đường môi (lipsUp < 0), ưu tiên quanh -0.45 * ipd
                let midBetweenEyeAndLips = lipsUp * 0.55
                cheekUpPx = max(-ipdPx * 0.52, min(-ipdPx * 0.36, (midBetweenEyeAndLips - ipdPx * 0.45) * 0.5))
            } else {
                cheekUpPx = -ipdPx * 0.45
            }
            let leftCheekPx = offsetFromEyeMid(right: -cheekRightPx, up: cheekUpPx)
            let rightCheekPx = offsetFromEyeMid(right: cheekRightPx, up: cheekUpPx)

            // 6) Vai trái / phải cho phụ kiện nền (cánh, gấu bông, bó hoa)
            let shoulderRightPx = max(ipdPx * 1.60, contourHalfWidthPx * 1.42)
            let shoulderUpPx = -ipdPx * 1.45
            let leftShoulderPx = offsetFromEyeMid(right: -shoulderRightPx, up: shoulderUpPx)
            let rightShoulderPx = offsetFromEyeMid(right: shoulderRightPx, up: shoulderUpPx)

            // 7) Kiểm soát góc xoay mặt (`yaw`) & độ tin cậy để không gắn kính/vương miện lệch khi mặt quay ngang > 35°
            let yawDeg = abs((face.yaw?.doubleValue ?? 0.0) * 180.0 / .pi)
            let landmarkConfidence = face.landmarks?.confidence ?? 0.0
            let combinedConfidence: Float
            if landmarkConfidence > 0 {
                combinedConfidence = min(face.confidence, max(landmarkConfidence, face.confidence * 0.85))
            } else {
                combinedConfidence = face.confidence
            }
            let hasDetectedEyes = (detectedEyeLPx != nil && detectedEyeRPx != nil)
            let supportsHeadAndEye = (yawDeg <= 35.0)
                && (combinedConfidence >= 0.75)
                && (hasDetectedEyes || measuredIpdPx >= faceWPx * 0.25)

            let spaceLeft = faceBoxStrip.minX - normSlotRect.minX
            let spaceRight = normSlotRect.maxX - faceBoxStrip.maxX

            detectedFaces.append(
                PhotoboothSlotSemanticMap.FaceAnchors(
                    faceBoxInStrip: faceBoxStrip,
                    headCrown: clampHeadOrTemple(headCrownPx),
                    eyeBridge: stripPxToNorm(eyeBridgePx),
                    leftTemple: clampHeadOrTemple(leftTemplePx),
                    rightTemple: clampHeadOrTemple(rightTemplePx),
                    leftCheek: clampWithinSlotMargin(leftCheekPx, verticalPaddingRatio: 0.02),
                    rightCheek: clampWithinSlotMargin(rightCheekPx, verticalPaddingRatio: 0.02),
                    leftShoulder: clampWithinSlotMargin(leftShoulderPx, verticalPaddingRatio: 0.04),
                    rightShoulder: clampWithinSlotMargin(rightShoulderPx, verticalPaddingRatio: 0.04),
                    faceWidthInStrip: faceBoxStrip.width,
                    rollDegrees: rollDeg,
                    openSideIsRight: spaceRight >= spaceLeft,
                    interPupillaryDistancePx: ipdPx,
                    yawDegrees: yawDeg,
                    confidence: combinedConfidence,
                    supportsHeadAndEyeProps: supportsHeadAndEye
                )
            )
        }

        let clutterGrid = computeSlotClutterGrid(
            cgImage: cgImage,
            isMirrored: isMirrored,
            cropOffsetX: clampedPanX,
            cropOffsetY: clampedPanY,
            zoomScale: effectiveZoom,
            slotRect: slotRect
        )

        let localCandidates: [(u: CGFloat, v: CGFloat, frameBonus: Double)] = [
            (0.06, 0.07, 11.0),
            (0.94, 0.07, 11.0),
            (0.06, 0.93, 10.0),
            (0.94, 0.93, 10.0),
            (0.12, 0.13, 8.0),
            (0.88, 0.13, 8.0),
            (0.12, 0.87, 7.0),
            (0.88, 0.87, 7.0),
            (0.28, 0.08, 4.0),
            (0.72, 0.08, 4.0),
            (0.28, 0.92, 3.0),
            (0.72, 0.92, 3.0),
            (0.08, 0.36, 4.0),
            (0.92, 0.36, 4.0),
            (0.08, 0.64, 3.0),
            (0.92, 0.64, 3.0)
        ]

        let scoredCorners: [CGPoint] = localCandidates.map { item -> (pt: CGPoint, score: Double) in
            let nx = max(columnMinXNorm, min(columnMaxXNorm, normSlotRect.minX + normSlotRect.width * item.u))
            let ny = max(0.035, min(0.965, normSlotRect.minY + normSlotRect.height * item.v))
            let pt = CGPoint(x: nx, y: ny)
            let distPx = Double(minPixelDistanceToExpandedFaces(pt, faces: detectedFaces, canvasSize: canvasSize))
            let insidePenalty = distPx <= 0.5 ? -10_000.0 : 0.0
            let clutter = Double(sampleClutter(grid: clutterGrid, u: item.u, v: item.v))
            let smoothSpaceBonus = (1.0 - clutter) * 42.0
            let score = min(distPx, 240.0) * 0.55 + smoothSpaceBonus + item.frameBonus + insidePenalty
            return (pt, score)
        }
        .sorted { $0.score > $1.score }
        .map(\.pt)

        return PhotoboothSlotSemanticMap(
            slotIndex: slotIndex,
            slotRectInStrip: normSlotRect,
            faces: detectedFaces,
            safeCornersInStrip: scoredCorners
        )
    }

    // MARK: - Private Placement Scoring (Face-Safe Negative Space, Pixel Overlap & QR Clearance)

    private static func suggestPlacementInternal(
        for asset: PhotoboothStickerAsset,
        preferredZone: PhotoboothStickerAnchorZone,
        maps: [PhotoboothSlotSemanticMap],
        allMapsForFaceCheck: [PhotoboothSlotSemanticMap],
        existingStickers: [PlacedPhotoboothSticker],
        config: PhotoboothStripConfig,
        canvasSize: CGSize,
        restrictToLeftHalf: Bool,
        forAutoDecorate: Bool
    ) -> PlacedPhotoboothSticker {
        let canvasW = max(1.0, canvasSize.width)
        let canvasH = max(1.0, canvasSize.height)
        let effectiveZone: PhotoboothStickerAnchorZone = (forAutoDecorate && preferredZone == .eyeBridge)
            ? .safeCorner
            : preferredZone

        let maxAllowedX: CGFloat = restrictToLeftHalf ? 0.465 : 0.955
        let minAllowedX: CGFloat = restrictToLeftHalf ? 0.035 : 0.045

        struct ScoredCandidate {
            let point: CGPoint
            let scale: CGFloat
            let rotation: Double
            let score: Double
            let faceOverlap: Double
        }

        var candidates: [ScoredCandidate] = []
        candidates.reserveCapacity(48)

        func addCandidate(
            point rawPoint: CGPoint,
            scale: CGFloat,
            rotation: Double,
            baseScore: Double,
            allowCrownAboveFace: Bool = false
        ) {
            let pt = CGPoint(
                x: max(minAllowedX, min(maxAllowedX, rawPoint.x)),
                y: max(0.035, min(0.965, rawPoint.y))
            )
            let overlap = pixelOverlapPenalty(
                candidateCenter: pt,
                candidateScale: scale,
                existing: existingStickers,
                canvasSize: canvasSize
            )
            let faceOverlap = strictFaceOverlapRatio(
                candidateCenter: pt,
                candidateScale: scale,
                allMaps: allMapsForFaceCheck,
                canvasSize: canvasSize,
                allowCrownAboveFace: allowCrownAboveFace
            )
            let qrPenalty = qrStampOverlapPenalty(
                candidateCenter: pt,
                candidateScale: scale,
                config: config,
                canvasSize: canvasSize
            )
            let totalScore = baseScore
                - overlap * 185.0
                - faceOverlap * 900.0
                - qrPenalty * 260.0
            candidates.append(
                ScoredCandidate(
                    point: pt,
                    scale: scale,
                    rotation: rotation,
                    score: totalScore,
                    faceOverlap: faceOverlap
                )
            )
        }

        for map in maps {
            let slotWNorm = map.slotRectInStrip.width
            let slotHNorm = map.slotRectInStrip.height

            switch effectiveZone {
            case .headCrown:
                let allowHead = map.faces.count <= 2
                if allowHead {
                    for face in map.faces where isEligibleForHeadAndEyeProps(face) && abs(face.yawDegrees) <= 24.0 && face.confidence >= 0.78 {
                        let ipdPx = resolvedIPDPx(for: face, canvasW: canvasW)
                        let mult = headCrownIPDMultiplier(for: asset.id) * 0.80
                        let rawScale = (ipdPx * mult) / canvasW
                        let s = clampScale(rawScale, min: max(0.055, slotWNorm * 0.14), max: min(0.28, slotWNorm * 0.36))
                        let stickerHalfHNorm = (s * canvasW * 0.5) / canvasH
                        let crownY = min(face.headCrown.y, face.faceBoxInStrip.minY - stickerHalfHNorm * 1.02)
                        let minCrownY = max(0.038, map.slotRectInStrip.minY - slotHNorm * 0.12)
                        if crownY >= minCrownY {
                            let pt = CGPoint(x: face.headCrown.x, y: crownY)
                            let faceOv = strictFaceOverlapRatio(
                                candidateCenter: pt,
                                candidateScale: s,
                                allMaps: allMapsForFaceCheck,
                                canvasSize: canvasSize,
                                allowCrownAboveFace: true
                            )
                            if faceOv <= 0.0001 {
                                addCandidate(point: pt, scale: s, rotation: face.rollDegrees, baseScore: 108.0, allowCrownAboveFace: true)
                            }
                        }
                    }
                }

            case .eyeBridge:
                for face in map.faces where isEligibleForHeadAndEyeProps(face) {
                    let ipdPx = resolvedIPDPx(for: face, canvasW: canvasW)
                    let rawScale = (ipdPx * 2.15) / canvasW
                    let s = clampScale(rawScale, min: max(0.055, slotWNorm * 0.12), max: min(0.42, slotWNorm * 0.66))
                    candidates.append(
                        ScoredCandidate(
                            point: face.eyeBridge,
                            scale: s,
                            rotation: face.rollDegrees,
                            score: 104.0 - pixelOverlapPenalty(candidateCenter: face.eyeBridge, candidateScale: s, existing: existingStickers, canvasSize: canvasSize) * 180.0,
                            faceOverlap: 0.0
                        )
                    )
                }

            case .hairTemple:
                for face in map.faces where abs(face.yawDegrees) <= 40.0 && face.confidence >= 0.60 {
                    let ipdPx = resolvedIPDPx(for: face, canvasW: canvasW)
                    let rawScale = (ipdPx * 0.72) / canvasW
                    let s = clampScale(rawScale, min: max(0.05, slotWNorm * 0.095), max: min(0.18, slotWNorm * 0.22))
                    let halfWNorm = s * 0.5
                    let halfHNorm = (s * canvasW * 0.5) / canvasH
                    let rightPt = CGPoint(
                        x: face.faceBoxInStrip.maxX + halfWNorm * 1.18,
                        y: face.faceBoxInStrip.minY - halfHNorm * 0.20
                    )
                    let leftPt = CGPoint(
                        x: face.faceBoxInStrip.minX - halfWNorm * 1.18,
                        y: face.faceBoxInStrip.minY - halfHNorm * 0.20
                    )
                    let ordered = face.openSideIsRight ? [(rightPt, 10.0), (leftPt, -10.0)] : [(leftPt, -10.0), (rightPt, 10.0)]
                    for (idx, item) in ordered.enumerated() {
                        if item.0.x >= map.slotRectInStrip.minX && item.0.x <= map.slotRectInStrip.maxX {
                            addCandidate(
                                point: item.0,
                                scale: s,
                                rotation: face.rollDegrees * 0.5 + item.1,
                                baseScore: 98.0 - Double(idx) * 4.0
                            )
                        }
                    }
                }

            case .cheekAccent:
                for face in map.faces where abs(face.yawDegrees) <= 45.0 && face.confidence >= 0.60 {
                    let ipdPx = resolvedIPDPx(for: face, canvasW: canvasW)
                    let rawScale = (ipdPx * 0.58) / canvasW
                    let s = clampScale(rawScale, min: max(0.048, slotWNorm * 0.085), max: min(0.155, slotWNorm * 0.19))
                    let halfWNorm = s * 0.5
                    let cheekY = face.faceBoxInStrip.minY + face.faceBoxInStrip.height * 0.42
                    let rightPt = CGPoint(x: face.faceBoxInStrip.maxX + halfWNorm * 1.32, y: cheekY)
                    let leftPt = CGPoint(x: face.faceBoxInStrip.minX - halfWNorm * 1.32, y: cheekY)
                    let ordered = face.openSideIsRight ? [(rightPt, 8.0), (leftPt, -8.0)] : [(leftPt, -8.0), (rightPt, 8.0)]
                    for (idx, item) in ordered.enumerated() {
                        if item.0.x >= map.slotRectInStrip.minX && item.0.x <= map.slotRectInStrip.maxX {
                            addCandidate(
                                point: item.0,
                                scale: s,
                                rotation: face.rollDegrees * 0.4 + item.1,
                                baseScore: 95.0 - Double(idx) * 4.0
                            )
                        }
                    }
                }

            case .shoulderBack:
                for face in map.faces {
                    let ipdPx = resolvedIPDPx(for: face, canvasW: canvasW)
                    let rawScale = (ipdPx * 0.95) / canvasW
                    let s = clampScale(rawScale, min: max(0.065, slotWNorm * 0.115), max: min(0.21, slotWNorm * 0.26))
                    let primary = face.openSideIsRight ? face.rightShoulder : face.leftShoulder
                    let secondary = face.openSideIsRight ? face.leftShoulder : face.rightShoulder
                    for (idx, pt) in [primary, secondary].enumerated() {
                        addCandidate(
                            point: pt,
                            scale: s,
                            rotation: face.rollDegrees * 0.35 + (idx == 0 ? 5.0 : -5.0),
                            baseScore: 92.0 - Double(idx) * 4.0
                        )
                    }
                }

            case .safeCorner:
                break
            }

            // Always add crisp face-free corner & border-straddling candidates for every slot
            let cornerScale = clampScale(slotWNorm * 0.145, min: 0.075, max: 0.185)
            let compactScale = clampScale(slotWNorm * 0.112, min: 0.062, max: 0.145)
            let baseCornerScore = (effectiveZone == .safeCorner) ? 94.0 : 86.0

            for (cIdx, pt) in map.safeCornersInStrip.prefix(8).enumerated() {
                let orderBonus = Double(max(0, 8 - cIdx)) * 2.4
                let tilt = (cIdx % 2 == 0) ? -7.0 : 7.0
                addCandidate(point: pt, scale: cornerScale, rotation: tilt, baseScore: baseCornerScore + orderBonus)
                if cIdx < 4 {
                    addCandidate(point: pt, scale: compactScale, rotation: tilt, baseScore: baseCornerScore - 3.5 + orderBonus)
                }
            }
        }

        // Frame margin & footer anchor points strictly outside photo slots (guaranteed zero face overlap)
        let footerPoints: [CGPoint]
        let footerScale: CGFloat
        if config.layout == .twin2x4 {
            footerScale = 0.088
            if restrictToLeftHalf {
                footerPoints = [
                    CGPoint(x: 0.08, y: 0.942),
                    CGPoint(x: 0.42, y: 0.942),
                    CGPoint(x: 0.055, y: 0.045),
                    CGPoint(x: 0.445, y: 0.045)
                ]
            } else {
                footerPoints = [
                    CGPoint(x: 0.08, y: 0.942),
                    CGPoint(x: 0.42, y: 0.942),
                    CGPoint(x: 0.58, y: 0.942),
                    CGPoint(x: 0.92, y: 0.942)
                ]
            }
        } else {
            footerScale = 0.118
            footerPoints = [
                CGPoint(x: 0.12, y: 0.942),
                CGPoint(x: 0.88, y: 0.942),
                CGPoint(x: 0.09, y: 0.045),
                CGPoint(x: 0.91, y: 0.045)
            ]
        }

        for (idx, pt) in footerPoints.enumerated() {
            addCandidate(
                point: pt,
                scale: footerScale,
                rotation: idx % 2 == 0 ? -8.0 : 8.0,
                baseScore: 52.0
            )
        }

        let faceFreeCandidates = candidates.filter { $0.faceOverlap <= 0.0001 }
        let winner: ScoredCandidate?
        if !faceFreeCandidates.isEmpty {
            winner = faceFreeCandidates.max(by: { $0.score < $1.score })
        } else {
            winner = candidates.min { lhs, rhs in
                if abs(lhs.faceOverlap - rhs.faceOverlap) > 0.001 {
                    return lhs.faceOverlap < rhs.faceOverlap
                }
                return lhs.score > rhs.score
            }
        }

        if let best = winner {
            return PlacedPhotoboothSticker(
                assetID: asset.id,
                assetSource: asset.source,
                normalizedX: max(minAllowedX, min(maxAllowedX, best.point.x)),
                normalizedY: max(0.035, min(0.965, best.point.y)),
                scale: best.scale,
                rotationDegrees: best.rotation,
                opacity: 1.0
            )
        }

        let fallback = fallbackCenterPoint(config: config, restrictToLeftHalf: restrictToLeftHalf)
        return PlacedPhotoboothSticker(
            assetID: asset.id,
            assetSource: asset.source,
            normalizedX: max(minAllowedX, min(maxAllowedX, fallback.x)),
            normalizedY: max(0.035, min(0.965, fallback.y)),
            scale: config.layout == .twin2x4 ? 0.09 : 0.13,
            rotationDegrees: 0,
            opacity: 1.0
        )
    }

    private static func isEligibleForHeadAndEyeProps(_ face: PhotoboothSlotSemanticMap.FaceAnchors) -> Bool {
        face.supportsHeadAndEyeProps && abs(face.yawDegrees) <= 35.0 && face.confidence >= 0.75
    }

    private static func resolvedIPDPx(
        for face: PhotoboothSlotSemanticMap.FaceAnchors,
        canvasW: CGFloat
    ) -> CGFloat {
        if face.interPupillaryDistancePx > 1.0 {
            return face.interPupillaryDistancePx
        }
        return max(12.0, face.faceWidthInStrip * canvasW * 0.44)
    }

    private static func headCrownIPDMultiplier(for assetID: String) -> CGFloat {
        switch assetID {
        case "pb_fluent_headphone", "pb_headphone_y2k":
            return 2.35
        case "pb_bunny_ears", "pb_cat_ears", "pb_craft_bunny_ears", "pb_craft_cat_ears":
            return 2.25
        case "pb_fluent_crown", "pb_crown_silver", "pb_craft_lace_crown":
            return 2.05
        default:
            return 2.15
        }
    }

    private static func effectiveAnchorZone(for asset: PhotoboothStickerAsset) -> PhotoboothStickerAnchorZone {
        if asset.anchorZone != .safeCorner {
            return asset.anchorZone
        }
        switch asset.id {
        case "pb_fluent_crown", "pb_fluent_headphone", "pb_crown_silver", "pb_bunny_ears", "pb_cat_ears", "pb_headphone_y2k",
             "pb_craft_lace_crown", "pb_craft_bunny_ears", "pb_craft_cat_ears":
            return .headCrown
        case "pb_fluent_sunglasses", "pb_fluent_glasses", "pb_retro_sunglasses", "pb_craft_star_sunglasses":
            return .eyeBridge
        case "pb_fluent_ribbon", "pb_fluent_butterfly", "pb_fluent_cherry_blossom",
             "pb_kitty_clip", "pb_ribbon_pink", "pb_ribbon_black", "pb_daisy_flower", "pb_butterfly_silver",
             "pb_craft_satin_bow", "pb_craft_chrome_butterfly", "pb_craft_daisy_bloom":
            return .hairTemple
        case "pb_fluent_kiss_mark", "pb_fluent_sparkling_heart", "pb_fluent_heart_ribbon", "pb_fluent_cherries",
             "pb_cherry_twin", "pb_heart_gem", "pb_heart_doodle", "pb_kiss_mark", "pb_pixel_heart",
             "pb_craft_pearl_heart", "pb_craft_cherry_ribbon", "pb_craft_blush_hearts":
            return .cheekAccent
        case "pb_fluent_wing", "pb_fluent_teddy_bear", "pb_fluent_cat_face", "pb_fluent_rabbit_face", "pb_fluent_tulip",
             "pb_tulip_bouquet", "pb_teddy_head", "pb_bear_plush", "pb_angel_wings",
             "pb_craft_doodle_cat", "pb_craft_doodle_puppy", "pb_craft_doodle_bear":
            return .shoulderBack
        default:
            return .safeCorner
        }
    }

    /// Tuyển chọn bộ Sticker cân bằng giữa 16 sticker Hàn die-cut `pb_craft_*`, 36 `pb_*` và 34 `pb_fluent_*`.
    private static func selectCuratedAssets(
        for style: PhotoboothAutoDecorateStyle,
        from availableAssets: [PhotoboothStickerAsset]
    ) -> [PhotoboothStickerAsset] {
        guard !availableAssets.isEmpty else { return [] }
        let byID = Dictionary(availableAssets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let roleGroups: [[String]]
        switch style {
        case .smartAdaptive:
            roleGroups = [
                ["pb_craft_bunny_ears", "pb_craft_lace_crown", "pb_craft_cat_ears", "pb_bunny_ears", "pb_fluent_crown"],
                ["pb_craft_satin_bow", "pb_fluent_ribbon", "pb_kitty_clip", "pb_ribbon_pink"],
                ["pb_craft_blush_hearts", "pb_craft_pearl_heart", "pb_fluent_sparkling_heart", "pb_craft_cherry_ribbon"],
                ["pb_craft_vinyl_stars", "pb_fluent_sparkles", "pb_star_scribble", "pb_fluent_glowing_star"],
                ["pb_craft_chrome_butterfly", "pb_craft_daisy_bloom", "pb_fluent_butterfly", "pb_daisy_flower"],
                ["pb_craft_doodle_cat", "pb_craft_doodle_puppy", "pb_craft_doodle_bear", "pb_fluent_cat_face"],
                ["pb_craft_silver_digicam", "pb_craft_film_roll", "pb_fluent_finger_heart", "pb_pastel_cloud"],
                ["pb_fluent_shooting_star", "pb_fluent_crescent_moon", "pb_heart_gem", "pb_fluent_love_letter"]
            ]
        case .coquette:
            roleGroups = [
                ["pb_craft_lace_crown", "pb_craft_bunny_ears", "pb_fluent_crown", "pb_crown_silver"],
                ["pb_craft_satin_bow", "pb_fluent_ribbon", "pb_kitty_clip", "pb_ribbon_pink"],
                ["pb_craft_pearl_heart", "pb_craft_cherry_ribbon", "pb_craft_blush_hearts", "pb_fluent_heart_ribbon"],
                ["pb_craft_daisy_bloom", "pb_fluent_cherry_blossom", "pb_fluent_tulip", "pb_tulip_bouquet"],
                ["pb_craft_doodle_cat", "pb_craft_doodle_puppy", "pb_fluent_love_letter", "pb_fluent_shortcake"],
                ["pb_craft_doodle_bear", "pb_angel_wings", "pb_fluent_wing", "pb_fluent_teddy_bear"],
                ["pb_fluent_kiss_mark", "pb_kiss_mark", "pb_heart_gem"],
                ["pb_craft_vinyl_stars", "pb_fluent_sparkles", "pb_fluent_crescent_moon"]
            ]
        case .y2kRetro:
            roleGroups = [
                ["pb_craft_chrome_butterfly", "pb_fluent_butterfly", "pb_butterfly_silver", "pb_fluent_gem_stone"],
                ["pb_craft_vinyl_stars", "pb_fluent_mirror_ball", "pb_chrome_star", "pb_disco_ball"],
                ["pb_craft_cat_ears", "pb_fluent_headphone", "pb_headphone_y2k", "pb_fluent_crown"],
                ["pb_craft_silver_digicam", "pb_fluent_camera_flash", "pb_camera_mini", "pb_craft_film_roll"],
                ["pb_fluent_sparkles", "pb_sparkle_trio", "pb_fluent_shooting_star", "pb_fluent_gem_stone"],
                ["pb_fluent_optical_disk", "pb_fluent_clapper_board", "pb_fluent_tickets", "pb_peace_hand"],
                ["pb_craft_blush_hearts", "pb_fluent_sparkling_heart", "pb_heart_gem", "pb_pastel_cloud"]
            ]
        case .minimalCafe:
            roleGroups = [
                ["pb_craft_satin_bow", "pb_ribbon_black", "pb_fluent_glasses", "pb_fluent_ribbon"],
                ["pb_craft_doodle_bear", "pb_iced_latte", "pb_fluent_shortcake", "pb_strawberry_cake"],
                ["pb_craft_daisy_bloom", "pb_fluent_tulip", "pb_tulip_bouquet", "pb_fluent_clover"],
                ["pb_craft_film_roll", "pb_tape_washi", "pb_fluent_tickets", "pb_vintage_stamp"],
                ["pb_craft_silver_digicam", "pb_fluent_camera_flash", "pb_camera_mini", "pb_fluent_film_frames"],
                ["pb_craft_doodle_puppy", "pb_craft_doodle_cat", "pb_fluent_teddy_bear", "pb_fluent_cat_face"],
                ["pb_craft_vinyl_stars", "pb_fluent_crescent_moon", "pb_fluent_sparkles", "pb_wax_seal"]
            ]
        }

        var selected: [PhotoboothStickerAsset] = []
        var usedIDs = Set<String>()
        for group in roleGroups {
            for candidateID in group {
                if !usedIDs.contains(candidateID), let asset = byID[candidateID] {
                    selected.append(asset)
                    usedIDs.insert(candidateID)
                    break
                }
            }
        }

        if selected.isEmpty {
            return Array(availableAssets.prefix(8))
        }
        return selected
    }

    private static func rotateMaps(
        _ maps: [PhotoboothSlotSemanticMap],
        shift: Int
    ) -> [PhotoboothSlotSemanticMap] {
        guard maps.count > 1 else { return maps }
        let idx = shift % maps.count
        return Array(maps[idx...]) + Array(maps[..<idx])
    }

    private static func translatedTwinRightMap(
        from leftMap: PhotoboothSlotSemanticMap,
        newSlotIndex: Int
    ) -> PhotoboothSlotSemanticMap {
        translatedMap(leftMap, dxNorm: 0.5, newSlotIndex: newSlotIndex)
    }

    private static func translatedMap(
        _ map: PhotoboothSlotSemanticMap,
        dxNorm: CGFloat,
        newSlotIndex: Int
    ) -> PhotoboothSlotSemanticMap {
        func shiftPt(_ pt: CGPoint) -> CGPoint {
            CGPoint(x: pt.x + dxNorm, y: pt.y)
        }
        func shiftRect(_ rect: CGRect) -> CGRect {
            rect.offsetBy(dx: dxNorm, dy: 0)
        }
        let shiftedFaces = map.faces.map { face in
            PhotoboothSlotSemanticMap.FaceAnchors(
                faceBoxInStrip: shiftRect(face.faceBoxInStrip),
                headCrown: shiftPt(face.headCrown),
                eyeBridge: shiftPt(face.eyeBridge),
                leftTemple: shiftPt(face.leftTemple),
                rightTemple: shiftPt(face.rightTemple),
                leftCheek: shiftPt(face.leftCheek),
                rightCheek: shiftPt(face.rightCheek),
                leftShoulder: shiftPt(face.leftShoulder),
                rightShoulder: shiftPt(face.rightShoulder),
                faceWidthInStrip: face.faceWidthInStrip,
                rollDegrees: face.rollDegrees,
                openSideIsRight: face.openSideIsRight,
                interPupillaryDistancePx: face.interPupillaryDistancePx,
                yawDegrees: face.yawDegrees,
                confidence: face.confidence,
                supportsHeadAndEyeProps: face.supportsHeadAndEyeProps
            )
        }
        return PhotoboothSlotSemanticMap(
            slotIndex: newSlotIndex,
            slotRectInStrip: shiftRect(map.slotRectInStrip),
            faces: shiftedFaces,
            safeCornersInStrip: map.safeCornersInStrip.map(shiftPt)
        )
    }

    // MARK: - Private Pixel-Space Geometry Helpers

    private static func stickerPixelRect(
        centerNormalized: CGPoint,
        scale: CGFloat,
        canvasSize: CGSize
    ) -> CGRect {
        let w = max(1.0, canvasSize.width)
        let h = max(1.0, canvasSize.height)
        let sidePx = max(16.0, w * scale)
        let cx = centerNormalized.x * w
        let cy = centerNormalized.y * h
        return CGRect(x: cx - sidePx * 0.5, y: cy - sidePx * 0.5, width: sidePx, height: sidePx)
    }

    private static func facePixelRect(
        _ faceBoxNorm: CGRect,
        canvasSize: CGSize
    ) -> CGRect {
        let w = max(1.0, canvasSize.width)
        let h = max(1.0, canvasSize.height)
        return CGRect(
            x: faceBoxNorm.minX * w,
            y: faceBoxNorm.minY * h,
            width: faceBoxNorm.width * w,
            height: faceBoxNorm.height * h
        )
    }

    private static func rectIoU(_ a: CGRect, _ b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return 0.0 }
        let interArea = Double(inter.width * inter.height)
        let unionArea = Double(a.width * a.height + b.width * b.height) - interArea
        guard unionArea > 0 else { return 0.0 }
        return interArea / unionArea
    }

    /// Tính điểm chồng chéo chính xác trong không gian pixel thực (kết hợp bounding-box IoU + khoảng trống tâm theo `canvasSize`).
    private static func pixelOverlapPenalty(
        candidateCenter: CGPoint,
        candidateScale: CGFloat,
        existing: [PlacedPhotoboothSticker],
        canvasSize: CGSize
    ) -> Double {
        guard !existing.isEmpty else { return 0.0 }
        let candRect = stickerPixelRect(
            centerNormalized: candidateCenter,
            scale: candidateScale,
            canvasSize: canvasSize
        )
        let w = max(1.0, canvasSize.width)
        let h = max(1.0, canvasSize.height)

        var penalty = 0.0
        for st in existing {
            let stCenter = CGPoint(x: st.normalizedX, y: st.normalizedY)
            let stRect = stickerPixelRect(
                centerNormalized: stCenter,
                scale: st.scale,
                canvasSize: canvasSize
            )

            let iou = rectIoU(candRect, stRect)
            if iou > 0 {
                penalty += iou * 2.5
            }

            let dxPx = Double((candidateCenter.x - st.normalizedX) * w)
            let dyPx = Double((candidateCenter.y - st.normalizedY) * h)
            let distPx = hypot(dxPx, dyPx)
            let minSepPx = Double(candRect.width + stRect.width) * 0.62
            if distPx < minSepPx {
                penalty += (minSepPx - distPx) / max(1.0, minSepPx)
            }
        }
        return penalty
    }

    private static func computeSlotClutterGrid(
        cgImage: CGImage,
        isMirrored: Bool,
        cropOffsetX: CGFloat,
        cropOffsetY: CGFloat,
        zoomScale: CGFloat,
        slotRect: CGRect
    ) -> [Float] {
        let dim = 48
        let cells = 8
        let graySpace = CGColorSpaceCreateDeviceGray()
        var pixels = [UInt8](repeating: 128, count: dim * dim)
        let ok: Bool = pixels.withUnsafeMutableBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: ptr,
                      width: dim,
                      height: dim,
                      bitsPerComponent: 8,
                      bytesPerRow: dim,
                      space: graySpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .low
            let imgW = CGFloat(max(1, cgImage.width))
            let imgH = CGFloat(max(1, cgImage.height))
            let slotW = max(1.0, slotRect.width)
            let slotH = max(1.0, slotRect.height)
            let dstW = CGFloat(dim)
            let dstH = CGFloat(dim)
            let slotFill = max(slotW / imgW, slotH / imgH) * max(1.0, min(2.0, zoomScale))
            let drawW = (imgW * slotFill / slotW) * dstW
            let drawH = (imgH * slotFill / slotH) * dstH
            let maxPanX = max(0.0, (drawW - dstW) * 0.5)
            let maxPanY = max(0.0, (drawH - dstH) * 0.5)
            let dx = (dstW - drawW) * 0.5 + cropOffsetX * maxPanX
            let dy = (dstH - drawH) * 0.5 - cropOffsetY * maxPanY
            ctx.saveGState()
            if isMirrored {
                ctx.translateBy(x: dstW, y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }
            ctx.draw(cgImage, in: CGRect(x: dx, y: dy, width: drawW, height: drawH))
            ctx.restoreGState()
            return true
        }
        guard ok else { return [Float](repeating: 0.25, count: cells * cells) }

        var grid = [Float](repeating: 0.0, count: cells * cells)
        let block = dim / cells
        for cy in 0..<cells {
            for cx in 0..<cells {
                var sum: Float = 0
                var count = 0
                for py in (cy * block)..<((cy + 1) * block) {
                    // CGContext bottom-left origin -> flip to top-left row order
                    let row = dim - 1 - py
                    let y0 = max(0, row - 1)
                    let y1 = min(dim - 1, row + 1)
                    for px in (cx * block)..<((cx + 1) * block) {
                        let x0 = max(0, px - 1)
                        let x1 = min(dim - 1, px + 1)
                        let gx = abs(Int(pixels[row * dim + x1]) - Int(pixels[row * dim + x0]))
                        let gy = abs(Int(pixels[y1 * dim + px]) - Int(pixels[y0 * dim + px]))
                        sum += Float(gx + gy) / 510.0
                        count += 1
                    }
                }
                let avg = count > 0 ? (sum / Float(count)) : 0
                grid[cy * cells + cx] = min(1.0, avg * 2.8)
            }
        }
        return grid
    }

    private static func sampleClutter(grid: [Float], u: CGFloat, v: CGFloat) -> Float {
        guard grid.count == 64 else { return 0.25 }
        let cx = max(0, min(7, Int((u * 8.0).rounded(.down))))
        let cy = max(0, min(7, Int((v * 8.0).rounded(.down))))
        return grid[cy * 8 + cx]
    }

    private static func expandedFaceExclusionPixelRect(
        _ faceBoxNorm: CGRect,
        canvasSize: CGSize,
        allowCrownAboveFace: Bool
    ) -> CGRect {
        let raw = facePixelRect(faceBoxNorm, canvasSize: canvasSize)
        if allowCrownAboveFace {
            let padX = raw.width * 0.06
            let padBot = raw.height * 0.08
            return CGRect(
                x: raw.minX - padX,
                y: raw.minY,
                width: raw.width + padX * 2.0,
                height: raw.height + padBot
            )
        }
        let padX = raw.width * 0.14
        let padTop = raw.height * 0.20
        let padBot = raw.height * 0.10
        return CGRect(
            x: raw.minX - padX,
            y: raw.minY - padTop,
            width: raw.width + padX * 2.0,
            height: raw.height + padTop + padBot
        )
    }

    private static func strictFaceOverlapRatio(
        candidateCenter: CGPoint,
        candidateScale: CGFloat,
        allMaps: [PhotoboothSlotSemanticMap],
        canvasSize: CGSize,
        allowCrownAboveFace: Bool
    ) -> Double {
        let candRect = stickerPixelRect(
            centerNormalized: candidateCenter,
            scale: candidateScale,
            canvasSize: canvasSize
        )
        let candArea = Double(max(1.0, candRect.width * candRect.height))
        var maxRatio = 0.0
        for map in allMaps {
            for face in map.faces {
                let excl = expandedFaceExclusionPixelRect(
                    face.faceBoxInStrip,
                    canvasSize: canvasSize,
                    allowCrownAboveFace: allowCrownAboveFace
                )
                let inter = candRect.intersection(excl)
                if !inter.isNull && !inter.isEmpty {
                    let ratio = Double(inter.width * inter.height) / candArea
                    if ratio > maxRatio {
                        maxRatio = ratio
                    }
                }
            }
        }
        return maxRatio
    }

    private static func qrStampOverlapPenalty(
        candidateCenter: CGPoint,
        candidateScale: CGFloat,
        config: PhotoboothStripConfig,
        canvasSize: CGSize
    ) -> Double {
        guard config.showQRStamp else { return 0.0 }
        let w = max(1.0, canvasSize.width)
        let h = max(1.0, canvasSize.height)
        let candRect = stickerPixelRect(
            centerNormalized: candidateCenter,
            scale: candidateScale,
            canvasSize: canvasSize
        )
        let qrSide = min(w * 0.18, h * 0.10)
        var qrRects: [CGRect] = []
        if config.layout == .photoTime6Cut {
            let x = (config.qrPosition == .footerLeft) ? (w * 0.03) : (w - w * 0.03 - qrSide)
            qrRects.append(CGRect(x: x, y: h * 0.01, width: qrSide, height: qrSide))
        } else if config.qrPosition == .topCorner {
            qrRects.append(CGRect(x: w - w * 0.04 - qrSide, y: h * 0.015, width: qrSide, height: qrSide))
        } else if config.layout == .twin2x4 {
            let halfW = w * 0.5
            let side = min(halfW * 0.24, h * 0.085)
            let y = h - side - h * 0.015
            for col in 0..<2 {
                let x0 = CGFloat(col) * halfW
                let x = (config.qrPosition == .footerLeft) ? (x0 + halfW * 0.05) : (x0 + halfW - halfW * 0.05 - side)
                qrRects.append(CGRect(x: x, y: y, width: side, height: side))
            }
        } else {
            let y = h - qrSide - h * 0.015
            let x = (config.qrPosition == .footerLeft) ? (w * 0.04) : (w - w * 0.04 - qrSide)
            qrRects.append(CGRect(x: x, y: y, width: qrSide, height: qrSide))
        }
        var pen = 0.0
        for qr in qrRects {
            pen += rectIoU(candRect, qr.insetBy(dx: -8, dy: -8)) * 3.0
        }
        return pen
    }

    private static func minPixelDistanceToExpandedFaces(
        _ point: CGPoint,
        faces: [PhotoboothSlotSemanticMap.FaceAnchors],
        canvasSize: CGSize
    ) -> CGFloat {
        let w = max(1.0, canvasSize.width)
        let h = max(1.0, canvasSize.height)
        guard !faces.isEmpty else { return hypot(w, h) }
        let px = point.x * w
        let py = point.y * h
        var best = CGFloat.greatestFiniteMagnitude
        for f in faces {
            let box = expandedFaceExclusionPixelRect(f.faceBoxInStrip, canvasSize: canvasSize, allowCrownAboveFace: false)
            let cx = max(box.minX, min(px, box.maxX))
            let cy = max(box.minY, min(py, box.maxY))
            let d = hypot(px - cx, py - cy)
            if d < best { best = d }
        }
        return best
    }

    private static func centroid(of points: [CGPoint]) -> CGPoint? {
        guard !points.isEmpty else { return nil }
        var sx: CGFloat = 0
        var sy: CGFloat = 0
        for p in points {
            sx += p.x
            sy += p.y
        }
        let inv = 1.0 / CGFloat(points.count)
        return CGPoint(x: sx * inv, y: sy * inv)
    }

    private static func clampScale(_ value: CGFloat, min minV: CGFloat, max maxV: CGFloat) -> CGFloat {
        max(minV, min(maxV, value))
    }

    private static func clampFloat(_ value: Float, min minV: Float, max maxV: Float) -> Float {
        max(minV, min(maxV, value))
    }

    private static func clampDouble(_ value: Double, min minV: Double, max maxV: Double) -> Double {
        max(minV, min(maxV, value))
    }

    private static func fallbackCenterPoint(
        config: PhotoboothStripConfig,
        restrictToLeftHalf: Bool
    ) -> CGPoint {
        let size = config.layout.canvasSize
        let rects = config.layout.slotRects(in: size, marginScale: config.marginScale)
        if let first = rects.first {
            let rawX = first.maxX / max(1.0, size.width) - 0.08
            let x = restrictToLeftHalf ? min(0.45, rawX) : rawX
            let y = first.minY / max(1.0, size.height) + 0.08
            return CGPoint(x: x, y: y)
        }
        return CGPoint(x: restrictToLeftHalf ? 0.25 : 0.5, y: 0.5)
    }
}

// MARK: - Vector Studio QR Code Engine (Pure CoreGraphics + CoreImage + CoreText — Shared iOS & macOS CI)

/// Bộ vẽ mã QR vector sắc nét chuẩn máy in Photobooth Hàn Quốc (300 DPI) hỗ trợ 4 kiểu hiển thị
/// (`Chấm tròn`, `Hạt mịn`, `Tem Studio`, `Cổ điển`) với bảng mực hòa hợp từng khung in (tương phản > 14:1)
/// và vùng tĩnh (quiet zone) đạt chuẩn ISO 18004 để mọi camera điện thoại quét tức thì trên 100% khung.
public enum PhotoboothQRCodeEngine {
    public struct Matrix: Sendable {
        public let size: Int
        public let modules: [Bool]
    }

    private static let sharedCIContext: CIContext = {
        CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
    }()

    private final class QRCardCache: @unchecked Sendable {
        private let lock = NSLock()
        private let maxEntries = 36
        private var store: [String: CGImage] = [:]
        private var order: [String] = []

        func get(_ key: String) -> CGImage? {
            lock.lock()
            defer { lock.unlock() }
            guard let img = store[key] else { return nil }
            if let idx = order.firstIndex(of: key) {
                order.remove(at: idx)
            }
            order.append(key)
            return img
        }

        func set(_ image: CGImage, for key: String) {
            lock.lock()
            defer { lock.unlock() }
            store[key] = image
            if let idx = order.firstIndex(of: key) {
                order.remove(at: idx)
            }
            order.append(key)
            while order.count > maxEntries {
                let evicted = order.removeFirst()
                store.removeValue(forKey: evicted)
            }
        }
    }

    private static let cardCache = QRCardCache()

    /// Trích xuất ma trận bit QR thật từ `CIQRCodeGenerator` (`row = 0` là cạnh trên nhìn thấy).
    public static func extractQRMatrix(payload: String) -> Matrix? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = trimmed.isEmpty ? "ALIGN STUDIO" : trimmed
        guard let data = message.data(using: .utf8),
              let qrFilter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        qrFilter.setValue(data, forKey: "inputMessage")
        // Dùng mức sửa lỗi Q (25%) cho URL/lời nhắn ngắn-vừa để nét chấm tròn/hạt mịn quét siêu nhạy;
        // tự chuyển M (15%) khi chuỗi dài > 80 byte để kích thước từng chấm không bị quá nhỏ.
        qrFilter.setValue(data.count <= 80 ? "Q" : "M", forKey: "inputCorrectionLevel")
        guard let rawCI = qrFilter.outputImage else { return nil }

        let extent = rawCI.extent.integral
        let size = Int(extent.width)
        guard size >= 21, size == Int(extent.height),
              let rawCG = sharedCIContext.createCGImage(rawCI, from: extent) else {
            return nil
        }

        var bytes = [UInt8](repeating: 255, count: size * size)
        let graySpace = CGColorSpaceCreateDeviceGray()
        let ok: Bool = bytes.withUnsafeMutableBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: ptr,
                      width: size,
                      height: size,
                      bitsPerComponent: 8,
                      bytesPerRow: size,
                      space: graySpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .none
            ctx.draw(rawCG, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard ok else { return nil }

        let rawModules = bytes.map { $0 < 128 }

        // Tự động cắt bỏ viền trắng quiet-zone có sẵn của CIQRCodeGenerator (mặc định Apple thêm 1 module trắng mỗi cạnh)
        // để thu được đúng ma trận QR chuẩn ISO 18004 (21×21, 25×25, 29×29...) với 3 mắt finder nằm chính xác tại (0,0), (0,N-7), (N-7,0).
        var minR = size
        var maxR = -1
        var minC = size
        var maxC = -1
        for r in 0..<size {
            let rowBase = r * size
            for c in 0..<size {
                if rawModules[rowBase + c] {
                    if r < minR { minR = r }
                    if r > maxR { maxR = r }
                    if c < minC { minC = c }
                    if c > maxC { maxC = c }
                }
            }
        }
        guard maxR >= minR, maxC >= minC else { return nil }
        let croppedH = maxR - minR + 1
        let croppedW = maxC - minC + 1
        guard croppedW == croppedH, croppedW >= 21 else { return nil }

        var modules = [Bool](repeating: false, count: croppedW * croppedH)
        for r in 0..<croppedH {
            let srcBase = (minR + r) * size + minC
            let dstBase = r * croppedW
            for c in 0..<croppedW {
                modules[dstBase + c] = rawModules[srcBase + c]
            }
        }
        return Matrix(size: croppedW, modules: modules)
    }

    public static func renderStudioQRCard(
        payload: String,
        style: PhotoboothQRStyle,
        frameStyle: PhotoboothFrameStyle,
        pixelSize: Int = 256
    ) -> CGImage? {
        let side = max(128, min(1024, pixelSize))
        let trimmedKey = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheKey = "\(trimmedKey)|\(style.rawValue)|\(frameStyle.rawValue)|\(side)"
        if let cached = cardCache.get(cacheKey) {
            return cached
        }
        guard let matrix = extractQRMatrix(payload: payload) else { return nil }
        let fSide = CGFloat(side)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let cg = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)

        let ink = frameStyle.qrInkRGB
        let fgColor = CGColor(colorSpace: cs, components: [ink.r, ink.g, ink.b, 1.0])
            ?? CGColor(gray: 0.06, alpha: 1.0)
        let bgColor = frameStyle.usesLightInk
            ? (CGColor(colorSpace: cs, components: [0.992, 0.992, 0.988, 1.0]) ?? CGColor(gray: 0.99, alpha: 1.0))
            : (CGColor(colorSpace: cs, components: [0.996, 0.994, 0.990, 1.0]) ?? CGColor(gray: 0.99, alpha: 1.0))
        let borderColor = CGColor(colorSpace: cs, components: [ink.r, ink.g, ink.b, frameStyle.usesLightInk ? 0.16 : 0.22])
            ?? CGColor(gray: 0.20, alpha: 0.20)
        let accentLineColor = CGColor(colorSpace: cs, components: [ink.r, ink.g, ink.b, 0.30])
            ?? CGColor(gray: 0.20, alpha: 0.30)

        let fullRect = CGRect(x: 0, y: 0, width: fSide, height: fSide)

        // 1. Nền giấy tĩnh tương phản cao chuẩn góc vuông 90° (không bo tròn thô) + viền mảnh đồng bộ tông khung
        cg.setFillColor(bgColor)
        cg.fill(fullRect)

        let borderW = max(1.0, fSide * 0.0075)
        cg.setStrokeColor(borderColor)
        cg.setLineWidth(borderW)
        cg.stroke(fullRect.insetBy(dx: borderW * 0.5, dy: borderW * 0.5))

        // 2. Xác định vùng ma trận QR & dải chân "SCAN" (cho kiểu Tem Studio)
        let labelBandH: CGFloat = (style == .framedCard) ? (fSide * 0.145) : 0.0
        let qrBoxTopY = labelBandH
        let qrBoxH = fSide - labelBandH
        let quietRatio: CGFloat = (style == .framedCard) ? 0.115 : 0.112
        let availSide = min(fSide, qrBoxH)
        let quietPad = max(8.0, availSide * quietRatio)
        let matrixSide = max(32.0, availSide - quietPad * 2.0)
        let cell = matrixSide / CGFloat(matrix.size)
        let originX = (fSide - matrixSide) * 0.5
        let originY = qrBoxTopY + (qrBoxH - matrixSide) * 0.5

        // Chi tiết khung tem Studio tối giản (4 dấu căn góc nằm ngoài vùng tĩnh quiet-zone + vạch mảnh + chữ SCAN sắc nét)
        if style == .framedCard {
            let tickInset = max(3.0, fSide * 0.024)
            let tickLen = max(5.0, fSide * 0.038)
            cg.saveGState()
            cg.setStrokeColor(accentLineColor)
            cg.setLineWidth(max(1.0, fSide * 0.0085))
            // Trên-trái & Trên-phải
            let topY = fSide - tickInset
            let botY = labelBandH + tickInset * 0.5
            let leftX = tickInset
            let rightX = fSide - tickInset
            let corners: [(CGPoint, CGPoint, CGPoint)] = [
                (CGPoint(x: leftX, y: topY - tickLen), CGPoint(x: leftX, y: topY), CGPoint(x: leftX + tickLen, y: topY)),
                (CGPoint(x: rightX - tickLen, y: topY), CGPoint(x: rightX, y: topY), CGPoint(x: rightX, y: topY - tickLen)),
                (CGPoint(x: leftX, y: botY + tickLen), CGPoint(x: leftX, y: botY), CGPoint(x: leftX + tickLen, y: botY)),
                (CGPoint(x: rightX - tickLen, y: botY), CGPoint(x: rightX, y: botY), CGPoint(x: rightX, y: botY + tickLen))
            ]
            for (p0, p1, p2) in corners {
                cg.move(to: p0)
                cg.addLine(to: p1)
                cg.addLine(to: p2)
            }
            cg.strokePath()

            // Đường phân cách mảnh trên chữ SCAN
            cg.setStrokeColor(borderColor)
            cg.setLineWidth(max(0.75, fSide * 0.005))
            cg.move(to: CGPoint(x: fSide * 0.14, y: labelBandH))
            cg.addLine(to: CGPoint(x: fSide * 0.86, y: labelBandH))
            cg.strokePath()
            cg.restoreGState()

            drawCoreTextScanLabel(
                in: cg,
                text: "SCAN",
                bandRect: CGRect(x: 0, y: 0, width: fSide, height: labelBandH),
                inkColor: fgColor
            )
        }

        // 3. Vẽ 3 mắt định vị (Finder Patterns 7×7) bằng đường vector sắc nét
        let n = matrix.size
        let finderOrigins: [(row: Int, col: Int)] = [
            (0, 0),
            (0, n - 7),
            (n - 7, 0)
        ]
        for (fRow, fCol) in finderOrigins {
            let fx = originX + CGFloat(fCol) * cell
            // Row fRow..<(fRow+7) từ trên xuống -> trong tọa độ CG (y tăng lên), cạnh dưới nằm tại (n - fRow - 7)
            let fy = originY + CGFloat(n - fRow - 7) * cell
            let outerRect = CGRect(x: fx, y: fy, width: cell * 7.0, height: cell * 7.0)
            let midRect = outerRect.insetBy(dx: cell, dy: cell)
            let innerRect = outerRect.insetBy(dx: cell * 2.0, dy: cell * 2.0)

            let outerR: CGFloat = (style == .classicSharp) ? 0.0 : cell * 1.65
            let midR: CGFloat = (style == .classicSharp) ? 0.0 : cell * 1.05
            let innerR: CGFloat = (style == .classicSharp) ? 0.0 : cell * 0.72

            fillRoundedRect(cg: cg, rect: outerRect, radius: outerR, color: fgColor)
            fillRoundedRect(cg: cg, rect: midRect, radius: midR, color: bgColor)
            fillRoundedRect(cg: cg, rect: innerRect, radius: innerR, color: fgColor)
        }

        // 4. Vẽ các mô-đun dữ liệu QR theo phong cách đã chọn
        cg.setFillColor(fgColor)
        for row in 0..<n {
            for col in 0..<n {
                guard matrix.modules[row * n + col] else { continue }
                if isInsideFinderPattern(row: row, col: col, size: n) { continue }

                let cx = originX + CGFloat(col) * cell
                let cy = originY + CGFloat(n - 1 - row) * cell
                let cellRect = CGRect(x: cx, y: cy, width: cell, height: cell)

                switch style {
                case .classicSharp:
                    let overlap = cell * 0.018
                    cg.fill(cellRect.insetBy(dx: -overlap, dy: -overlap))
                case .softDots:
                    let inset = cell * 0.08
                    cg.fillEllipse(in: cellRect.insetBy(dx: inset, dy: inset))
                case .liquidPill:
                    let inset = cell * 0.075
                    let pill = cellRect.insetBy(dx: inset, dy: inset)
                    let r = min(pill.width, pill.height) * 0.5
                    cg.addPath(CGPath(roundedRect: pill, cornerWidth: r, cornerHeight: r, transform: nil))
                    cg.fillPath()
                    if col + 1 < n, !isInsideFinderPattern(row: row, col: col + 1, size: n),
                       matrix.modules[row * n + (col + 1)] {
                        cg.fill(CGRect(x: cellRect.midX, y: pill.minY, width: cell, height: pill.height))
                    }
                    if row + 1 < n, !isInsideFinderPattern(row: row + 1, col: col, size: n),
                       matrix.modules[(row + 1) * n + col] {
                        cg.fill(CGRect(x: pill.minX, y: cellRect.midY - cell, width: pill.width, height: cell))
                    }
                case .studioRounded, .framedCard:
                    let inset = cell * 0.055
                    let dotRect = cellRect.insetBy(dx: inset, dy: inset)
                    let r = min(dotRect.width * 0.5, cell * 0.34)
                    let path = CGPath(roundedRect: dotRect, cornerWidth: r, cornerHeight: r, transform: nil)
                    cg.addPath(path)
                    cg.fillPath()
                }
            }
        }

        guard let out = cg.makeImage() else { return nil }
        cardCache.set(out, for: cacheKey)
        return out
    }

    private static func isInsideFinderPattern(row: Int, col: Int, size: Int) -> Bool {
        if row < 7 && col < 7 { return true }
        if row < 7 && col >= size - 7 { return true }
        if row >= size - 7 && col < 7 { return true }
        return false
    }

    private static func fillRoundedRect(cg: CGContext, rect: CGRect, radius: CGFloat, color: CGColor) {
        cg.setFillColor(color)
        let r = min(radius, min(rect.width, rect.height) * 0.5)
        if r <= 0.1 {
            cg.fill(rect)
        } else {
            let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
            cg.addPath(path)
            cg.fillPath()
        }
    }

    private static func drawCoreTextScanLabel(
        in cg: CGContext,
        text: String,
        bandRect: CGRect,
        inkColor: CGColor
    ) {
        let fontSize = max(7.0, bandRect.height * 0.54)
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): inkColor,
            NSAttributedString.Key(kCTKernAttributeName as String): NSNumber(value: Double(fontSize * 0.28))
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))

        let tx = bandRect.midX - lineWidth * 0.5
        let ty = bandRect.midY - (ascent - descent) * 0.5
        cg.saveGState()
        cg.textMatrix = .identity
        cg.textPosition = CGPoint(x: tx, y: ty)
        CTLineDraw(line, cg)
        cg.restoreGState()
    }
}

public enum PhotoboothPrintSheetComposer {

    public static func composeColorPrintSheet(
        stripCG: CGImage,
        layout: PhotoboothLayout,
        paper: PhotoboothPrintPaperSize,
        includeSafeMargin: Bool = true,
        includeCutGuides: Bool = true,
        maxPreviewDimension: CGFloat? = nil
    ) -> CGImage? {
        let stripAspect = CGFloat(max(1, stripCG.width)) / CGFloat(max(1, stripCG.height))
        let plan = PhotoboothPrintSheetPlan.make(
            stripAspectRatio: stripAspect,
            layout: layout,
            paper: paper,
            includeSafeMargin: includeSafeMargin
        )

        let fullW = plan.sheetSizePx.width
        let fullH = plan.sheetSizePx.height
        let scale: CGFloat
        if let maxDim = maxPreviewDimension, maxDim > 64.0 {
            scale = min(1.0, maxDim / max(fullW, fullH))
        } else {
            scale = 1.0
        }

        let outW = max(1, Int((fullW * scale).rounded()))
        let outH = max(1, Int((fullH * scale).rounded()))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let cg = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let fOutW = CGFloat(outW)
        let fOutH = CGFloat(outH)
        cg.interpolationQuality = .high
        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)

        let white = CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 1.0]) ?? CGColor(gray: 1.0, alpha: 1.0)
        cg.setFillColor(white)
        cg.fill(CGRect(x: 0, y: 0, width: fOutW, height: fOutH))

        for cell in plan.cellRects {
            let sx = cell.minX * scale
            let syTop = cell.minY * scale
            let sw = cell.width * scale
            let sh = cell.height * scale
            let drawRect = CGRect(x: sx, y: fOutH - (syTop + sh), width: sw, height: sh)
            cg.draw(stripCG, in: drawRect)
        }

        if includeCutGuides {
            drawPrintCutGuides(cg: cg, plan: plan, scale: scale, fOutH: fOutH, colorSpace: cs)
        }

        return cg.makeImage()
    }

    public static func encode300DPIPrintJPEGData(cgImage: CGImage, quality: CGFloat = 0.96) -> Data? {
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let clampedQuality = max(0.75, min(1.0, quality))
        let jfif: [CFString: Any] = [
            kCGImagePropertyJFIFDensityUnit: 1,
            kCGImagePropertyJFIFXDensity: 300,
            kCGImagePropertyJFIFYDensity: 300
        ]
        let tiff: [CFString: Any] = [
            kCGImagePropertyTIFFXResolution: 300,
            kCGImagePropertyTIFFYResolution: 300,
            kCGImagePropertyTIFFResolutionUnit: 2
        ]
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: clampedQuality,
            kCGImagePropertyDPIWidth: 300,
            kCGImagePropertyDPIHeight: 300,
            kCGImagePropertyJFIFDictionary: jfif,
            kCGImagePropertyTIFFDictionary: tiff
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    private static func drawPrintCutGuides(
        cg: CGContext,
        plan: PhotoboothPrintSheetPlan,
        scale: CGFloat,
        fOutH: CGFloat,
        colorSpace: CGColorSpace
    ) {
        let hairlineColor = CGColor(colorSpace: colorSpace, components: [0.58, 0.58, 0.60, 0.55])
            ?? CGColor(gray: 0.58, alpha: 0.55)
        let cropColor = CGColor(colorSpace: colorSpace, components: [0.35, 0.35, 0.38, 0.72])
            ?? CGColor(gray: 0.35, alpha: 0.72)

        cg.saveGState()
        cg.setStrokeColor(hairlineColor)
        cg.setLineWidth(max(0.75, 1.2 * scale))

        for cell in plan.cellRects {
            let sx = cell.minX * scale
            let syTop = cell.minY * scale
            let sw = cell.width * scale
            let sh = cell.height * scale
            let r = CGRect(x: sx, y: fOutH - (syTop + sh), width: sw, height: sh)
            cg.stroke(r)
        }

        // Subtle dashed scissor lines between tiled copies
        if plan.columns > 1 || plan.rows > 1 {
            cg.setStrokeColor(cropColor)
            cg.setLineWidth(max(0.75, 1.3 * scale))
            cg.setLineDash(phase: 0, lengths: [max(4.0, 12.0 * scale), max(3.0, 9.0 * scale)])

            if plan.columns > 1 {
                for c in 0..<(plan.columns - 1) {
                    let leftCell = plan.cellRects[c]
                    let rightCell = plan.cellRects[c + 1]
                    let midX = ((leftCell.maxX + rightCell.minX) * 0.5) * scale
                    cg.move(to: CGPoint(x: midX, y: 0))
                    cg.addLine(to: CGPoint(x: midX, y: fOutH))
                }
            }
            if plan.rows > 1 {
                for r in 0..<(plan.rows - 1) {
                    let topCell = plan.cellRects[r * plan.columns]
                    let botCell = plan.cellRects[(r + 1) * plan.columns]
                    let midYTop = ((topCell.maxY + botCell.minY) * 0.5) * scale
                    let cgY = fOutH - midYTop
                    cg.move(to: CGPoint(x: 0, y: cgY))
                    cg.addLine(to: CGPoint(x: plan.sheetSizePx.width * scale, y: cgY))
                }
            }
            cg.strokePath()
        }
        cg.restoreGState()
    }
}
