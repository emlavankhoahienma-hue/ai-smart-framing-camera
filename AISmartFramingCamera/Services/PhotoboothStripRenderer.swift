import Foundation
import UIKit
import CoreGraphics
import CoreImage

// MARK: - On-Device CoreImage Color Grading, Film Grain & Scannable QR Engine

/// Bộ xử lý màu phim on-device (`PhotoboothColorLook`), hạt phim GPU (`CIRandomGenerator`) và mã QR thật (`CIQRCodeGenerator`).
/// An toàn đa luồng (`CIContext` thread-safe theo tài liệu Apple CoreImage).
public enum PhotoboothColorGradingEngine {
    private static let ciContext: CIContext = {
        let options: [CIContextOption: Any] = [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false,
            .highQualityDownsample: true
        ]
        if let mtlDevice = UnifiedMetalColorEngine.shared.device {
            return CIContext(mtlDevice: mtlDevice, options: options)
        }
        return CIContext(options: options)
    }()

    public static func clearCaches() {
        ciContext.clearCaches()
    }

    /// Áp bộ màu `PhotoboothColorLook` bằng CoreImage với thanh cường độ mượt `0.0...1.0` (`CIColorMatrix` alpha + `CISourceOverCompositing`).
    public static func apply(
        look: PhotoboothColorLook,
        intensity: Double,
        to cgImage: CGImage
    ) -> CGImage {
        let alpha = CGFloat(min(1.0, max(0.0, intensity)))
        guard look != .original, alpha > 0.005 else { return cgImage }

        let base = CIImage(cgImage: cgImage)
        let extent = base.extent
        guard extent.width > 4, extent.height > 4 else { return cgImage }

        func colorControls(_ img: CIImage, sat: CGFloat = 1.0, bright: CGFloat = 0.0, contrast: CGFloat = 1.0) -> CIImage {
            guard let f = CIFilter(name: "CIColorControls") else { return img }
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(sat, forKey: kCIInputSaturationKey)
            f.setValue(bright, forKey: kCIInputBrightnessKey)
            f.setValue(contrast, forKey: kCIInputContrastKey)
            return f.outputImage ?? img
        }

        func tempTint(_ img: CIImage, temp: CGFloat, tint: CGFloat) -> CIImage {
            guard let f = CIFilter(name: "CITemperatureAndTint") else { return img }
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(CIVector(x: 6500, y: 0), forKey: "inputNeutral")
            f.setValue(CIVector(x: temp, y: tint), forKey: "inputTargetNeutral")
            return f.outputImage ?? img
        }

        func vignette(_ img: CIImage, intensity: CGFloat, radius: CGFloat) -> CIImage {
            guard let f = CIFilter(name: "CIVignette") else { return img }
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(intensity, forKey: kCIInputIntensityKey)
            f.setValue(radius, forKey: kCIInputRadiusKey)
            return f.outputImage ?? img
        }

        var graded = base
        switch look {
        case .original:
            return cgImage

        case .seoulClear:
            if let exp = CIFilter(name: "CIExposureAdjust") {
                exp.setValue(graded, forKey: kCIInputImageKey)
                exp.setValue(0.14, forKey: kCIInputEVKey)
                graded = exp.outputImage ?? graded
            }
            if let hs = CIFilter(name: "CIHighlightShadowAdjust") {
                hs.setValue(graded, forKey: kCIInputImageKey)
                hs.setValue(0.26, forKey: "inputShadowAmount")
                hs.setValue(0.94, forKey: "inputHighlightAmount")
                graded = hs.outputImage ?? graded
            }
            graded = tempTint(graded, temp: 6350, tint: 2)
            graded = colorControls(graded, sat: 0.96, bright: 0.01, contrast: 1.03)

        case .filmCream:
            if let fade = CIFilter(name: "CIPhotoEffectFade") {
                fade.setValue(graded, forKey: kCIInputImageKey)
                if let faded = fade.outputImage {
                    graded = blend(top: faded, over: graded, alpha: 0.32, extent: extent)
                }
            }
            graded = tempTint(graded, temp: 5950, tint: 4)
            graded = colorControls(graded, sat: 0.94, bright: 0.025, contrast: 1.04)

        case .classicChrome:
            if let chrome = CIFilter(name: "CIPhotoEffectChrome") {
                chrome.setValue(graded, forKey: kCIInputImageKey)
                if let ch = chrome.outputImage {
                    graded = blend(top: ch, over: graded, alpha: 0.68, extent: extent)
                }
            }
            graded = tempTint(graded, temp: 6600, tint: -4)
            graded = colorControls(graded, sat: 0.86, bright: 0.0, contrast: 1.08)

        case .coolTokyo:
            graded = tempTint(graded, temp: 7150, tint: -10)
            graded = colorControls(graded, sat: 0.95, bright: 0.015, contrast: 1.06)

        case .warmSunset:
            graded = tempTint(graded, temp: 5600, tint: 10)
            graded = colorControls(graded, sat: 1.10, bright: 0.01, contrast: 1.04)
            graded = vignette(graded, intensity: 0.28, radius: 1.60)

        case .softPeach:
            if let exp = CIFilter(name: "CIExposureAdjust") {
                exp.setValue(graded, forKey: kCIInputImageKey)
                exp.setValue(0.10, forKey: kCIInputEVKey)
                graded = exp.outputImage ?? graded
            }
            graded = tempTint(graded, temp: 6050, tint: 16)
            graded = colorControls(graded, sat: 0.93, bright: 0.015, contrast: 0.98)

        case .bwEditorial:
            if let tonal = CIFilter(name: "CIPhotoEffectTonal") {
                tonal.setValue(graded, forKey: kCIInputImageKey)
                graded = tonal.outputImage ?? graded
            }
            graded = colorControls(graded, sat: 0.0, bright: 0.01, contrast: 1.12)
            graded = vignette(graded, intensity: 0.30, radius: 1.60)
        }

        let finalCI: CIImage
        if alpha < 0.995 {
            finalCI = blend(top: graded, over: base, alpha: alpha, extent: extent)
        } else {
            finalCI = graded.cropped(to: extent)
        }

        return ciContext.createCGImage(finalCI, from: extent) ?? cgImage
    }

    private static func blend(top: CIImage, over bottom: CIImage, alpha: CGFloat, extent: CGRect) -> CIImage {
        guard let alphaMatrix = CIFilter(name: "CIColorMatrix"),
              let composite = CIFilter(name: "CISourceOverCompositing") else {
            return top.cropped(to: extent)
        }
        alphaMatrix.setValue(top.cropped(to: extent), forKey: kCIInputImageKey)
        alphaMatrix.setValue(CIVector(x: 1, y: 0, z: 0, w: 0), forKey: "inputRVector")
        alphaMatrix.setValue(CIVector(x: 0, y: 1, z: 0, w: 0), forKey: "inputGVector")
        alphaMatrix.setValue(CIVector(x: 0, y: 0, z: 1, w: 0), forKey: "inputBVector")
        alphaMatrix.setValue(CIVector(x: 0, y: 0, z: 0, w: alpha), forKey: "inputAVector")
        guard let modulated = alphaMatrix.outputImage else { return top.cropped(to: extent) }
        composite.setValue(modulated, forKey: kCIInputImageKey)
        composite.setValue(bottom, forKey: kCIInputBackgroundImageKey)
        return composite.outputImage?.cropped(to: extent) ?? top.cropped(to: extent)
    }

    /// Sinh kết cấu hạt phim đơn sắc bằng GPU/CoreImage (`CIRandomGenerator`) thay cho vòng lặp CPU vẽ từng ô vuông.
    internal static func renderMonochromeFilmGrain(size: CGSize) -> CGImage? {
        let w = max(16.0, round(size.width))
        let h = max(16.0, round(size.height))
        let extent = CGRect(x: 0, y: 0, width: w, height: h)
        guard let random = CIFilter(name: "CIRandomGenerator")?.outputImage else { return nil }

        let grainScale = max(1.0, min(2.0, max(w, h) / 1400.0))
        let scaled = random
            .transformed(by: CGAffineTransform(scaleX: grainScale, y: grainScale))
            .cropped(to: extent)

        guard let mono = CIFilter(name: "CIColorControls") else { return nil }
        mono.setValue(scaled, forKey: kCIInputImageKey)
        mono.setValue(0.0, forKey: kCIInputSaturationKey)
        mono.setValue(1.24, forKey: kCIInputContrastKey)
        guard let monoNoise = mono.outputImage else { return nil }

        guard let alphaMat = CIFilter(name: "CIColorMatrix") else { return nil }
        alphaMat.setValue(monoNoise, forKey: kCIInputImageKey)
        alphaMat.setValue(CIVector(x: 1, y: 0, z: 0, w: 0), forKey: "inputRVector")
        alphaMat.setValue(CIVector(x: 0, y: 1, z: 0, w: 0), forKey: "inputGVector")
        alphaMat.setValue(CIVector(x: 0, y: 0, z: 1, w: 0), forKey: "inputBVector")
        alphaMat.setValue(CIVector(x: 0, y: 0, z: 0, w: 0.14), forKey: "inputAVector")
        guard let finalNoise = alphaMat.outputImage?.cropped(to: extent) else { return nil }

        return ciContext.createCGImage(finalNoise, from: extent)
    }

    /// Sinh mã QR thật quét được 100% bằng `CIQRCodeGenerator` (`inputCorrectionLevel = "M"`).
    internal static func generateScannableQRCode(
        payload: String,
        darkColor: UIColor,
        lightColor: UIColor
    ) -> CGImage? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = trimmed.isEmpty ? "ALIGN STUDIO" : trimmed
        guard let data = message.data(using: .utf8),
              let qrFilter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        qrFilter.setValue(data, forKey: "inputMessage")
        qrFilter.setValue("M", forKey: "inputCorrectionLevel")
        guard let rawQR = qrFilter.outputImage else { return nil }

        let coloredQR: CIImage
        if let falseColor = CIFilter(name: "CIFalseColor") {
            falseColor.setValue(rawQR, forKey: kCIInputImageKey)
            falseColor.setValue(CIColor(color: darkColor), forKey: "inputColor0")
            falseColor.setValue(CIColor(color: lightColor), forKey: "inputColor1")
            coloredQR = falseColor.outputImage ?? rawQR
        } else {
            coloredQR = rawQR
        }

        let extent = coloredQR.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        return ciContext.createCGImage(coloredQR, from: extent)
    }
}

// MARK: - Photobooth 300 DPI Strip Renderer (Thread-Safe, 10 Layouts, 72 Frames, Color Look, Real QR)

/// Bộ kết xuất dải ảnh Photobooth chuẩn in 300 DPI bằng CoreGraphics + CoreImage (an toàn đa luồng ngoài `@MainActor`).
/// Hỗ trợ toàn bộ 10 Bố cục (gồm Polaroid 1 khung & Tạp chí 3 khung), 72 Khung in thật (20 chất liệu studio đóng gói sẵn),
/// Bộ màu CoreImage (`PhotoboothColorLook`), căn khung từng ô (`cropOffsetX/Y`, `zoomScale`), Sticker & Mã QR quét được thật.
public enum PhotoboothStripRenderer {
    public static func renderStrip(
        slots: [PhotoboothSlotPhoto?],
        config: PhotoboothStripConfig,
        stickers: [PlacedPhotoboothSticker],
        assetManager: PhotoboothAssetManager,
        targetWidth: CGFloat? = nil
    ) -> CGImage? {
        let baseSize = config.layout.canvasSize
        let renderScale = targetWidth.map { max(0.25, $0 / max(1.0, baseSize.width)) } ?? 1.0
        let canvasSize = CGSize(
            width: round(baseSize.width * renderScale),
            height: round(baseSize.height * renderScale)
        )

        // Tiền áp bộ màu 1 lần cho mỗi ảnh chụp duy nhất (tránh xử lý lặp lại trên bản 2×4 Đôi)
        var gradedCache: [Int: CGImage] = [:]
        if config.colorLook != .original && config.colorLookIntensity > 0.005 {
            for idx in 0..<min(slots.count, config.layout.slotCount) {
                if let slot = slots[idx] {
                    gradedCache[idx] = PhotoboothColorGradingEngine.apply(
                        look: config.colorLook,
                        intensity: config.colorLookIntensity,
                        to: slot.displayImage
                    )
                }
            }
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let uiImage = UIGraphicsImageRenderer(size: canvasSize, format: format).image { uikitCtx in
            let cg = uikitCtx.cgContext
            let w = canvasSize.width
            let fullRect = CGRect(origin: .zero, size: canvasSize)

            // 1. Nền Khung & Chất liệu giấy/vải studio thật
            drawEditorialFrameBackground(
                cg: cg,
                rect: fullRect,
                config: config,
                assetManager: assetManager
            )

            // 2. Vẽ từng ô ảnh chuẩn tỷ lệ Aspect-Fill với căn khung (cropOffsetX/Y, zoomScale) & góc vuông sắc cạnh 90° (cấm bo tròn)
            let slotRects = config.layout.slotRects(in: canvasSize, marginScale: config.marginScale)

            for (rectIdx, rect) in slotRects.enumerated() {
                let photoIdx = config.layout.photoIndex(forRenderedRectIndex: rectIdx)
                cg.saveGState()
                cg.clip(to: rect)

                if photoIdx < slots.count, let slot = slots[photoIdx] {
                    let sourceCG = gradedCache[photoIdx] ?? slot.displayImage
                    drawAspectFillCGImage(
                        sourceCG,
                        in: rect,
                        mirrored: slot.isMirrored,
                        cropOffsetX: slot.cropOffsetX,
                        cropOffsetY: slot.cropOffsetY,
                        zoomScale: slot.zoomScale,
                        context: cg
                    )
                } else {
                    UIColor(white: config.frameStyle.usesLightInk ? 0.14 : 0.90, alpha: 1.0).setFill()
                    cg.fill(rect)
                }
                cg.restoreGState()
            }

            // Viền ô ảnh, số thứ tự khung phim, dấu contact sheet, đường cắt đôi & chi tiết biên tập đồng nhất
            drawSlotDecorations(cg: cg, slotRects: slotRects, config: config, canvasWidth: w)
            drawTwinCutLine(cg: cg, canvasSize: canvasSize, config: config)
            drawEditorialFrameOverDetails(cg: cg, rect: fullRect, slotRects: slotRects, config: config)

            // 3. Chân trang biên tập (Logo / Mã QR quét được thật / Caption / Phụ đề / Date Stamp / Mã vạch)
            drawEditorialFooter(
                cg: cg,
                rect: fullRect,
                slotRects: slotRects,
                config: config
            )

            // 4. Sticker Trang Trí
            drawStickersList(cg: cg, stickers: stickers, assetManager: assetManager, canvasSize: canvasSize)

            // 5. Hiệu ứng bề mặt giấy in (Bóng kính / Hạt phim GPU CoreImage)
            drawPaperFinishOverlay(cg: cg, rect: fullRect, finish: config.paperFinish)
        }
        return uiImage.cgImage
    }

    /// Kết xuất đồng nhất nền khung + toàn bộ viền/chỉ mục/họa tiết + chân trang + chất giấy (dùng chung cho Video Tua Nhanh để khớp 100% với bản in tĩnh).
    public static func renderFrameBackgroundAndFooter(
        config: PhotoboothStripConfig,
        assetManager: PhotoboothAssetManager,
        canvasSize: CGSize
    ) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let fullRect = CGRect(origin: .zero, size: canvasSize)
        let slotRects = config.layout.slotRects(in: canvasSize, marginScale: config.marginScale)

        let img = UIGraphicsImageRenderer(size: canvasSize, format: format).image { uikitCtx in
            let cg = uikitCtx.cgContext
            drawEditorialFrameBackground(cg: cg, rect: fullRect, config: config, assetManager: assetManager)
            drawSlotDecorations(cg: cg, slotRects: slotRects, config: config, canvasWidth: canvasSize.width)
            drawTwinCutLine(cg: cg, canvasSize: canvasSize, config: config)
            drawEditorialFrameOverDetails(cg: cg, rect: fullRect, slotRects: slotRects, config: config)
            drawEditorialFooter(cg: cg, rect: fullRect, slotRects: slotRects, config: config)
            drawPaperFinishOverlay(cg: cg, rect: fullRect, finish: config.paperFinish)
        }
        return img.cgImage
    }

    /// Kết xuất lớp phủ trong suốt chứa viền ô, dấu proof, họa tiết nổi & bề mặt giấy để phủ lên trên video các ô đang chuyển động (giữ đồng nhất 100% giữa ảnh tĩnh và Timelapse).
    public static func renderFrameOverDetailsOverlay(
        config: PhotoboothStripConfig,
        canvasSize: CGSize
    ) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let fullRect = CGRect(origin: .zero, size: canvasSize)
        let slotRects = config.layout.slotRects(in: canvasSize, marginScale: config.marginScale)

        let img = UIGraphicsImageRenderer(size: canvasSize, format: format).image { uikitCtx in
            let cg = uikitCtx.cgContext
            drawSlotDecorations(cg: cg, slotRects: slotRects, config: config, canvasWidth: canvasSize.width)
            drawEditorialFrameOverDetails(cg: cg, rect: fullRect, slotRects: slotRects, config: config)
            drawPaperFinishOverlay(cg: cg, rect: fullRect, finish: config.paperFinish)
        }
        return img.cgImage
    }

    /// Kết xuất riêng lớp Sticker nền trong suốt (vẽ 1 lần rồi phủ lên mỗi khung hình Video Tua Nhanh).
    public static func renderStickersOverlay(
        stickers: [PlacedPhotoboothSticker],
        assetManager: PhotoboothAssetManager,
        canvasSize: CGSize
    ) -> CGImage? {
        guard !stickers.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false

        let img = UIGraphicsImageRenderer(size: canvasSize, format: format).image { uikitCtx in
            drawStickersList(cg: uikitCtx.cgContext, stickers: stickers, assetManager: assetManager, canvasSize: canvasSize)
        }
        return img.cgImage
    }

    private static func drawStickersList(
        cg: CGContext,
        stickers: [PlacedPhotoboothSticker],
        assetManager: PhotoboothAssetManager,
        canvasSize: CGSize
    ) {
        let w = canvasSize.width
        let h = canvasSize.height
        for sticker in stickers {
            guard let stUI = assetManager.cachedImage(for: sticker.assetSource, id: sticker.assetID),
                  let stCG = stUI.cgImage else { continue }
            let targetW = max(12.0, w * sticker.scale)
            let aspect = CGFloat(stCG.height) / CGFloat(max(1, stCG.width))
            let targetH = targetW * aspect
            let cx = sticker.normalizedX * w
            let cy = sticker.normalizedY * h

            cg.saveGState()
            cg.translateBy(x: cx, y: cy)
            cg.rotate(by: CGFloat(sticker.rotationDegrees * .pi / 180.0))
            cg.setAlpha(CGFloat(sticker.opacity))
            cg.setShadow(
                offset: CGSize(width: 0, height: w * 0.003),
                blur: w * 0.010,
                color: UIColor.black.withAlphaComponent(0.22).cgColor
            )
            stUI.draw(in: CGRect(x: -targetW * 0.5, y: -targetH * 0.5, width: targetW, height: targetH))
            cg.restoreGState()
        }
    }

    private static func drawSlotDecorations(
        cg: CGContext,
        slotRects: [CGRect],
        config: PhotoboothStripConfig,
        canvasWidth w: CGFloat
    ) {
        for (rectIdx, rect) in slotRects.enumerated() {
            let photoIdx = config.layout.photoIndex(forRenderedRectIndex: rectIdx)

            switch config.frameStyle {
            case .denimScrapbook, .coquettePinstripe, .pinkPlushRibbon, .studioSilkRose, .craftBlushSatin:
                cg.saveGState()
                UIColor.white.withAlphaComponent(0.88).setStroke()
                let borderPath = UIBezierPath(rect: rect)
                borderPath.lineWidth = max(1.5, w * 0.0028)
                borderPath.stroke()
                cg.restoreGState()

            case .galleryExhibition, .editorialMonograph, .studioMarbleWhite, .studioWashiCream, .studioLinenSand, .seoulMilk,
                 .craftGinghamBlue, .craftGinghamPink, .craftGinghamButter, .craftElevatorSteel:
                cg.saveGState()
                UIColor.black.withAlphaComponent(0.10).setStroke()
                let matPath = UIBezierPath(rect: rect)
                matPath.lineWidth = max(0.8, w * 0.0012)
                matPath.stroke()
                cg.restoreGState()

            case .craftCocoaStars, .craftMidnightStars, .craftCrimsonVelvet:
                cg.saveGState()
                UIColor.white.withAlphaComponent(0.22).setStroke()
                let darkMatPath = UIBezierPath(rect: rect)
                darkMatPath.lineWidth = max(0.9, w * 0.0014)
                darkMatPath.stroke()
                cg.restoreGState()

            case .boardingPass:
                drawBoardingPassSlotDivider(cg: cg, rect: rect, index: photoIdx, canvasWidth: w)

            default:
                break
            }

            if config.frameStyle == .kodak35mmSprocket ||
                config.frameStyle == .filmContactSheet ||
                config.frameStyle == .studioFilmNegative ||
                config.frameStyle == .cinemaAnamorphic {
                drawFilmFrameIndex(index: photoIdx + 1, slotRect: rect, canvasWidth: w)
            }
            if config.frameStyle == .filmContactSheet && photoIdx == 0 {
                cg.saveGState()
                UIColor(red: 0.90, green: 0.20, blue: 0.18, alpha: 0.88).setStroke()
                let proofBox = UIBezierPath(rect: rect.insetBy(dx: -w * 0.006, dy: -w * 0.006))
                proofBox.lineWidth = max(1.8, w * 0.0038)
                proofBox.stroke()
                cg.restoreGState()
            }
        }
    }

    private static func drawTwinCutLine(
        cg: CGContext,
        canvasSize: CGSize,
        config: PhotoboothStripConfig
    ) {
        guard config.layout == .twin2x4 else { return }
        let w = canvasSize.width
        let h = canvasSize.height
        cg.saveGState()
        let cutInk = config.frameStyle.usesLightInk ? UIColor.white.withAlphaComponent(0.28) : UIColor.black.withAlphaComponent(0.20)
        cutInk.setStroke()
        cg.setLineWidth(max(1.0, w * 0.0014))
        cg.setLineDash(phase: 0, lengths: [max(5, h * 0.006), max(4, h * 0.005)])
        cg.move(to: CGPoint(x: w * 0.5, y: h * 0.015))
        cg.addLine(to: CGPoint(x: w * 0.5, y: h * 0.985))
        cg.strokePath()
        cg.restoreGState()
    }

    // MARK: - Editorial Frame Background Painters (72 Curated Styles)

    private static func drawEditorialFrameBackground(
        cg: CGContext,
        rect: CGRect,
        config: PhotoboothStripConfig,
        assetManager: PhotoboothAssetManager
    ) {
        let w = rect.width
        let h = rect.height

        if let hex = config.customBackgroundHex, let customCol = UIColor(hexString: hex) {
            customCol.setFill()
            cg.fill(rect)
            return
        }

        if config.frameStyle == .customAITexture,
           let fname = config.customAITextureFilename,
           let texUI = assetManager.loadFrameTextureImage(filename: fname),
           let texCG = texUI.cgImage {
            drawAspectFillCGImage(texCG, in: rect, mirrored: false, context: cg)
            return
        }

        // Chất liệu giấy / vải studio đóng gói sẵn (8 nền gốc + 12 nền StudioTextures thật)
        if let bundledTexName = config.frameStyle.bundledTextureFilename,
           let texUI = assetManager.bundledFrameTextureImage(filename: bundledTexName),
           let texCG = texUI.cgImage {
            drawAspectFillCGImage(texCG, in: rect, mirrored: false, context: cg)
            drawBundledTextureAccents(cg: cg, rect: rect, style: config.frameStyle)
            return
        }

        switch config.frameStyle {
        case .oldmoonWhite:
            UIColor(red: 0.992, green: 0.992, blue: 0.992, alpha: 1.0).setFill()
            cg.fill(rect)

        case .life4CutsCream, .customAITexture:
            UIColor(red: 0.97, green: 0.95, blue: 0.91, alpha: 1.0).setFill()
            cg.fill(rect)

        case .photoismObsidian:
            UIColor(red: 0.055, green: 0.058, blue: 0.066, alpha: 1.0).setFill()
            cg.fill(rect)

        case .boardingPass:
            UIColor(red: 0.105, green: 0.112, blue: 0.132, alpha: 1.0).setFill()
            cg.fill(rect)
            let hdrInk = UIColor(white: 0.92, alpha: 0.85)
            let hdrAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: max(7.0, w * 0.017), weight: .bold),
                .foregroundColor: hdrInk
            ]
            NSString(string: "BOARDING PASS").draw(at: CGPoint(x: w * 0.068, y: h * 0.008), withAttributes: hdrAttrs)
            NSString(string: "ALIGN AIR").draw(at: CGPoint(x: w * 0.72, y: h * 0.008), withAttributes: hdrAttrs)
            UIColor.white.withAlphaComponent(0.24).setFill()
            cg.fill(CGRect(x: w * 0.068, y: h * 0.024, width: w * 0.864, height: max(1.0, h * 0.0008)))

        case .denimScrapbook:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.44, green: 0.57, blue: 0.71, alpha: 1.0),
                bottom: UIColor(red: 0.30, green: 0.42, blue: 0.56, alpha: 1.0))

        case .starryVelvet:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.06, green: 0.09, blue: 0.20, alpha: 1.0),
                bottom: UIColor(red: 0.11, green: 0.15, blue: 0.30, alpha: 1.0))
            drawStarryHeaderText(w: w, h: h)

        case .coquettePinstripe:
            UIColor(red: 0.96, green: 0.95, blue: 0.92, alpha: 1.0).setFill()
            cg.fill(rect)
            let stripeW = max(10.0, w * 0.045)
            UIColor(red: 0.78, green: 0.88, blue: 0.96, alpha: 0.55).setFill()
            var sx: CGFloat = 0
            while sx < w {
                cg.fill(CGRect(x: sx, y: 0, width: stripeW * 0.5, height: h))
                sx += stripeW
            }

        case .pinkPlushRibbon:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.99, green: 0.89, blue: 0.92, alpha: 1.0),
                bottom: UIColor(red: 0.96, green: 0.80, blue: 0.86, alpha: 1.0))

        case .haruSkyBlue:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.87, green: 0.93, blue: 0.98, alpha: 1.0),
                bottom: UIColor(red: 0.72, green: 0.84, blue: 0.96, alpha: 1.0))

        case .butterCream:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.99, green: 0.95, blue: 0.78, alpha: 1.0),
                bottom: UIColor(red: 0.96, green: 0.89, blue: 0.64, alpha: 1.0))

        case .kodak35mmSprocket:
            UIColor(red: 0.06, green: 0.06, blue: 0.065, alpha: 1.0).setFill()
            cg.fill(rect)
            drawSprocketHoles(w: w, h: h)

        case .dailyNewspaper:
            UIColor(red: 0.925, green: 0.898, blue: 0.842, alpha: 1.0).setFill()
            cg.fill(rect)
            drawNewspaperMasthead(cg: cg, w: w, h: h)

        case .vintageCinemaTicket:
            UIColor(red: 0.945, green: 0.885, blue: 0.765, alpha: 1.0).setFill()
            cg.fill(rect)
            let border = rect.insetBy(dx: w * 0.028, dy: w * 0.028)
            UIColor(red: 0.58, green: 0.20, blue: 0.18, alpha: 0.65).setStroke()
            let bp = UIBezierPath(rect: border)
            bp.lineWidth = max(1.0, w * 0.0028)
            bp.stroke()
            UIColor(red: 0.12, green: 0.11, blue: 0.10, alpha: 1.0).setFill()
            let notchR = w * 0.026
            for ny in [h * 0.25, h * 0.50, h * 0.75] {
                cg.fillEllipse(in: CGRect(x: -notchR, y: ny - notchR, width: notchR * 2, height: notchR * 2))
                cg.fillEllipse(in: CGRect(x: w - notchR, y: ny - notchR, width: notchR * 2, height: notchR * 2))
            }

        case .thermalReceipt:
            UIColor(red: 0.975, green: 0.976, blue: 0.968, alpha: 1.0).setFill()
            cg.fill(rect)
            drawThermalReceiptTeeth(w: w)

        case .cafeGingham:
            UIColor(red: 0.99, green: 0.96, blue: 0.95, alpha: 1.0).setFill()
            cg.fill(rect)
            let cell = max(16.0, w * 0.068)
            UIColor(red: 0.89, green: 0.44, blue: 0.46, alpha: 0.14).setFill()
            var x: CGFloat = 0
            while x < w {
                cg.fill(CGRect(x: x, y: 0, width: cell * 0.5, height: h))
                x += cell
            }
            var y: CGFloat = 0
            while y < h {
                cg.fill(CGRect(x: 0, y: y, width: w, height: cell * 0.5))
                y += cell
            }

        case .y2kBrushedChrome:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.84, green: 0.86, blue: 0.89, alpha: 1.0),
                bottom: UIColor(red: 0.68, green: 0.71, blue: 0.76, alpha: 1.0))

        case .lavenderWatercolor:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.90, green: 0.87, blue: 0.98, alpha: 1.0),
                bottom: UIColor(red: 0.82, green: 0.87, blue: 0.98, alpha: 1.0))

        case .vintageKraftPaper:
            UIColor(red: 0.94, green: 0.90, blue: 0.82, alpha: 1.0).setFill()
            cg.fill(rect)

        case .coquetteSilkRibbon:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.988, green: 0.910, blue: 0.928, alpha: 1.0),
                bottom: UIColor(red: 0.955, green: 0.835, blue: 0.868, alpha: 1.0))

        case .matchaGarden:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.86, green: 0.90, blue: 0.80, alpha: 1.0),
                bottom: UIColor(red: 0.74, green: 0.82, blue: 0.66, alpha: 1.0))

        case .berryNightFlash:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.25, green: 0.055, blue: 0.095, alpha: 1.0),
                bottom: UIColor(red: 0.14, green: 0.03, blue: 0.055, alpha: 1.0))

        case .cocoaVintage:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.24, green: 0.17, blue: 0.14, alpha: 1.0),
                bottom: UIColor(red: 0.16, green: 0.11, blue: 0.09, alpha: 1.0))

        case .sunsetSilk:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.98, green: 0.86, blue: 0.76, alpha: 1.0),
                bottom: UIColor(red: 0.95, green: 0.69, blue: 0.62, alpha: 1.0))

        case .softPearl:
            UIColor(red: 0.988, green: 0.988, blue: 0.992, alpha: 1.0).setFill()
            cg.fill(rect)

        case .seoulSubwaySign:
            UIColor(red: 0.96, green: 0.97, blue: 0.95, alpha: 1.0).setFill()
            cg.fill(rect)
            let lineGreen = UIColor(red: 0.16, green: 0.62, blue: 0.34, alpha: 1.0)
            lineGreen.setFill()
            cg.fill(CGRect(x: 0, y: 0, width: w, height: h * 0.026))
            cg.fill(CGRect(x: 0, y: h * 0.982, width: w, height: h * 0.018))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: max(6.5, w * 0.016), weight: .bold),
                .foregroundColor: UIColor.white
            ]
            NSString(string: "LINE 02 · HONGDAE 239").draw(at: CGPoint(x: w * 0.068, y: h * 0.005), withAttributes: attrs)

        case .y2kFlipPhone:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.88, green: 0.91, blue: 0.95, alpha: 1.0),
                bottom: UIColor(red: 0.72, green: 0.78, blue: 0.87, alpha: 1.0))
            UIColor(red: 0.22, green: 0.34, blue: 0.52, alpha: 0.85).setFill()
            cg.fill(CGRect(x: w * 0.068, y: h * 0.008, width: w * 0.864, height: h * 0.017))
            let lcdAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: max(6.0, w * 0.014), weight: .bold),
                .foregroundColor: UIColor(red: 0.82, green: 0.96, blue: 1.0, alpha: 0.95)
            ]
            NSString(string: "5G  CAM 2.0MP   [FULL]").draw(at: CGPoint(x: w * 0.082, y: h * 0.010), withAttributes: lcdAttrs)

        case .musicPlayerCard:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.09, green: 0.10, blue: 0.14, alpha: 1.0),
                bottom: UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0))

        case .strawberryMilkCarton:
            UIColor(red: 0.995, green: 0.945, blue: 0.955, alpha: 1.0).setFill()
            cg.fill(rect)
            UIColor(red: 0.95, green: 0.48, blue: 0.62, alpha: 1.0).setFill()
            cg.fill(CGRect(x: 0, y: 0, width: w, height: h * 0.024))
            let milkAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: max(6.5, w * 0.016), weight: .heavy),
                .foregroundColor: UIColor.white
            ]
            NSString(string: "STRAWBERRY MILK · 250ML").draw(at: CGPoint(x: w * 0.068, y: h * 0.005), withAttributes: milkAttrs)

        case .checkerboardRetro:
            UIColor(red: 0.96, green: 0.95, blue: 0.92, alpha: 1.0).setFill()
            cg.fill(rect)
            let tile = max(12.0, w * 0.048)
            UIColor(red: 0.12, green: 0.12, blue: 0.13, alpha: 0.90).setFill()
            let cols = Int(ceil(w / tile))
            let rows = Int(ceil(h / tile))
            for r in 0..<rows {
                for c in 0..<cols where (r + c) % 2 == 0 {
                    let isEdge = (c == 0 || c == cols - 1 || r == 0 || r == rows - 1)
                    if isEdge {
                        cg.fill(CGRect(x: CGFloat(c) * tile, y: CGFloat(r) * tile, width: tile, height: tile))
                    }
                }
            }

        case .polaroidGalleryNote:
            UIColor(red: 0.97, green: 0.96, blue: 0.93, alpha: 1.0).setFill()
            cg.fill(rect)
            let ruleColor = UIColor(red: 0.22, green: 0.20, blue: 0.18, alpha: 0.40)
            ruleColor.setStroke()
            let inset = rect.insetBy(dx: w * 0.026, dy: w * 0.026)
            let p = UIBezierPath(rect: inset)
            p.lineWidth = max(0.8, w * 0.0018)
            p.stroke()
            let exAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: max(6.5, w * 0.015), weight: .medium),
                .foregroundColor: UIColor(red: 0.24, green: 0.22, blue: 0.20, alpha: 0.78)
            ]
            NSString(string: "ARCHIVE EXHIBIT NO. 07").draw(at: CGPoint(x: w * 0.068, y: h * 0.009), withAttributes: exAttrs)

        case .passportStamp:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.09, green: 0.14, blue: 0.26, alpha: 1.0),
                bottom: UIColor(red: 0.06, green: 0.10, blue: 0.20, alpha: 1.0))
            let gold = UIColor(red: 0.84, green: 0.70, blue: 0.38, alpha: 0.82)
            gold.setStroke()
            let border = UIBezierPath(rect: rect.insetBy(dx: w * 0.025, dy: w * 0.025))
            border.lineWidth = max(1.0, w * 0.0022)
            border.stroke()
            let passAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: max(6.5, w * 0.016), weight: .bold),
                .foregroundColor: gold
            ]
            NSString(string: "PASSPORT · REPUBLIC OF MEMORIES").draw(at: CGPoint(x: w * 0.068, y: h * 0.008), withAttributes: passAttrs)

        case .cherryBlossomSpring:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.995, green: 0.925, blue: 0.948, alpha: 1.0),
                bottom: UIColor(red: 0.965, green: 0.815, blue: 0.875, alpha: 1.0))

        case .cyberMatrixNeon:
            UIColor(red: 0.045, green: 0.065, blue: 0.098, alpha: 1.0).setFill()
            cg.fill(rect)
            let cyan = UIColor(red: 0.20, green: 0.88, blue: 0.96, alpha: 0.75)
            cyan.setStroke()
            let hudInset = rect.insetBy(dx: w * 0.024, dy: w * 0.024)
            let hudPath = UIBezierPath(rect: hudInset)
            hudPath.lineWidth = max(1.0, w * 0.0020)
            hudPath.stroke()
            let cyberAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: max(6.5, w * 0.015), weight: .bold),
                .foregroundColor: cyan
            ]
            NSString(string: "SYS.CYBER // 2000.Y2K").draw(at: CGPoint(x: w * 0.068, y: h * 0.008), withAttributes: cyberAttrs)

        case .frenchPatisserie:
            UIColor(red: 0.985, green: 0.958, blue: 0.895, alpha: 1.0).setFill()
            cg.fill(rect)
            let gold = UIColor(red: 0.76, green: 0.60, blue: 0.30, alpha: 0.80)
            gold.setStroke()
            let outer = UIBezierPath(rect: rect.insetBy(dx: w * 0.022, dy: w * 0.022))
            outer.lineWidth = max(1.2, w * 0.0024)
            outer.stroke()
            let inner = UIBezierPath(rect: rect.insetBy(dx: w * 0.032, dy: w * 0.032))
            inner.lineWidth = max(0.6, w * 0.0012)
            inner.stroke()

        case .matchaLatteMenu:
            UIColor(red: 0.94, green: 0.96, blue: 0.90, alpha: 1.0).setFill()
            cg.fill(rect)
            let matchaInk = UIColor(red: 0.28, green: 0.44, blue: 0.24, alpha: 0.88)
            let mAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: max(6.5, w * 0.015), weight: .bold),
                .foregroundColor: matchaInk
            ]
            NSString(string: "CAFE MATCHA · [X] ICED  [ ] HOT").draw(at: CGPoint(x: w * 0.068, y: h * 0.008), withAttributes: mAttrs)

        case .vintagePostcard:
            UIColor(red: 0.96, green: 0.93, blue: 0.86, alpha: 1.0).setFill()
            cg.fill(rect)
            drawAirmailSideStripes(cg: cg, w: w, h: h)

        case .cassetteMixtape:
            UIColor(red: 0.95, green: 0.92, blue: 0.85, alpha: 1.0).setFill()
            cg.fill(rect)
            UIColor(red: 0.88, green: 0.42, blue: 0.20, alpha: 0.92).setFill()
            cg.fill(CGRect(x: w * 0.068, y: h * 0.008, width: w * 0.864, height: h * 0.010))
            UIColor(red: 0.92, green: 0.66, blue: 0.24, alpha: 0.92).setFill()
            cg.fill(CGRect(x: w * 0.068, y: h * 0.018, width: w * 0.864, height: h * 0.006))

        case .magazineCoverEditorial:
            UIColor(red: 0.98, green: 0.975, blue: 0.965, alpha: 1.0).setFill()
            cg.fill(rect)
            let magInk = UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 0.95)
            let magAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont(name: "Georgia-Bold", size: max(9.5, w * 0.025)) ?? UIFont.boldSystemFont(ofSize: w * 0.025),
                .foregroundColor: magInk
            ]
            NSString(string: "ATELIER · EDITION 09").draw(at: CGPoint(x: w * 0.068, y: h * 0.005), withAttributes: magAttrs)

        case .heartLaceRed:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.56, green: 0.08, blue: 0.14, alpha: 1.0),
                bottom: UIColor(red: 0.36, green: 0.04, blue: 0.08, alpha: 1.0))
            cg.saveGState()
            UIColor(red: 0.99, green: 0.95, blue: 0.92, alpha: 0.78).setStroke()
            let laceRect = rect.insetBy(dx: w * 0.022, dy: w * 0.022)
            let lp = UIBezierPath(rect: laceRect)
            lp.lineWidth = max(1.4, w * 0.0028)
            lp.setLineDash([max(3, w * 0.008), max(3, w * 0.008)], count: 2, phase: 0)
            lp.stroke()
            cg.restoreGState()

        case .cloudsDaydream:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.76, green: 0.89, blue: 0.99, alpha: 1.0),
                bottom: UIColor(red: 0.94, green: 0.98, blue: 1.00, alpha: 1.0))

        case .monochromeGallery:
            UIColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1.0).setFill()
            cg.fill(rect)
            UIColor(white: 0.82, alpha: 0.35).setStroke()
            let monoPath = UIBezierPath(rect: rect.insetBy(dx: w * 0.024, dy: w * 0.024))
            monoPath.lineWidth = max(0.8, w * 0.0016)
            monoPath.stroke()

        case .honeyButterBear:
            UIColor(red: 0.995, green: 0.955, blue: 0.820, alpha: 1.0).setFill()
            cg.fill(rect)
            let cell = max(18.0, w * 0.072)
            UIColor(red: 0.90, green: 0.67, blue: 0.28, alpha: 0.15).setFill()
            var gx: CGFloat = 0
            while gx < w {
                cg.fill(CGRect(x: gx, y: 0, width: cell * 0.5, height: h))
                gx += cell
            }
            var gy: CGFloat = 0
            while gy < h {
                cg.fill(CGRect(x: 0, y: gy, width: w, height: cell * 0.5))
                gy += cell
            }

        case .midnightDisco:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.08, green: 0.07, blue: 0.17, alpha: 1.0),
                bottom: UIColor(red: 0.16, green: 0.14, blue: 0.30, alpha: 1.0))

        case .pistachioGelato:
            UIColor(red: 0.90, green: 0.96, blue: 0.87, alpha: 1.0).setFill()
            cg.fill(rect)
            let stripeW = max(14.0, w * 0.055)
            UIColor(red: 0.72, green: 0.86, blue: 0.68, alpha: 0.42).setFill()
            var px: CGFloat = 0
            while px < w {
                cg.fill(CGRect(x: px, y: 0, width: stripeW * 0.5, height: h))
                px += stripeW
            }

        case .oldBookPage:
            UIColor(red: 0.935, green: 0.890, blue: 0.795, alpha: 1.0).setFill()
            cg.fill(rect)
            let bookInk = UIColor(red: 0.24, green: 0.20, blue: 0.16, alpha: 0.80)
            let bkAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont(name: "Georgia-Italic", size: max(8.0, w * 0.020)) ?? UIFont.italicSystemFont(ofSize: w * 0.020),
                .foregroundColor: bookInk
            ]
            NSString(string: "Chapter IV · Unforgettable Days").draw(at: CGPoint(x: w * 0.068, y: h * 0.007), withAttributes: bkAttrs)

        case .filmContactSheet:
            UIColor(red: 0.07, green: 0.07, blue: 0.075, alpha: 1.0).setFill()
            cg.fill(rect)
            let csAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: max(6.5, w * 0.015), weight: .bold),
                .foregroundColor: UIColor(red: 0.92, green: 0.66, blue: 0.24, alpha: 0.88)
            ]
            NSString(string: "ALIGN SAFETY FILM 400 · PROOF").draw(at: CGPoint(x: w * 0.068, y: h * 0.008), withAttributes: csAttrs)

        case .peachSodaPop:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.995, green: 0.900, blue: 0.845, alpha: 1.0),
                bottom: UIColor(red: 0.975, green: 0.730, blue: 0.675, alpha: 1.0))

        case .royalVelvetGold:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.34, green: 0.06, blue: 0.11, alpha: 1.0),
                bottom: UIColor(red: 0.20, green: 0.03, blue: 0.06, alpha: 1.0))
            let gold = UIColor(red: 0.88, green: 0.73, blue: 0.38, alpha: 0.85)
            gold.setStroke()
            let rOuter = UIBezierPath(rect: rect.insetBy(dx: w * 0.022, dy: w * 0.022))
            rOuter.lineWidth = max(1.2, w * 0.0024)
            rOuter.stroke()
            let rInner = UIBezierPath(rect: rect.insetBy(dx: w * 0.030, dy: w * 0.030))
            rInner.lineWidth = max(0.7, w * 0.0014)
            rInner.stroke()

        case .minimalGridNotebook:
            UIColor(red: 0.982, green: 0.980, blue: 0.968, alpha: 1.0).setFill()
            cg.fill(rect)
            drawFineDraftingGrid(cg: cg, w: w, h: h, lineColor: UIColor(red: 0.56, green: 0.66, blue: 0.76, alpha: 0.20))

        // MARK: 6 Korean Studio Matte Frames
        case .seoulMilk:
            UIColor(red: 0.980, green: 0.973, blue: 0.957, alpha: 1.0).setFill()
            cg.fill(rect)

        case .seoulCloudBlue:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.875, green: 0.918, blue: 0.949, alpha: 1.0),
                bottom: UIColor(red: 0.824, green: 0.878, blue: 0.922, alpha: 1.0))

        case .seoulButterCream:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.973, green: 0.945, blue: 0.855, alpha: 1.0),
                bottom: UIColor(red: 0.945, green: 0.902, blue: 0.784, alpha: 1.0))

        case .seoulSageMatte:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.871, green: 0.898, blue: 0.847, alpha: 1.0),
                bottom: UIColor(red: 0.812, green: 0.851, blue: 0.780, alpha: 1.0))

        case .seoulCocoaMatte:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.251, green: 0.200, blue: 0.176, alpha: 1.0),
                bottom: UIColor(red: 0.184, green: 0.145, blue: 0.125, alpha: 1.0))

        case .seoulGraphite:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.145, green: 0.149, blue: 0.165, alpha: 1.0),
                bottom: UIColor(red: 0.094, green: 0.098, blue: 0.110, alpha: 1.0))

        // MARK: 12 Studio Texture Frames (Fallbacks when texture image not bundled)
        case .studioMarbleWhite:
            UIColor(red: 0.965, green: 0.961, blue: 0.949, alpha: 1.0).setFill()
            cg.fill(rect)
            drawBundledTextureAccents(cg: cg, rect: rect, style: .studioMarbleWhite)

        case .studioWashiCream:
            UIColor(red: 0.957, green: 0.937, blue: 0.894, alpha: 1.0).setFill()
            cg.fill(rect)
            drawBundledTextureAccents(cg: cg, rect: rect, style: .studioWashiCream)

        case .studioThermalReceipt:
            UIColor(red: 0.969, green: 0.965, blue: 0.945, alpha: 1.0).setFill()
            cg.fill(rect)
            drawBundledTextureAccents(cg: cg, rect: rect, style: .studioThermalReceipt)

        case .studioNewsprint:
            UIColor(red: 0.937, green: 0.918, blue: 0.878, alpha: 1.0).setFill()
            cg.fill(rect)
            drawBundledTextureAccents(cg: cg, rect: rect, style: .studioNewsprint)

        case .studioBrushedChrome:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.820, green: 0.839, blue: 0.867, alpha: 1.0),
                bottom: UIColor(red: 0.686, green: 0.714, blue: 0.749, alpha: 1.0))
            drawBundledTextureAccents(cg: cg, rect: rect, style: .studioBrushedChrome)

        case .studioHologramPearl:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.918, green: 0.902, blue: 0.949, alpha: 1.0),
                bottom: UIColor(red: 0.894, green: 0.937, blue: 0.957, alpha: 1.0))

        case .studioVelvetNoir:
            UIColor(red: 0.082, green: 0.082, blue: 0.094, alpha: 1.0).setFill()
            cg.fill(rect)
            drawBundledTextureAccents(cg: cg, rect: rect, style: .studioVelvetNoir)

        case .studioGridBlueprint:
            UIColor(red: 0.953, green: 0.945, blue: 0.925, alpha: 1.0).setFill()
            cg.fill(rect)
            drawFineDraftingGrid(cg: cg, w: w, h: h, lineColor: UIColor(red: 0.42, green: 0.52, blue: 0.64, alpha: 0.16))
            drawBundledTextureAccents(cg: cg, rect: rect, style: .studioGridBlueprint)

        case .studioTerracottaPaper:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.847, green: 0.612, blue: 0.518, alpha: 1.0),
                bottom: UIColor(red: 0.776, green: 0.533, blue: 0.443, alpha: 1.0))

        case .studioSilkRose:
            drawVerticalGradient(cg: cg, rect: rect,
                top: UIColor(red: 0.953, green: 0.875, blue: 0.894, alpha: 1.0),
                bottom: UIColor(red: 0.918, green: 0.816, blue: 0.847, alpha: 1.0))

        case .studioFilmNegative:
            UIColor(red: 0.102, green: 0.090, blue: 0.082, alpha: 1.0).setFill()
            cg.fill(rect)
            drawBundledTextureAccents(cg: cg, rect: rect, style: .studioFilmNegative)

        case .studioLinenSand:
            UIColor(red: 0.906, green: 0.875, blue: 0.824, alpha: 1.0).setFill()
            cg.fill(rect)

        // MARK: 4 Editorial / Print Classics
        case .editorialMonograph:
            UIColor(red: 0.969, green: 0.961, blue: 0.941, alpha: 1.0).setFill()
            cg.fill(rect)
            let monoInk = UIColor(red: 0.12, green: 0.12, blue: 0.13, alpha: 0.92)
            monoInk.withAlphaComponent(0.65).setFill()
            cg.fill(CGRect(x: w * 0.055, y: h * 0.025, width: w * 0.890, height: max(1.0, w * 0.0020)))
            let hdrAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont(name: "Georgia-Bold", size: max(8.5, w * 0.021)) ?? UIFont.boldSystemFont(ofSize: w * 0.021),
                .foregroundColor: monoInk,
                .kern: NSNumber(value: Double(w * 0.003))
            ]
            NSString(string: "MONOGRAPH · VOL. 01").draw(at: CGPoint(x: w * 0.055, y: h * 0.006), withAttributes: hdrAttrs)

        case .cinemaAnamorphic:
            UIColor(red: 0.067, green: 0.071, blue: 0.078, alpha: 1.0).setFill()
            cg.fill(rect)
            let amber = UIColor(red: 0.90, green: 0.70, blue: 0.34, alpha: 0.86)
            let cineAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: max(6.5, w * 0.015), weight: .bold),
                .foregroundColor: amber
            ]
            NSString(string: "ALIGN 35MM · 2.39:1 ANAMORPHIC").draw(at: CGPoint(x: w * 0.068, y: h * 0.008), withAttributes: cineAttrs)
            amber.withAlphaComponent(0.32).setFill()
            for tickFrac in [0.18, 0.38, 0.58, 0.78] {
                let ty = h * tickFrac
                cg.fill(CGRect(x: w * 0.016, y: ty, width: w * 0.018, height: max(1.0, h * 0.001)))
                cg.fill(CGRect(x: w - w * 0.034, y: ty, width: w * 0.018, height: max(1.0, h * 0.001)))
            }

        case .postcardAirMail:
            UIColor(red: 0.965, green: 0.945, blue: 0.902, alpha: 1.0).setFill()
            cg.fill(rect)
            drawAirmailSideStripes(cg: cg, w: w, h: h)
            let airAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: max(6.5, w * 0.015), weight: .bold),
                .foregroundColor: UIColor(red: 0.20, green: 0.32, blue: 0.54, alpha: 0.86)
            ]
            NSString(string: "PAR AVION · AIR MAIL").draw(at: CGPoint(x: w * 0.068, y: h * 0.008), withAttributes: airAttrs)

        case .galleryExhibition:
            UIColor(red: 0.961, green: 0.961, blue: 0.953, alpha: 1.0).setFill()
            cg.fill(rect)
            UIColor(white: 0.15, alpha: 0.14).setStroke()
            let galleryFrame = UIBezierPath(rect: rect.insetBy(dx: w * 0.024, dy: w * 0.024))
            galleryFrame.lineWidth = max(0.8, w * 0.0014)
            galleryFrame.stroke()

        case .craftCocoaStars:
            UIColor(red: 0.36, green: 0.27, blue: 0.22, alpha: 1.0).setFill()
            cg.fill(rect)
        case .craftGinghamBlue:
            UIColor(red: 0.84, green: 0.91, blue: 0.96, alpha: 1.0).setFill()
            cg.fill(rect)
        case .craftGinghamPink:
            UIColor(red: 0.95, green: 0.83, blue: 0.87, alpha: 1.0).setFill()
            cg.fill(rect)
        case .craftGinghamButter:
            UIColor(red: 0.96, green: 0.92, blue: 0.77, alpha: 1.0).setFill()
            cg.fill(rect)
        case .craftBlushSatin:
            UIColor(red: 0.95, green: 0.84, blue: 0.87, alpha: 1.0).setFill()
            cg.fill(rect)
        case .craftElevatorSteel:
            UIColor(red: 0.74, green: 0.76, blue: 0.79, alpha: 1.0).setFill()
            cg.fill(rect)
        case .craftMidnightStars:
            UIColor(red: 0.08, green: 0.10, blue: 0.13, alpha: 1.0).setFill()
            cg.fill(rect)
        case .craftCrimsonVelvet:
            UIColor(red: 0.34, green: 0.05, blue: 0.08, alpha: 1.0).setFill()
            cg.fill(rect)

        case .christmasCrimsonDoodle:
            drawChristmasCrimsonBackground(cg: cg, rect: rect)

        case .vietnamSeptember2:
            drawVietnamSeptember2Background(cg: cg, rect: rect, assetManager: assetManager)
        }
    }

    private static func drawBundledTextureAccents(
        cg: CGContext,
        rect: CGRect,
        style: PhotoboothFrameStyle
    ) {
        let w = rect.width
        let h = rect.height
        switch style {
        case .starryVelvet:
            drawStarryHeaderText(w: w, h: h)
        case .studioThermalReceipt:
            drawThermalReceiptTeeth(w: w)
        case .studioNewsprint:
            drawNewspaperMasthead(cg: cg, w: w, h: h)
        case .studioFilmNegative:
            drawSprocketHoles(w: w, h: h)
            let edgeAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: max(6.5, w * 0.014), weight: .bold),
                .foregroundColor: UIColor(red: 0.92, green: 0.68, blue: 0.26, alpha: 0.86)
            ]
            NSString(string: "ALIGN SAFETY FILM 400").draw(at: CGPoint(x: w * 0.068, y: h * 0.008), withAttributes: edgeAttrs)
        case .studioGridBlueprint:
            let archAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: max(6.0, w * 0.014), weight: .semibold),
                .foregroundColor: UIColor(red: 0.22, green: 0.28, blue: 0.36, alpha: 0.72)
            ]
            NSString(string: "ARCH · 01  /  SCALE 1:1").draw(at: CGPoint(x: w * 0.068, y: h * 0.008), withAttributes: archAttrs)
        case .studioVelvetNoir:
            UIColor.white.withAlphaComponent(0.20).setStroke()
            let p = UIBezierPath(rect: rect.insetBy(dx: w * 0.024, dy: w * 0.024))
            p.lineWidth = max(0.8, w * 0.0016)
            p.stroke()
        case .studioBrushedChrome:
            UIColor.black.withAlphaComponent(0.16).setStroke()
            let p = UIBezierPath(rect: rect.insetBy(dx: w * 0.022, dy: w * 0.022))
            p.lineWidth = max(0.8, w * 0.0015)
            p.stroke()
        case .studioMarbleWhite, .studioWashiCream:
            UIColor.black.withAlphaComponent(0.09).setStroke()
            let p = UIBezierPath(rect: rect.insetBy(dx: w * 0.024, dy: w * 0.024))
            p.lineWidth = max(0.7, w * 0.0013)
            p.stroke()
        default:
            break
        }
    }

    private static func drawSprocketHoles(w: CGFloat, h: CGFloat) {
        let holeW = w * 0.036
        let holeH = holeW * 1.42
        let stepY = holeH * 1.95
        let leftX = w * 0.015
        let rightX = w - w * 0.015 - holeW
        UIColor(red: 0.92, green: 0.90, blue: 0.86, alpha: 0.96).setFill()
        var y = h * 0.025
        while y + holeH < h * 0.975 {
            UIBezierPath(roundedRect: CGRect(x: leftX, y: y, width: holeW, height: holeH), cornerRadius: holeW * 0.22).fill()
            UIBezierPath(roundedRect: CGRect(x: rightX, y: y, width: holeW, height: holeH), cornerRadius: holeW * 0.22).fill()
            y += stepY
        }
    }

    private static func drawNewspaperMasthead(cg: CGContext, w: CGFloat, h: CGFloat) {
        let ink = UIColor(red: 0.16, green: 0.15, blue: 0.13, alpha: 1.0)
        ink.setFill()
        cg.fill(CGRect(x: w * 0.068, y: h * 0.023, width: w * 0.864, height: max(1.5, w * 0.0038)))
        cg.fill(CGRect(x: w * 0.068, y: h * 0.027, width: w * 0.864, height: max(0.8, w * 0.0016)))
        let mastAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont(name: "Georgia-Bold", size: max(9, w * 0.024)) ?? UIFont.boldSystemFont(ofSize: w * 0.024),
            .foregroundColor: ink
        ]
        let title = NSString(string: "THE ALIGN DAILY")
        let tSize = title.size(withAttributes: mastAttrs)
        title.draw(at: CGPoint(x: (w - tSize.width) * 0.5, y: h * 0.005), withAttributes: mastAttrs)
    }

    private static func drawThermalReceiptTeeth(w: CGFloat) {
        let toothW = w / 28.0
        let toothH = max(5.0, w * 0.014)
        UIColor(red: 0.86, green: 0.86, blue: 0.84, alpha: 1.0).setFill()
        let topPath = UIBezierPath()
        topPath.move(to: CGPoint(x: 0, y: 0))
        for i in 0..<28 {
            topPath.addLine(to: CGPoint(x: (CGFloat(i) + 0.5) * toothW, y: toothH))
            topPath.addLine(to: CGPoint(x: CGFloat(i + 1) * toothW, y: 0))
        }
        topPath.close()
        topPath.fill()
    }

    private static func drawAirmailSideStripes(cg: CGContext, w: CGFloat, h: CGFloat) {
        let stripeStep = max(16.0, w * 0.06)
        let edgeW = max(5.0, w * 0.016)
        var pos: CGFloat = 0
        var idx = 0
        while pos < h {
            let col = (idx % 2 == 0)
                ? UIColor(red: 0.74, green: 0.24, blue: 0.24, alpha: 0.78)
                : UIColor(red: 0.18, green: 0.32, blue: 0.56, alpha: 0.78)
            col.setFill()
            cg.fill(CGRect(x: 0, y: pos, width: edgeW, height: stripeStep * 0.65))
            cg.fill(CGRect(x: w - edgeW, y: pos, width: edgeW, height: stripeStep * 0.65))
            pos += stripeStep
            idx += 1
        }
    }

    private static func drawFineDraftingGrid(cg: CGContext, w: CGFloat, h: CGFloat, lineColor: UIColor) {
        let gridStep = max(12.0, w * 0.042)
        lineColor.setStroke()
        cg.setLineWidth(max(0.6, w * 0.0011))
        var gx: CGFloat = gridStep
        while gx < w {
            cg.move(to: CGPoint(x: gx, y: 0))
            cg.addLine(to: CGPoint(x: gx, y: h))
            gx += gridStep
        }
        var gy: CGFloat = gridStep
        while gy < h {
            cg.move(to: CGPoint(x: 0, y: gy))
            cg.addLine(to: CGPoint(x: w, y: gy))
            gy += gridStep
        }
        cg.strokePath()
    }

    private static func drawStarryHeaderText(w: CGFloat, h: CGFloat) {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let font = UIFont(name: "Georgia-Italic", size: max(9.0, w * 0.024)) ?? UIFont.italicSystemFont(ofSize: max(9.0, w * 0.024))
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor(red: 0.95, green: 0.93, blue: 0.84, alpha: 0.90),
            .paragraphStyle: para
        ]
        NSString(string: "Make Your Own Special Memories").draw(
            in: CGRect(x: w * 0.05, y: h * 0.008, width: w * 0.90, height: h * 0.024),
            withAttributes: attrs
        )
    }

    private static func drawBoardingPassSlotDivider(cg: CGContext, rect: CGRect, index: Int, canvasWidth: CGFloat) {
        let labels = ["FLIGHT  AL-04", "SEAT  12A", "GATE  04B", "BOARDING"]
        let tag = labels[index % labels.count]
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: max(6.5, canvasWidth * 0.013), weight: .bold),
            .foregroundColor: UIColor.white.withAlphaComponent(0.58)
        ]
        NSString(string: tag).draw(at: CGPoint(x: rect.minX + 2, y: rect.maxY + 2), withAttributes: attrs)
        _ = cg
    }

    private static func drawEditorialFrameOverDetails(
        cg: CGContext,
        rect: CGRect,
        slotRects: [CGRect],
        config: PhotoboothStripConfig
    ) {
        let w = rect.width
        let h = rect.height

        // Vòng dấu tròn tinh tế trên nền Đen Life4Cuts
        if config.frameStyle == .photoismObsidian && slotRects.count >= 3 {
            let r = min(w, h) * 0.14
            let cx = w * 0.5
            let cy = (slotRects[1].maxY + slotRects[2].minY) * 0.5
            cg.saveGState()
            UIColor.white.withAlphaComponent(0.24).setStroke()
            cg.setLineWidth(max(1.0, w * 0.0018))
            cg.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            cg.setLineWidth(max(0.7, w * 0.0010))
            cg.strokeEllipse(in: CGRect(x: cx - r * 0.86, y: cy - r * 0.86, width: r * 1.72, height: r * 1.72))
            cg.restoreGState()
        }

        // Đường viền ren lượn sóng nhẹ cho khung Sọc Ren Coquette
        if config.frameStyle == .coquettePinstripe {
            cg.saveGState()
            UIColor.white.withAlphaComponent(0.72).setStroke()
            let inset = rect.insetBy(dx: w * 0.020, dy: w * 0.020)
            let p = UIBezierPath(rect: inset)
            p.lineWidth = max(1.2, w * 0.0024)
            p.setLineDash([max(4, w * 0.010), max(3, w * 0.008)], count: 2, phase: 0)
            p.stroke()
            cg.restoreGState()
        }

        if config.frameStyle == .studioGridBlueprint || config.frameStyle == .editorialMonograph {
            cg.saveGState()
            UIColor(white: 0.18, alpha: 0.34).setStroke()
            cg.setLineWidth(max(0.8, w * 0.0014))
            let m = w * 0.028
            let arm = w * 0.024
            let corners: [(CGPoint, CGFloat, CGFloat)] = [
                (CGPoint(x: m, y: m), 1, 1),
                (CGPoint(x: w - m, y: m), -1, 1),
                (CGPoint(x: m, y: h - m), 1, -1),
                (CGPoint(x: w - m, y: h - m), -1, -1)
            ]
            for (pt, dx, dy) in corners {
                cg.move(to: CGPoint(x: pt.x, y: pt.y + dy * arm))
                cg.addLine(to: pt)
                cg.addLine(to: CGPoint(x: pt.x + dx * arm, y: pt.y))
            }
            cg.strokePath()
            cg.restoreGState()
        }

        if config.frameStyle == .christmasCrimsonDoodle {
            drawChristmasCrimsonOverDetails(cg: cg, rect: rect, slotRects: slotRects)
        }

        if config.frameStyle == .vietnamSeptember2 {
            drawVietnamSeptember2OverDetails(cg: cg, rect: rect, slotRects: slotRects)
        }
    }

    // MARK: - Frame 1: Giáng Sinh Đỏ (300 DPI Vector Crimson Knit + White Gel-Pen Doodles)

    private static func drawChristmasCrimsonBackground(cg: CGContext, rect: CGRect) {
        let w = rect.width
        let h = rect.height
        UIColor(red: 0.655, green: 0.114, blue: 0.137, alpha: 1.0).setFill()
        cg.fill(rect)

        // Subtle horizontal knit ribbing lines matching matte festive paper texture
        cg.saveGState()
        let step = max(3.0, h * 0.0032)
        var y: CGFloat = 0
        var idx = 0
        while y < h {
            let color = (idx % 2 == 0)
                ? UIColor(red: 0.56, green: 0.08, blue: 0.10, alpha: 0.24)
                : UIColor(red: 0.78, green: 0.22, blue: 0.24, alpha: 0.10)
            color.setFill()
            cg.fill(CGRect(x: 0, y: y, width: w, height: step * 0.48))
            y += step
            idx += 1
        }
        cg.restoreGState()
    }

    private static func drawChristmasCrimsonOverDetails(
        cg: CGContext,
        rect: CGRect,
        slotRects: [CGRect]
    ) {
        guard !slotRects.isEmpty else { return }
        let w = rect.width
        let chalk = UIColor(red: 0.99, green: 0.97, blue: 0.94, alpha: 0.94)
        let fineStroke = max(1.4, w * 0.0028)
        let waveStroke = max(2.8, w * 0.0056)

        // Featured scalloped wave frames (top-left & bottom-right diagonal symmetry)
        var featuredIndices: Set<Int> = [0]
        if slotRects.count >= 2 {
            featuredIndices.insert(slotRects.count - 1)
        }
        for idx in featuredIndices where idx < slotRects.count {
            drawScallopedWaveBorder(
                cg: cg,
                slotRect: slotRects[idx],
                color: chalk,
                lineWidth: waveStroke
            )
        }

        // White gel-pen holiday doodles placed around the remaining slot edges
        for (idx, s) in slotRects.enumerated() where !featuredIndices.contains(idx) {
            let unit = min(s.width, s.height)
            let accent = max(14.0, unit * 0.14)
            switch idx % 6 {
            case 1:
                drawWhiteRibbonBow(cg: cg, center: CGPoint(x: s.maxX - accent * 0.25, y: s.minY + accent * 0.15), size: accent * 1.15, angle: 0.42, color: chalk, lineWidth: fineStroke)
                drawWhiteSketchStar(cg: cg, center: CGPoint(x: s.minX + s.width * 0.60, y: s.minY + accent * 0.05), radius: accent * 0.26, color: chalk, lineWidth: fineStroke * 0.85)
                drawWhiteMiniPineTree(cg: cg, center: CGPoint(x: s.minX + accent * 0.35, y: s.maxY - accent * 0.45), size: accent * 1.05, color: chalk, lineWidth: fineStroke)
            case 2:
                drawWhiteSketchStar(cg: cg, center: CGPoint(x: s.minX + accent * 0.42, y: s.minY + accent * 0.28), radius: accent * 0.38, color: chalk, lineWidth: fineStroke)
                drawWhiteBauble(cg: cg, center: CGPoint(x: s.minX + accent * 0.12, y: s.minY + accent * 0.95), radius: accent * 0.32, color: chalk, lineWidth: fineStroke)
                drawMiniWhiteHeart(cg: cg, center: CGPoint(x: s.maxX - accent * 0.18, y: s.maxY - accent * 0.15), size: accent * 0.38, color: chalk)
            case 3:
                drawWhiteGingerbread(cg: cg, center: CGPoint(x: s.maxX - accent * 0.42, y: s.minY + accent * 0.36), size: accent * 1.10, color: chalk, lineWidth: fineStroke)
                drawWhiteCornerSquiggle(cg: cg, corner: CGPoint(x: s.minX, y: s.maxY), armX: s.width * 0.32, armY: -s.height * 0.34, color: chalk, lineWidth: fineStroke)
            case 4:
                drawWhiteRibbonBow(cg: cg, center: CGPoint(x: s.minX + accent * 0.28, y: s.minY + accent * 0.14), size: accent * 1.10, angle: -0.45, color: chalk, lineWidth: fineStroke)
                drawWhiteSketchStar(cg: cg, center: CGPoint(x: s.minX + accent * 0.16, y: s.maxY - accent * 0.24), radius: accent * 0.34, color: chalk, lineWidth: fineStroke)
                drawMiniWhiteHeart(cg: cg, center: CGPoint(x: s.maxX - accent * 0.18, y: s.maxY - accent * 0.25), size: accent * 0.34, color: chalk)
            case 5:
                drawWhiteSketchStar(cg: cg, center: CGPoint(x: s.minX + accent * 0.20, y: s.midY - accent * 0.2), radius: accent * 0.32, color: chalk, lineWidth: fineStroke)
                drawWhiteBauble(cg: cg, center: CGPoint(x: s.minX + accent * 0.15, y: s.maxY - accent * 0.30), radius: accent * 0.30, color: chalk, lineWidth: fineStroke)
                drawWhiteRibbonBow(cg: cg, center: CGPoint(x: s.maxX - accent * 0.24, y: s.minY + accent * 0.12), size: accent * 0.95, angle: 0.38, color: chalk, lineWidth: fineStroke)
            default:
                drawWhiteRibbonBow(cg: cg, center: CGPoint(x: s.midX, y: s.minY + accent * 0.05), size: accent * 1.25, angle: 0.0, color: chalk, lineWidth: fineStroke)
                drawMiniWhiteHeart(cg: cg, center: CGPoint(x: s.minX + accent * 0.10, y: s.maxY - accent * 0.42), size: accent * 0.38, color: chalk)
                drawWhiteMiniPineTree(cg: cg, center: CGPoint(x: s.maxX - accent * 0.32, y: s.maxY - accent * 0.38), size: accent * 0.95, color: chalk, lineWidth: fineStroke)
            }
        }
    }

    private static func drawScallopedWaveBorder(
        cg: CGContext,
        slotRect: CGRect,
        color: UIColor,
        lineWidth: CGFloat
    ) {
        let r = slotRect.insetBy(dx: -lineWidth * 0.35, dy: -lineWidth * 0.35)
        let amp = max(4.0, min(r.width, r.height) * 0.022)
        let wavesX = max(5, Int(round(r.width / (amp * 9.5))))
        let wavesY = max(4, Int(round(r.height / (amp * 9.5))))
        let samplesPerWave = 14

        let path = CGMutablePath()
        var started = false
        func addEdge(from p0: CGPoint, to p1: CGPoint, normal: CGPoint, count: Int) {
            let total = count * samplesPerWave
            for i in 0...total {
                let t = CGFloat(i) / CGFloat(total)
                let wave = sin(t * CGFloat(count) * .pi * 2.0) * amp
                let pt = CGPoint(
                    x: p0.x + (p1.x - p0.x) * t + normal.x * wave,
                    y: p0.y + (p1.y - p0.y) * t + normal.y * wave
                )
                if !started {
                    path.move(to: pt)
                    started = true
                } else {
                    path.addLine(to: pt)
                }
            }
        }
        addEdge(from: CGPoint(x: r.minX, y: r.minY), to: CGPoint(x: r.maxX, y: r.minY), normal: CGPoint(x: 0, y: -1), count: wavesX)
        addEdge(from: CGPoint(x: r.maxX, y: r.minY), to: CGPoint(x: r.maxX, y: r.maxY), normal: CGPoint(x: 1, y: 0), count: wavesY)
        addEdge(from: CGPoint(x: r.maxX, y: r.maxY), to: CGPoint(x: r.minX, y: r.maxY), normal: CGPoint(x: 0, y: 1), count: wavesX)
        addEdge(from: CGPoint(x: r.minX, y: r.maxY), to: CGPoint(x: r.minX, y: r.minY), normal: CGPoint(x: -1, y: 0), count: wavesY)
        path.closeSubpath()

        cg.saveGState()
        color.setStroke()
        cg.setLineWidth(lineWidth)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.addPath(path)
        cg.strokePath()
        cg.restoreGState()
    }

    private static func drawWhiteRibbonBow(
        cg: CGContext,
        center: CGPoint,
        size: CGFloat,
        angle: CGFloat,
        color: UIColor,
        lineWidth: CGFloat
    ) {
        cg.saveGState()
        cg.translateBy(x: center.x, y: center.y)
        cg.rotate(by: angle)
        color.setStroke()
        cg.setLineWidth(lineWidth)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)

        let p = CGMutablePath()
        // Left & right ribbon loops
        p.move(to: .zero)
        p.addCurve(to: .zero, control1: CGPoint(x: -size * 0.78, y: -size * 0.44), control2: CGPoint(x: -size * 0.72, y: size * 0.28))
        p.addCurve(to: .zero, control1: CGPoint(x: size * 0.78, y: -size * 0.44), control2: CGPoint(x: size * 0.72, y: size * 0.28))
        // Flowing tails
        p.move(to: .zero)
        p.addQuadCurve(to: CGPoint(x: -size * 0.46, y: size * 0.72), control: CGPoint(x: -size * 0.14, y: size * 0.38))
        p.move(to: .zero)
        p.addQuadCurve(to: CGPoint(x: size * 0.48, y: size * 0.70), control: CGPoint(x: size * 0.16, y: size * 0.36))
        cg.addPath(p)
        cg.strokePath()
        cg.restoreGState()
    }

    private static func drawWhiteSketchStar(
        cg: CGContext,
        center: CGPoint,
        radius: CGFloat,
        color: UIColor,
        lineWidth: CGFloat
    ) {
        let p = makeFivePointStarPath(center: center, outerRadius: radius, innerRadius: radius * 0.42)
        cg.saveGState()
        color.setStroke()
        cg.setLineWidth(lineWidth)
        cg.setLineJoin(.round)
        cg.setLineCap(.round)
        cg.addPath(p)
        cg.strokePath()
        cg.restoreGState()
    }

    private static func drawWhiteBauble(
        cg: CGContext,
        center: CGPoint,
        radius: CGFloat,
        color: UIColor,
        lineWidth: CGFloat
    ) {
        cg.saveGState()
        color.setStroke()
        cg.setLineWidth(lineWidth)
        cg.setLineCap(.round)
        cg.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        cg.stroke(CGRect(x: center.x - radius * 0.28, y: center.y - radius * 1.24, width: radius * 0.56, height: radius * 0.26))
        cg.move(to: CGPoint(x: center.x, y: center.y - radius * 1.24))
        cg.addLine(to: CGPoint(x: center.x, y: center.y - radius * 2.05))
        cg.move(to: CGPoint(x: center.x - radius * 0.88, y: center.y))
        cg.addQuadCurve(to: CGPoint(x: center.x + radius * 0.88, y: center.y), control: CGPoint(x: center.x, y: center.y + radius * 0.32))
        cg.strokePath()
        cg.restoreGState()
    }

    private static func drawWhiteMiniPineTree(
        cg: CGContext,
        center: CGPoint,
        size: CGFloat,
        color: UIColor,
        lineWidth: CGFloat
    ) {
        cg.saveGState()
        color.setStroke()
        cg.setLineWidth(lineWidth)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        let topY = center.y - size * 0.55
        let botY = center.y + size * 0.45
        let p = CGMutablePath()
        p.move(to: CGPoint(x: center.x, y: topY))
        p.addLine(to: CGPoint(x: center.x - size * 0.28, y: topY + size * 0.34))
        p.addLine(to: CGPoint(x: center.x + size * 0.28, y: topY + size * 0.34))
        p.closeSubpath()
        p.move(to: CGPoint(x: center.x, y: topY + size * 0.24))
        p.addLine(to: CGPoint(x: center.x - size * 0.38, y: topY + size * 0.64))
        p.addLine(to: CGPoint(x: center.x + size * 0.38, y: topY + size * 0.64))
        p.closeSubpath()
        p.move(to: CGPoint(x: center.x, y: topY + size * 0.52))
        p.addLine(to: CGPoint(x: center.x - size * 0.46, y: botY))
        p.addLine(to: CGPoint(x: center.x + size * 0.46, y: botY))
        p.closeSubpath()
        p.move(to: CGPoint(x: center.x, y: botY))
        p.addLine(to: CGPoint(x: center.x, y: botY + size * 0.16))
        cg.addPath(p)
        cg.strokePath()
        cg.restoreGState()
    }

    private static func drawWhiteGingerbread(
        cg: CGContext,
        center: CGPoint,
        size: CGFloat,
        color: UIColor,
        lineWidth: CGFloat
    ) {
        cg.saveGState()
        cg.translateBy(x: center.x, y: center.y)
        cg.rotate(by: 0.22)
        color.setStroke()
        cg.setLineWidth(lineWidth)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        let headR = size * 0.20
        cg.strokeEllipse(in: CGRect(x: -headR, y: -size * 0.48, width: headR * 2, height: headR * 2))
        let body = UIBezierPath(roundedRect: CGRect(x: -size * 0.24, y: -size * 0.08, width: size * 0.48, height: size * 0.46), cornerRadius: size * 0.14)
        body.lineWidth = lineWidth
        body.stroke()
        cg.move(to: CGPoint(x: -size * 0.44, y: size * 0.04))
        cg.addLine(to: CGPoint(x: -size * 0.22, y: size * 0.08))
        cg.move(to: CGPoint(x: size * 0.22, y: size * 0.08))
        cg.addLine(to: CGPoint(x: size * 0.44, y: size * 0.04))
        cg.move(to: CGPoint(x: -size * 0.12, y: size * 0.36))
        cg.addLine(to: CGPoint(x: -size * 0.18, y: size * 0.56))
        cg.move(to: CGPoint(x: size * 0.12, y: size * 0.36))
        cg.addLine(to: CGPoint(x: size * 0.18, y: size * 0.56))
        cg.strokePath()
        cg.restoreGState()
    }

    private static func drawWhiteCornerSquiggle(
        cg: CGContext,
        corner: CGPoint,
        armX: CGFloat,
        armY: CGFloat,
        color: UIColor,
        lineWidth: CGFloat
    ) {
        cg.saveGState()
        color.setStroke()
        cg.setLineWidth(lineWidth)
        cg.setLineCap(.round)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: corner.x, y: corner.y + armY))
        p.addCurve(
            to: corner,
            control1: CGPoint(x: corner.x - abs(armX) * 0.08, y: corner.y + armY * 0.65),
            control2: CGPoint(x: corner.x + abs(armX) * 0.08, y: corner.y + armY * 0.30)
        )
        p.addCurve(
            to: CGPoint(x: corner.x + armX, y: corner.y),
            control1: CGPoint(x: corner.x + armX * 0.35, y: corner.y + abs(armY) * 0.08),
            control2: CGPoint(x: corner.x + armX * 0.70, y: corner.y - abs(armY) * 0.08)
        )
        cg.addPath(p)
        cg.strokePath()
        cg.restoreGState()
    }

    private static func drawMiniWhiteHeart(cg: CGContext, center: CGPoint, size: CGFloat, color: UIColor) {
        let path = makeHeartPath(center: center, size: size)
        cg.saveGState()
        color.setFill()
        cg.addPath(path)
        cg.fillPath()
        cg.restoreGState()
    }

    private static func drawWhiteCameraHeartIcon(
        cg: CGContext,
        center: CGPoint,
        width: CGFloat,
        color: UIColor,
        lineWidth: CGFloat
    ) {
        let h = width * 0.72
        let bodyRect = CGRect(x: center.x - width * 0.5, y: center.y - h * 0.45, width: width, height: h)
        cg.saveGState()
        color.setStroke()
        cg.setLineWidth(lineWidth)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        let box = UIBezierPath(roundedRect: bodyRect, cornerRadius: h * 0.22)
        box.lineWidth = lineWidth
        box.stroke()
        let topBump = UIBezierPath(roundedRect: CGRect(x: center.x - width * 0.22, y: bodyRect.minY - h * 0.18, width: width * 0.44, height: h * 0.18), cornerRadius: h * 0.06)
        topBump.lineWidth = lineWidth
        topBump.stroke()
        let heart = makeHeartPath(center: CGPoint(x: center.x, y: bodyRect.midY + h * 0.04), size: h * 0.48)
        cg.addPath(heart)
        cg.strokePath()
        // Ribbon flourish below camera icon
        let fy = bodyRect.maxY + h * 0.36
        cg.move(to: CGPoint(x: center.x - width * 0.56, y: fy))
        cg.addCurve(to: CGPoint(x: center.x + width * 0.56, y: fy), control1: CGPoint(x: center.x - width * 0.18, y: fy - h * 0.28), control2: CGPoint(x: center.x + width * 0.18, y: fy + h * 0.28))
        cg.strokePath()
        cg.restoreGState()
    }

    // MARK: - Frame 2: Việt Nam 2/9 (300 DPI Kraft Paper + Air Mail Postmark + Calendar + Ao Dai Couple)

    private static func drawVietnamSeptember2Background(
        cg: CGContext,
        rect: CGRect,
        assetManager: PhotoboothAssetManager
    ) {
        let w = rect.width
        let h = rect.height
        // Warm vintage parchment cream base
        UIColor(red: 0.918, green: 0.882, blue: 0.788, alpha: 1.0).setFill()
        cg.fill(rect)

        // Blend bundled authentic matte stationery paper fibers for natural non-AI grain
        if let washi = assetManager.bundledFrameTextureImage(filename: "StudioTextures/pb_studio_tex_washi_cream.jpg"),
           let washiCG = washi.cgImage {
            cg.saveGState()
            cg.setAlpha(0.36)
            drawAspectFillCGImage(washiCG, in: rect, mirrored: false, context: cg)
            cg.restoreGState()
        }

        // Layered torn-kraft side strips along left & right edges
        let kraftSide = UIColor(red: 0.768, green: 0.692, blue: 0.545, alpha: 0.92)
        let sideWidth = w * 0.044
        let segs = 32
        cg.saveGState()
        kraftSide.setFill()
        for isRight in [false, true] {
            let p = CGMutablePath()
            if !isRight {
                p.move(to: CGPoint(x: 0, y: 0))
                for i in 0...segs {
                    let t = CGFloat(i) / CGFloat(segs)
                    let jitter = sin(t * 23.0 + 0.7) * (w * 0.008) + cos(t * 47.0) * (w * 0.004)
                    p.addLine(to: CGPoint(x: sideWidth + jitter, y: t * h))
                }
                p.addLine(to: CGPoint(x: 0, y: h))
            } else {
                p.move(to: CGPoint(x: w, y: 0))
                for i in 0...segs {
                    let t = CGFloat(i) / CGFloat(segs)
                    let jitter = sin(t * 19.0 + 1.9) * (w * 0.008) + cos(t * 41.0) * (w * 0.004)
                    p.addLine(to: CGPoint(x: w - sideWidth - jitter, y: t * h))
                }
                p.addLine(to: CGPoint(x: w, y: h))
            }
            p.closeSubpath()
            cg.addPath(p)
            cg.fillPath()
        }
        cg.restoreGState()
    }

    private static func drawVietnamSeptember2OverDetails(
        cg: CGContext,
        rect: CGRect,
        slotRects: [CGRect]
    ) {
        let w = rect.width
        let h = rect.height
        let topSlotY = slotRects.map(\.minY).min() ?? (h * 0.06)
        let bottomSlotY = slotRects.map(\.maxY).max() ?? (h * 0.88)
        let flagRed = UIColor(red: 0.796, green: 0.133, blue: 0.165, alpha: 1.0)
        let starGold = UIColor(red: 0.976, green: 0.820, blue: 0.173, alpha: 1.0)
        let stampInk = UIColor(red: 0.18, green: 0.14, blue: 0.11, alpha: 0.78)

        // 1. Top-left circular Vietnam Air Mail postmark + wavy cancel lines
        let badgeR = min(w * 0.072, max(24.0, topSlotY * 0.92))
        let stampCenter = CGPoint(x: w * 0.115, y: max(badgeR * 1.15, topSlotY * 0.64))
        cg.saveGState()
        stampInk.withAlphaComponent(0.42).setStroke()
        cg.setLineWidth(max(1.2, w * 0.0020))
        for row in 0..<5 {
            let ly = stampCenter.y - badgeR * 0.55 + CGFloat(row) * (badgeR * 0.27)
            let wave = CGMutablePath()
            let startX = stampCenter.x + badgeR * 0.70
            let spanW = w * 0.24
            wave.move(to: CGPoint(x: startX, y: ly))
            for k in 1...8 {
                let x0 = startX + spanW * (CGFloat(k - 1) / 8.0)
                let x1 = startX + spanW * (CGFloat(k) / 8.0)
                let dir: CGFloat = (k % 2 == 0) ? -1 : 1
                wave.addQuadCurve(to: CGPoint(x: x1, y: ly), control: CGPoint(x: (x0 + x1) * 0.5, y: ly + dir * badgeR * 0.11))
            }
            cg.addPath(wave)
            cg.strokePath()
        }

        // Red flag circle + 5-point golden star
        flagRed.setFill()
        cg.fillEllipse(in: CGRect(x: stampCenter.x - badgeR * 0.72, y: stampCenter.y - badgeR * 0.72, width: badgeR * 1.44, height: badgeR * 1.44))
        starGold.setFill()
        cg.addPath(makeFivePointStarPath(center: stampCenter, outerRadius: badgeR * 0.42, innerRadius: badgeR * 0.17))
        cg.fillPath()

        // Outer circular postmark ring + "AIR MAIL" label
        stampInk.withAlphaComponent(0.55).setStroke()
        cg.setLineWidth(max(1.0, w * 0.0018))
        cg.setLineDash(phase: 0, lengths: [max(3, w * 0.006), max(2, w * 0.004)])
        cg.strokeEllipse(in: CGRect(x: stampCenter.x - badgeR, y: stampCenter.y - badgeR, width: badgeR * 2, height: badgeR * 2))
        cg.setLineDash(phase: 0, lengths: [])
        let airPara = NSMutableParagraphStyle()
        airPara.alignment = .center
        let airFont = UIFont.monospacedSystemFont(ofSize: max(6.0, badgeR * 0.23), weight: .bold)
        NSString(string: "AIR MAIL").draw(
            in: CGRect(x: stampCenter.x - badgeR, y: stampCenter.y + badgeR * 0.74, width: badgeR * 2, height: badgeR * 0.34),
            withAttributes: [.font: airFont, .foregroundColor: stampInk, .paragraphStyle: airPara]
        )
        cg.restoreGState()

        // 2. Top-center cute pastel peach arched hands framing a Vietnam star heart
        let archW = min(w * 0.20, max(54.0, badgeR * 2.5))
        let archCenter = CGPoint(x: w * 0.50, y: max(topSlotY - archW * 0.14, badgeR * 0.95))
        drawVietnamHandHeartArch(cg: cg, center: archCenter, width: archW, flagRed: flagRed, starGold: starGold)

        // 3. Top-right stacked "VIET / NAM / ESE" bold red editorial block
        let vBlockW = min(w * 0.22, max(58.0, badgeR * 2.4))
        let vFontSize = max(9.0, vBlockW * 0.24)
        let vPara = NSMutableParagraphStyle()
        vPara.alignment = .center
        vPara.maximumLineHeight = vFontSize * 0.96
        let vAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: vFontSize, weight: .black),
            .foregroundColor: UIColor(red: 0.77, green: 0.19, blue: 0.15, alpha: 0.94),
            .kern: NSNumber(value: Double(vFontSize * 0.06)),
            .paragraphStyle: vPara
        ]
        cg.saveGState()
        let vOrigin = CGPoint(x: w - w * 0.06 - vBlockW * 0.5, y: stampCenter.y)
        cg.translateBy(x: vOrigin.x, y: vOrigin.y)
        cg.rotate(by: -0.04)
        NSString(string: "VIET\nNAM\nESE").draw(
            in: CGRect(x: -vBlockW * 0.5, y: -vFontSize * 1.55, width: vBlockW, height: vFontSize * 3.3),
            withAttributes: vAttrs
        )
        cg.restoreGState()

        // 4. Center mini tear-off calendar badge ("2 SEPTEMBER")
        let calW = min(w * 0.135, max(44.0, w * 0.115))
        let calH = calW * 1.12
        let calCenter: CGPoint = {
            if slotRects.count >= 4 {
                let minX = slotRects.map(\.minX).min() ?? 0
                let maxX = slotRects.map(\.maxX).max() ?? w
                let minY = slotRects.map(\.minY).min() ?? 0
                let maxY = slotRects.map(\.maxY).max() ?? h
                return CGPoint(x: (minX + maxX) * 0.5, y: (minY + maxY) * 0.5)
            } else if slotRects.count >= 2 {
                return CGPoint(x: w * 0.5, y: (slotRects[0].maxY + slotRects[1].minY) * 0.5)
            }
            return CGPoint(x: w * 0.82, y: bottomSlotY - calH * 0.35)
        }()
        drawSeptember2CalendarCard(cg: cg, center: calCenter, size: CGSize(width: calW, height: calH), flagRed: flagRed)

        // 5. Bottom-center cute Ao Dai couple raising mini Vietnam flags
        let footerH = max(24.0, h - bottomSlotY)
        let coupleH = min(footerH * 1.15, w * 0.18)
        let coupleBaseY = min(h - max(4.0, h * 0.005), bottomSlotY + footerH * 0.94)
        drawVietnamAoDaiCouple(
            cg: cg,
            bottomCenter: CGPoint(x: w * 0.50, y: coupleBaseY),
            height: coupleH,
            flagRed: flagRed,
            starGold: starGold
        )
    }

    private static func drawVietnamHandHeartArch(
        cg: CGContext,
        center: CGPoint,
        width: CGFloat,
        flagRed: UIColor,
        starGold: UIColor
    ) {
        let h = width * 0.62
        let peach = UIColor(red: 0.96, green: 0.77, blue: 0.61, alpha: 1.0)
        let peachOutline = UIColor(red: 0.80, green: 0.58, blue: 0.43, alpha: 0.75)

        cg.saveGState()
        peach.setStroke()
        cg.setLineWidth(max(5.0, width * 0.145))
        cg.setLineCap(.round)
        let arch = CGMutablePath()
        arch.move(to: CGPoint(x: center.x - width * 0.38, y: center.y + h * 0.34))
        arch.addCurve(
            to: CGPoint(x: center.x + width * 0.38, y: center.y + h * 0.34),
            control1: CGPoint(x: center.x - width * 0.32, y: center.y - h * 0.54),
            control2: CGPoint(x: center.x + width * 0.32, y: center.y - h * 0.54)
        )
        cg.addPath(arch)
        cg.strokePath()

        // Delicate knuckle notch in top center
        peachOutline.setStroke()
        cg.setLineWidth(max(1.0, width * 0.015))
        cg.move(to: CGPoint(x: center.x, y: center.y - h * 0.34))
        cg.addLine(to: CGPoint(x: center.x, y: center.y - h * 0.16))
        cg.strokePath()

        // Crimson heart with golden 5-point star centered inside the arch
        let heartCenter = CGPoint(x: center.x, y: center.y - h * 0.16)
        let heartSize = width * 0.36
        flagRed.setFill()
        cg.addPath(makeHeartPath(center: heartCenter, size: heartSize))
        cg.fillPath()
        starGold.setFill()
        cg.addPath(makeFivePointStarPath(center: CGPoint(x: heartCenter.x, y: heartCenter.y + heartSize * 0.02), outerRadius: heartSize * 0.25, innerRadius: heartSize * 0.10))
        cg.fillPath()
        cg.restoreGState()
    }

    private static func drawSeptember2CalendarCard(
        cg: CGContext,
        center: CGPoint,
        size: CGSize,
        flagRed: UIColor
    ) {
        cg.saveGState()
        cg.translateBy(x: center.x, y: center.y)
        cg.rotate(by: -0.045)
        let cardRect = CGRect(x: -size.width * 0.5, y: -size.height * 0.5, width: size.width, height: size.height)

        cg.setShadow(offset: CGSize(width: 0, height: max(2.0, size.height * 0.04)), blur: max(4.0, size.width * 0.08), color: UIColor.black.withAlphaComponent(0.24).cgColor)
        UIColor(red: 0.985, green: 0.968, blue: 0.932, alpha: 1.0).setFill()
        cg.fill(cardRect)
        cg.setShadow(offset: .zero, blur: 0, color: nil)

        // Crimson top binding bar + 3 tiny spiral rings
        let barH = size.height * 0.24
        flagRed.setFill()
        cg.fill(CGRect(x: cardRect.minX, y: cardRect.minY, width: size.width, height: barH))
        UIColor(red: 0.98, green: 0.96, blue: 0.92, alpha: 0.95).setFill()
        let ringW = max(2.5, size.width * 0.075)
        let ringH = max(5.0, barH * 0.58)
        for frac in [0.24, 0.50, 0.76] as [CGFloat] {
            cg.fill(CGRect(x: cardRect.minX + size.width * frac - ringW * 0.5, y: cardRect.minY - ringH * 0.30, width: ringW, height: ringH))
        }

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let numFont = UIFont.systemFont(ofSize: max(12.0, size.height * 0.40), weight: .black)
        let monthFont = UIFont.systemFont(ofSize: max(5.5, size.width * 0.135), weight: .bold)
        let ink = UIColor(red: 0.18, green: 0.13, blue: 0.10, alpha: 0.95)
        NSString(string: "2").draw(
            in: CGRect(x: cardRect.minX, y: cardRect.minY + barH + size.height * 0.02, width: size.width, height: size.height * 0.46),
            withAttributes: [.font: numFont, .foregroundColor: ink, .paragraphStyle: para]
        )
        NSString(string: "SEPTEMBER").draw(
            in: CGRect(x: cardRect.minX, y: cardRect.maxY - size.height * 0.25, width: size.width, height: size.height * 0.22),
            withAttributes: [.font: monthFont, .foregroundColor: ink.withAlphaComponent(0.84), .kern: NSNumber(value: Double(size.width * 0.01)), .paragraphStyle: para]
        )
        cg.restoreGState()
    }

    private static func drawVietnamAoDaiCouple(
        cg: CGContext,
        bottomCenter: CGPoint,
        height: CGFloat,
        flagRed: UIColor,
        starGold: UIColor
    ) {
        let h = height
        let inkDark = UIColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1.0)
        let aoDaiWhite = UIColor(red: 0.985, green: 0.980, blue: 0.965, alpha: 1.0)
        let peach = UIColor(red: 0.96, green: 0.80, blue: 0.67, alpha: 1.0)

        cg.saveGState()
        cg.translateBy(x: bottomCenter.x, y: bottomCenter.y)

        // Left figure: girl in flowing white Ao Dai + dark hair bun
        let lx = -h * 0.30
        aoDaiWhite.setFill()
        let dress = CGMutablePath()
        dress.move(to: CGPoint(x: lx - h * 0.10, y: -h * 0.48))
        dress.addLine(to: CGPoint(x: lx + h * 0.10, y: -h * 0.48))
        dress.addQuadCurve(to: CGPoint(x: lx + h * 0.18, y: 0), control: CGPoint(x: lx + h * 0.14, y: -h * 0.22))
        dress.addLine(to: CGPoint(x: lx - h * 0.20, y: 0))
        dress.addQuadCurve(to: CGPoint(x: lx - h * 0.10, y: -h * 0.48), control: CGPoint(x: lx - h * 0.16, y: -h * 0.24))
        dress.closeSubpath()
        cg.addPath(dress)
        cg.fillPath()
        inkDark.withAlphaComponent(0.28).setStroke()
        cg.setLineWidth(max(1.0, h * 0.012))
        cg.addPath(dress)
        cg.strokePath()

        let headR = h * 0.105
        peach.setFill()
        cg.fillEllipse(in: CGRect(x: lx - headR, y: -h * 0.67, width: headR * 2, height: headR * 2))
        inkDark.setFill()
        cg.fillEllipse(in: CGRect(x: lx - headR * 1.15, y: -h * 0.69, width: headR * 1.7, height: headR * 1.6))
        cg.fillEllipse(in: CGRect(x: lx - headR * 1.55, y: -h * 0.60, width: headR * 0.72, height: headR * 0.72))

        // Right figure: boy in charcoal traditional tunic
        let rx = h * 0.30
        inkDark.setFill()
        let tunic = CGMutablePath()
        tunic.move(to: CGPoint(x: rx - h * 0.11, y: -h * 0.50))
        tunic.addLine(to: CGPoint(x: rx + h * 0.11, y: -h * 0.50))
        tunic.addLine(to: CGPoint(x: rx + h * 0.16, y: 0))
        tunic.addLine(to: CGPoint(x: rx - h * 0.16, y: 0))
        tunic.closeSubpath()
        cg.addPath(tunic)
        cg.fillPath()
        peach.setFill()
        cg.fillEllipse(in: CGRect(x: rx - headR, y: -h * 0.69, width: headR * 2, height: headR * 2))
        inkDark.setFill()
        cg.fillEllipse(in: CGRect(x: rx - headR * 0.55, y: -h * 0.71, width: headR * 1.65, height: headR * 1.50))

        // Raised arms meeting in center holding mini Vietnam flags
        aoDaiWhite.setStroke()
        cg.setLineWidth(max(2.6, h * 0.068))
        cg.setLineCap(.round)
        cg.move(to: CGPoint(x: lx + h * 0.08, y: -h * 0.44))
        cg.addLine(to: CGPoint(x: -h * 0.04, y: -h * 0.56))
        cg.strokePath()

        inkDark.setStroke()
        cg.move(to: CGPoint(x: rx - h * 0.08, y: -h * 0.46))
        cg.addLine(to: CGPoint(x: h * 0.04, y: -h * 0.56))
        cg.strokePath()

        // Two fluttering mini Vietnam flags
        let poleStroke = max(1.4, h * 0.018)
        let flagW = h * 0.32
        let flagH = h * 0.21
        for (dir, tilt) in [(-1.0 as CGFloat, -0.26 as CGFloat), (1.0 as CGFloat, 0.26 as CGFloat)] {
            cg.saveGState()
            cg.translateBy(x: dir * h * 0.04, y: -h * 0.56)
            cg.rotate(by: tilt)
            UIColor(red: 0.45, green: 0.32, blue: 0.20, alpha: 1.0).setStroke()
            cg.setLineWidth(poleStroke)
            cg.move(to: .zero)
            cg.addLine(to: CGPoint(x: 0, y: -h * 0.42))
            cg.strokePath()

            let fx: CGFloat = dir < 0 ? -flagW : 0
            let fRect = CGRect(x: fx, y: -h * 0.42, width: flagW, height: flagH)
            flagRed.setFill()
            cg.fill(fRect)
            starGold.setFill()
            cg.addPath(makeFivePointStarPath(center: CGPoint(x: fRect.midX, y: fRect.midY), outerRadius: flagH * 0.30, innerRadius: flagH * 0.12))
            cg.fillPath()
            cg.restoreGState()
        }
        cg.restoreGState()
    }

    private static func makeFivePointStarPath(center: CGPoint, outerRadius: CGFloat, innerRadius: CGFloat) -> CGPath {
        let p = CGMutablePath()
        for i in 0..<10 {
            let angle = -CGFloat.pi * 0.5 + CGFloat(i) * (.pi / 5.0)
            let rad = (i % 2 == 0) ? outerRadius : innerRadius
            let pt = CGPoint(x: center.x + cos(angle) * rad, y: center.y + sin(angle) * rad)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }

    private static func makeHeartPath(center: CGPoint, size: CGFloat) -> CGPath {
        let s = size * 0.5
        let p = CGMutablePath()
        p.move(to: CGPoint(x: center.x, y: center.y + s * 0.85))
        p.addCurve(
            to: CGPoint(x: center.x, y: center.y - s * 0.32),
            control1: CGPoint(x: center.x - s * 1.15, y: center.y + s * 0.18),
            control2: CGPoint(x: center.x - s * 0.92, y: center.y - s * 0.98)
        )
        p.addCurve(
            to: CGPoint(x: center.x, y: center.y + s * 0.85),
            control1: CGPoint(x: center.x + s * 0.92, y: center.y - s * 0.98),
            control2: CGPoint(x: center.x + s * 1.15, y: center.y + s * 0.18)
        )
        p.closeSubpath()
        return p
    }

    private static func drawFilmFrameIndex(index: Int, slotRect: CGRect, canvasWidth: CGFloat) {
        let ink = UIColor(red: 0.94, green: 0.67, blue: 0.24, alpha: 0.88)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: max(7.0, canvasWidth * 0.016), weight: .bold),
            .foregroundColor: ink
        ]
        NSString(string: "\(index)A").draw(at: CGPoint(x: slotRect.minX + 4, y: slotRect.maxY + 2), withAttributes: attrs)
    }

    // MARK: - Editorial Footer + Real Scannable CIQRCodeGenerator Stamp

    private static func drawEditorialFooter(
        cg: CGContext,
        rect: CGRect,
        slotRects: [CGRect],
        config: PhotoboothStripConfig
    ) {
        let w = rect.width
        let h = rect.height
        let ink = config.frameStyle.usesLightInk
            ? UIColor(white: 0.95, alpha: 0.92)
            : UIColor(white: 0.12, alpha: 0.90)
        let subInk = ink.withAlphaComponent(0.58)

        // Bố cục 6 Cut Studio (Photo Time 6CUTS): thanh tiêu đề đậm nằm phía trên cùng + vạch phim tinh giản 2 bên
        if config.layout == .photoTime6Cut {
            let topSlotY = slotRects.map(\.minY).min() ?? (h * 0.104)
            let rawCaption = config.customCaption.trimmingCharacters(in: .whitespacesAndNewlines)
            let captionText = (rawCaption.isEmpty ? "ALIGN STUDIO" : rawCaption).uppercased()
            let cleanSubtitle = config.footerSubtitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let df = DateFormatter()
            df.dateFormat = "yyyy . MM . dd"
            let dateStr = df.string(from: Date())

            let headerPara = NSMutableParagraphStyle()
            headerPara.alignment = .center
            headerPara.lineBreakMode = .byTruncatingTail

            let headerFontSize = max(14.0, w * 0.036)
            let headerAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: headerFontSize, weight: .heavy),
                .foregroundColor: ink,
                .kern: NSNumber(value: Double(w * 0.0055)),
                .paragraphStyle: headerPara
            ]
            let headerRect: CGRect = {
                let baseInset = w * 0.055
                let qrSize = min(topSlotY * 0.74, w * 0.132)
                if config.showQRStamp {
                    let qrOnLeft = (config.qrPosition == .footerLeft)
                    let qrX = qrOnLeft ? (w * 0.044) : (w - w * 0.044 - qrSize)
                    let qrY = (topSlotY - qrSize) * 0.52
                    let qrRect = CGRect(x: qrX, y: qrY, width: qrSize, height: qrSize)
                    let payload = config.qrPayload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "\(captionText) · \(dateStr)"
                        : config.qrPayload
                    drawCrispStudioQR(
                        cg: cg,
                        rect: qrRect,
                        payload: payload,
                        style: config.qrStyle,
                        frameStyle: config.frameStyle,
                        elevatedShadow: false
                    )
                    let reserved = qrSize + w * 0.030
                    let minX = baseInset + (qrOnLeft ? reserved : 0)
                    let maxX = w - baseInset - (qrOnLeft ? 0 : reserved)
                    return CGRect(
                        x: minX,
                        y: (topSlotY - headerFontSize * 1.25) * 0.54,
                        width: max(w * 0.36, maxX - minX),
                        height: headerFontSize * 1.35
                    )
                }
                return CGRect(
                    x: w * 0.08,
                    y: (topSlotY - headerFontSize * 1.25) * 0.54,
                    width: w * 0.84,
                    height: headerFontSize * 1.35
                )
            }()
            NSString(string: captionText).draw(in: headerRect, withAttributes: headerAttrs)

            // Vạch định vị phim tinh tế hai bên mép giấy chuẩn 6CUTS
            cg.saveGState()
            ink.withAlphaComponent(0.30).setFill()
            let notchW = max(2.0, w * 0.0055)
            let notchH = max(10.0, h * 0.012)
            for row in 0..<3 {
                let rowSlotIdx = row * 2
                if rowSlotIdx < slotRects.count {
                    let midY = slotRects[rowSlotIdx].midY - notchH * 0.5
                    cg.fill(CGRect(x: w * 0.014, y: midY, width: notchW, height: notchH))
                    cg.fill(CGRect(x: w - w * 0.014 - notchW, y: midY, width: notchW, height: notchH))
                }
            }
            cg.restoreGState()

            // Dòng ngày / phụ đề gọn ở viền đáy (không bao giờ bị mã QR đè lên)
            let bottomSlotY = slotRects.map(\.maxY).max() ?? (h * 0.956)
            let bottomBandH = max(12.0, h - bottomSlotY)
            if config.showDateStamp || !cleanSubtitle.isEmpty {
                let subText = (!cleanSubtitle.isEmpty && config.showDateStamp)
                    ? "\(cleanSubtitle)  ·  \(dateStr)"
                    : (!cleanSubtitle.isEmpty ? cleanSubtitle : dateStr)
                let subFontSize = max(7.0, w * 0.0145)
                let subAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: subFontSize, weight: .medium),
                    .foregroundColor: subInk,
                    .paragraphStyle: headerPara
                ]
                let subRect = CGRect(
                    x: w * 0.08,
                    y: bottomSlotY + (bottomBandH - subFontSize * 1.25) * 0.5,
                    width: w * 0.84,
                    height: subFontSize * 1.35
                )
                NSString(string: subText).draw(in: subRect, withAttributes: subAttrs)
            }
            return
        }

        let bottomSlotY = slotRects.map(\.maxY).max() ?? (h * 0.85)
        let footerTop = bottomSlotY + h * 0.012
        let footerH = max(14.0, h - footerTop)

        let rawCaption = config.customCaption.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultCaption: String = {
            switch config.frameStyle {
            case .denimScrapbook: return "Photo Story"
            case .christmasCrimsonDoodle: return "Merry Christmas"
            case .vietnamSeptember2: return "ALIGN STUDIO"
            case .boardingPass: return "PHOTO TIME"
            case .oldmoonWhite: return "ALIGN STUDIO"
            case .seoulSubwaySign: return "SEOUL METRO 02"
            case .y2kFlipPhone: return "CYBER SHOT 2004"
            case .musicPlayerCard: return "NOW PLAYING · 01:28"
            case .strawberryMilkCarton: return "SWEET BERRY STUDIO"
            case .polaroidGalleryNote: return "MUSEUM ARCHIVE"
            case .passportStamp: return "ARRIVAL · APPROVED"
            case .frenchPatisserie: return "MAISON DE PARIS"
            case .matchaLatteMenu: return "MATCHA CLUB"
            case .cassetteMixtape: return "SIDE A · MIXTAPE 90S"
            case .magazineCoverEditorial: return "ATELIER ISSUE"
            case .oldBookPage: return "PAGE 104"
            case .filmContactSheet: return "CONTACT SHEET #01"
            case .studioNewsprint: return "THE ALIGN DAILY"
            case .studioThermalReceipt: return "RECEIPT #0409"
            case .studioGridBlueprint: return "STUDIO ARCHIVE"
            case .studioFilmNegative: return "ALIGN 400 FILM"
            case .editorialMonograph: return "MONOGRAPH NO. 01"
            case .cinemaAnamorphic: return "ANAMORPHIC 2.39:1"
            case .postcardAirMail: return "PAR AVION"
            case .galleryExhibition: return "GALLERY EDITION"
            default: return "ALIGN STUDIO"
            }
        }()
        let displayCaption: String = {
            if config.frameStyle == .christmasCrimsonDoodle && (rawCaption.isEmpty || rawCaption.uppercased() == "ALIGN STUDIO") {
                return defaultCaption
            }
            return rawCaption.isEmpty ? defaultCaption : rawCaption
        }()

        let df = DateFormatter()
        df.dateFormat = "yyyy . MM . dd"
        let dateStr = df.string(from: Date())
        let cleanSubtitle = config.footerSubtitle.trimmingCharacters(in: .whitespacesAndNewlines)

        // Mọi khung in (80 khung built-in + khung AI + màu tùy chỉnh) đều bật/tắt mã QR nhất quán qua `config.showQRStamp`.
        let shouldDrawQR = config.showQRStamp
        let effectiveQRPayload: String = {
            let custom = config.qrPayload.trimmingCharacters(in: .whitespacesAndNewlines)
            if !custom.isEmpty { return custom }
            if !cleanSubtitle.isEmpty {
                return "\(displayCaption) · \(cleanSubtitle) · \(dateStr)"
            }
            return "\(displayCaption) · \(dateStr)"
        }()

        // Nếu là bản 2×4 Đôi: vẽ chân trang cân đối cho CẢ 2 dải trái & phải!
        let footerColumns: [CGRect] = (config.layout == .twin2x4)
            ? [CGRect(x: 0, y: footerTop, width: w * 0.5, height: footerH), CGRect(x: w * 0.5, y: footerTop, width: w * 0.5, height: footerH)]
            : [CGRect(x: 0, y: footerTop, width: w, height: footerH)]

        for (colIdx, colRect) in footerColumns.enumerated() {
            let cw = colRect.width
            let cx0 = colRect.minX
            let qrInFooter = shouldDrawQR && (config.qrPosition != .topCorner)
            let qrOnLeft = (config.qrPosition == .footerLeft)

            // Giáng Sinh Đỏ: vẽ biểu tượng máy ảnh trái tim trắng ở dải phải bản 2×4 Đôi
            if config.frameStyle == .christmasCrimsonDoodle && config.layout == .twin2x4 && colIdx == 1 && !qrInFooter {
                let iconW = min(cw * 0.22, footerH * 0.62)
                drawWhiteCameraHeartIcon(
                    cg: cg,
                    center: CGPoint(x: cx0 + cw * 0.5, y: footerTop + footerH * 0.44),
                    width: iconW,
                    color: UIColor(red: 0.99, green: 0.97, blue: 0.94, alpha: 0.94),
                    lineWidth: max(1.6, cw * 0.0045)
                )
                continue
            }

            let isReceiptBarcodeStyle = (
                config.frameStyle == .thermalReceipt ||
                config.frameStyle == .studioThermalReceipt ||
                config.frameStyle == .magazineCoverEditorial
            )
            if isReceiptBarcodeStyle {
                let barW = cw * (qrInFooter ? 0.34 : 0.44)
                let barX: CGFloat = {
                    if !qrInFooter { return cx0 + (cw - barW) * 0.5 }
                    return qrOnLeft ? (cx0 + cw - cw * 0.08 - barW) : (cx0 + cw * 0.08)
                }()
                let barY = footerTop + footerH * 0.46
                let barH = footerH * 0.24
                ink.setFill()
                var bx = barX
                var k = 0
                while bx < barX + barW {
                    let lw = CGFloat(((k * 7 + 3) % 4) + 1) * max(1.0, cw * 0.0028)
                    if k % 2 == 0 {
                        cg.fill(CGRect(x: bx, y: barY, width: lw, height: barH))
                    }
                    bx += lw + max(1.0, cw * 0.002)
                    k += 1
                }
            }

            // Thanh tiến trình bài hát cho khung Trình Phát Nhạc
            if config.frameStyle == .musicPlayerCard {
                let trackW = cw * 0.68
                let trackX = cx0 + (cw - trackW) * 0.5
                let trackY = footerTop + footerH * 0.14
                let trackH = max(2.0, cw * 0.005)
                UIColor.white.withAlphaComponent(0.24).setFill()
                cg.fill(CGRect(x: trackX, y: trackY, width: trackW, height: trackH))
                UIColor.white.withAlphaComponent(0.92).setFill()
                cg.fill(CGRect(x: trackX, y: trackY, width: trackW * 0.42, height: trackH))
                let knobR = max(3.5, cw * 0.009)
                cg.fillEllipse(in: CGRect(x: trackX + trackW * 0.42 - knobR, y: trackY + trackH * 0.5 - knobR, width: knobR * 2, height: knobR * 2))
            }

            // Con dấu mộc tròn cho khung Hộ Chiếu / Bưu Thiếp
            if (config.frameStyle == .passportStamp || config.frameStyle == .vintagePostcard || config.frameStyle == .postcardAirMail) && !qrInFooter {
                let stampR = min(footerH * 0.34, cw * 0.075)
                let sx = cx0 + cw - cw * 0.08 - stampR * 2
                let sy = footerTop + (footerH - stampR * 2) * 0.5
                cg.saveGState()
                let stampCol = config.frameStyle == .passportStamp
                    ? UIColor(red: 0.88, green: 0.72, blue: 0.38, alpha: 0.65)
                    : UIColor(red: 0.76, green: 0.24, blue: 0.22, alpha: 0.58)
                stampCol.setStroke()
                cg.setLineWidth(max(1.0, cw * 0.0025))
                cg.strokeEllipse(in: CGRect(x: sx, y: sy, width: stampR * 2, height: stampR * 2))
                cg.strokeEllipse(in: CGRect(x: sx + stampR * 0.22, y: sy + stampR * 0.22, width: stampR * 1.56, height: stampR * 1.56))
                cg.restoreGState()
            }

            // Huy hiệu oval tối giản chuẩn Oldmoon
            if config.frameStyle == .oldmoonWhite && !qrInFooter {
                let ovalW = cw * 0.44
                let ovalH = min(footerH * 0.52, cw * 0.13)
                let ovalRect = CGRect(x: cx0 + (cw - ovalW) * 0.5, y: footerTop + footerH * 0.22, width: ovalW, height: ovalH)
                cg.saveGState()
                ink.setStroke()
                cg.setLineWidth(max(1.2, cw * 0.0032))
                cg.strokeEllipse(in: ovalRect)
                cg.restoreGState()
            }

            // Mã QR Studio vector quét được thật đặt ở chân trang (trái/phải) hoặc góc trên mọi khung
            var qrReservedLeft: CGFloat = 0
            var qrReservedRight: CGFloat = 0
            if shouldDrawQR {
                if config.qrPosition == .topCorner {
                    let qrSize = min(cw * 0.178, h * 0.095)
                    let margin = max(14.0, cw * 0.044)
                    let qrRect = CGRect(
                        x: cx0 + cw - margin - qrSize,
                        y: margin,
                        width: qrSize,
                        height: qrSize
                    )
                    drawCrispStudioQR(
                        cg: cg,
                        rect: qrRect,
                        payload: effectiveQRPayload,
                        style: config.qrStyle,
                        frameStyle: config.frameStyle,
                        elevatedShadow: true
                    )
                } else {
                    let qrSize = min(footerH * 0.72, cw * 0.190)
                    let qrX = qrOnLeft ? (cx0 + cw * 0.062) : (cx0 + cw - cw * 0.062 - qrSize)
                    let qrY = footerTop + (footerH - qrSize) * 0.5
                    let qrRect = CGRect(x: qrX, y: qrY, width: qrSize, height: qrSize)
                    drawCrispStudioQR(
                        cg: cg,
                        rect: qrRect,
                        payload: effectiveQRPayload,
                        style: config.qrStyle,
                        frameStyle: config.frameStyle,
                        elevatedShadow: false
                    )
                    if qrOnLeft {
                        qrReservedLeft = qrSize + cw * 0.032
                    } else {
                        qrReservedRight = qrSize + cw * 0.032
                    }
                }
            }

            let titleFontSize = max(9.0, cw * (config.frameStyle == .denimScrapbook ? 0.035 : 0.027))
            let dateFontSize = max(7.0, cw * 0.017)

            let para = NSMutableParagraphStyle()
            if config.frameStyle == .vietnamSeptember2 && !qrOnLeft {
                para.alignment = .left
            } else if (qrReservedLeft > 0 || qrReservedRight > 0) && isReceiptBarcodeStyle {
                para.alignment = qrOnLeft ? .right : .left
            } else {
                para.alignment = .center
            }
            para.lineBreakMode = .byTruncatingTail

            let titleFont: UIFont = {
                if config.frameStyle == .denimScrapbook || config.frameStyle == .christmasCrimsonDoodle {
                    return UIFont(name: "Georgia-BoldItalic", size: titleFontSize * (config.frameStyle == .christmasCrimsonDoodle ? 1.16 : 1.0))
                        ?? UIFont.italicSystemFont(ofSize: titleFontSize)
                } else if config.frameStyle == .oldmoonWhite || config.frameStyle == .editorialMonograph || config.frameStyle == .galleryExhibition {
                    return UIFont(name: "Georgia-Bold", size: titleFontSize * 0.94) ?? UIFont.boldSystemFont(ofSize: titleFontSize * 0.94)
                }
                return UIFont.systemFont(ofSize: titleFontSize, weight: .bold)
            }()

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: ink,
                .kern: NSNumber(value: Double(cw * ((config.frameStyle == .denimScrapbook || config.frameStyle == .christmasCrimsonDoodle) ? 0.001 : 0.0035))),
                .paragraphStyle: para
            ]
            let textToDraw = (config.frameStyle == .denimScrapbook || config.frameStyle == .christmasCrimsonDoodle)
                ? displayCaption
                : displayCaption.uppercased()

            let baseInset = cw * 0.075
            let textMinX = cx0 + baseInset + qrReservedLeft
            let textMaxX = cx0 + cw - baseInset - qrReservedRight
            let vnLeftCapW = (config.frameStyle == .vietnamSeptember2 && !qrOnLeft) ? (cw * 0.34) : max(cw * 0.36, textMaxX - textMinX)
            let textW = min(max(cw * 0.28, textMaxX - textMinX), vnLeftCapW)

            let titleY: CGFloat = {
                if isReceiptBarcodeStyle { return footerTop + footerH * 0.10 }
                if config.frameStyle == .oldmoonWhite && !qrInFooter { return footerTop + footerH * 0.34 }
                if config.layout == .polaroidClassic { return footerTop + footerH * 0.28 }
                return footerTop + footerH * 0.22
            }()
            let titleRect = CGRect(x: textMinX, y: titleY, width: textW, height: titleFontSize * 1.4)
            NSString(string: textToDraw).draw(in: titleRect, withAttributes: titleAttrs)

            let showSubLine = (config.showDateStamp && config.frameStyle != .oldmoonWhite) || !cleanSubtitle.isEmpty
            if showSubLine {
                let subLineText: String = {
                    let showDate = config.showDateStamp && config.frameStyle != .oldmoonWhite
                    if showDate && !cleanSubtitle.isEmpty {
                        return "\(cleanSubtitle)  ·  \(dateStr)"
                    } else if !cleanSubtitle.isEmpty {
                        return cleanSubtitle
                    } else {
                        return dateStr
                    }
                }()
                let dateAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: dateFontSize, weight: .medium),
                    .foregroundColor: subInk,
                    .paragraphStyle: para
                ]
                let dateY = isReceiptBarcodeStyle ? (footerTop + footerH * 0.75) : (titleRect.maxY + max(2.0, footerH * 0.04))
                let dateRect = CGRect(x: textMinX, y: dateY, width: textW, height: dateFontSize * 1.35)
                NSString(string: subLineText).draw(in: dateRect, withAttributes: dateAttrs)
            }
        }
    }

    /// Vẽ thẻ mã QR Studio vector sắc nét bằng `PhotoboothQRCodeEngine` (4 kiểu đẹp mắt, tương phản > 14:1, dùng trên mọi khung).
    private static func drawCrispStudioQR(
        cg: CGContext,
        rect: CGRect,
        payload: String,
        style: PhotoboothQRStyle,
        frameStyle: PhotoboothFrameStyle,
        elevatedShadow: Bool
    ) {
        let renderPx = max(180, min(640, Int(ceil(max(rect.width, rect.height) * 2.0))))
        guard let cardCG = PhotoboothQRCodeEngine.renderStudioQRCard(
            payload: payload,
            style: style,
            frameStyle: frameStyle,
            pixelSize: renderPx
        ) else {
            return
        }

        cg.saveGState()
        if elevatedShadow {
            cg.setShadow(
                offset: CGSize(width: 0, height: max(2.0, rect.height * 0.03)),
                blur: max(5.0, rect.height * 0.08),
                color: UIColor.black.withAlphaComponent(0.24).cgColor
            )
        }
        cg.interpolationQuality = .high
        UIImage(cgImage: cardCG).draw(in: rect)
        cg.restoreGState()
    }

    private static func drawAspectFillCGImage(
        _ img: CGImage,
        in targetRect: CGRect,
        mirrored: Bool,
        cropOffsetX: CGFloat = 0,
        cropOffsetY: CGFloat = 0,
        zoomScale: CGFloat = 1.0,
        context cg: CGContext
    ) {
        let srcW = CGFloat(img.width)
        let srcH = CGFloat(img.height)
        guard srcW > 0, srcH > 0, targetRect.width > 0, targetRect.height > 0 else { return }

        let clampedZoom = min(2.0, max(1.0, zoomScale))
        let scale = max(targetRect.width / srcW, targetRect.height / srcH) * clampedZoom
        let drawW = srcW * scale
        let drawH = srcH * scale

        let maxShiftX = max(0.0, (drawW - targetRect.width) * 0.5)
        let maxShiftY = max(0.0, (drawH - targetRect.height) * 0.5)
        let clampedX = min(1.0, max(-1.0, cropOffsetX))
        let clampedY = min(1.0, max(-1.0, cropOffsetY))
        // Đảo dấu offset X khi ảnh lật gương để thao tác kéo trái/phải luôn trùng hướng trên màn hình
        let effectiveOffX = mirrored ? -clampedX : clampedX

        let drawX = targetRect.midX - drawW * 0.5 + effectiveOffX * maxShiftX
        let drawY = targetRect.midY - drawH * 0.5 + clampedY * maxShiftY

        cg.saveGState()
        cg.interpolationQuality = .high
        if mirrored {
            cg.translateBy(x: targetRect.midX, y: 0)
            cg.scaleBy(x: -1.0, y: 1.0)
            cg.translateBy(x: -targetRect.midX, y: 0)
        }
        UIImage(cgImage: img).draw(in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
        cg.restoreGState()
    }

    private static func drawVerticalGradient(cg: CGContext, rect: CGRect, top: UIColor, bottom: UIColor) {
        let colors = [top.cgColor, bottom.cgColor] as CFArray
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0]) else {
            top.setFill()
            cg.fill(rect)
            return
        }
        cg.drawLinearGradient(grad, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
    }

    private static func drawPaperFinishOverlay(cg: CGContext, rect: CGRect, finish: PhotoboothPaperFinish) {
        switch finish {
        case .mattePaper:
            return
        case .glossyBooth:
            cg.saveGState()
            let colors = [
                UIColor.white.withAlphaComponent(0.13).cgColor,
                UIColor.white.withAlphaComponent(0.0).cgColor,
                UIColor.white.withAlphaComponent(0.05).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 0.45, 1.0]) {
                cg.drawLinearGradient(
                    grad,
                    start: CGPoint(x: rect.minX, y: rect.minY),
                    end: CGPoint(x: rect.maxX, y: rect.maxY * 0.72),
                    options: []
                )
            }
            cg.restoreGState()
        case .filmGrain:
            guard let grainCG = PhotoboothColorGradingEngine.renderMonochromeFilmGrain(size: rect.size) else { return }
            cg.saveGState()
            cg.setBlendMode(.softLight)
            cg.setAlpha(0.52)
            cg.draw(grainCG, in: rect)
            cg.restoreGState()
        }
    }
}

private extension UIColor {
    convenience init?(hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else { return nil }
        let r = CGFloat((val >> 16) & 0xFF) / 255.0
        let g = CGFloat((val >> 8) & 0xFF) / 255.0
        let b = CGFloat(val & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: 1.0)
    }
}
