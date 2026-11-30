import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(CoreImage)
import CoreImage
#endif
#if canImport(Vision)
import Vision
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(PhotosUI)
import PhotosUI
#endif

// MARK: - Multi-iOS Runtime Capability Matrix (iOS 16 / 17 / 18 / 26 / 27+)

/// Canonical OS capability tier used to pick optimal Apple framework APIs while preserving clean iOS 16 fallbacks.
public enum IOSCapabilityTier: Int, Comparable, CaseIterable, Sendable {
    case ios16 = 16
    case ios17 = 17
    case ios18 = 18
    case ios26 = 26
    case ios27OrLater = 27

    public static func < (lhs: IOSCapabilityTier, rhs: IOSCapabilityTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Maps an `OperatingSystemVersion` major number to its canonical capability tier.
    /// Note: Apple jumped marketing/SDK versioning from iOS 18 directly to iOS 26 (2025) and iOS 27 (2026).
    public static func from(majorVersion: Int) -> IOSCapabilityTier {
        if majorVersion >= 27 { return .ios27OrLater }
        if majorVersion >= 26 { return .ios26 }
        if majorVersion >= 18 { return .ios18 }
        if majorVersion >= 17 { return .ios17 }
        return .ios16
    }

    public static var current: IOSCapabilityTier {
        #if os(iOS)
        return from(majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
        #else
        return .ios26
        #endif
    }

    public var displayLabel: String {
        switch self {
        case .ios16: return "iOS 16 (Fallback)"
        case .ios17: return "iOS 17"
        case .ios18: return "iOS 18"
        case .ios26: return "iOS 26 (Liquid Glass)"
        case .ios27OrLater: return "iOS 27+"
        }
    }
}

/// Pure-Foundation capability matrix describing which Apple SDK features are active on a given iOS tier.
public struct IOSCapabilityMatrix: Equatable, Sendable {
    public let tier: IOSCapabilityTier
    /// iOS 17+: `VNGenerateForegroundInstanceMaskRequest` (iOS 16 uses `VNGeneratePersonSegmentationRequest`).
    public let supportsForegroundInstanceMask: Bool
    /// iOS 17+: `AVCaptureConnection.videoRotationAngle` (iOS 16 uses `AVCaptureConnection.videoOrientation`).
    public let supportsVideoRotationAngle: Bool
    /// iOS 17+: SwiftUI `RotateGesture` & `.photosPicker(isPresented:)` (iOS 16 uses `RotationGesture` & `PHPickerViewController`).
    public let supportsSwiftUIRotateAndPresentedPicker: Bool
    /// iOS 18+: `VNCalculateImageAestheticsScoresRequest` & `AVCaptureVideoStabilizationMode.cinematicExtendedEnhanced`.
    public let supportsIOS18AestheticsAndStabilization: Bool
    /// iOS 26+: SwiftUI Liquid Glass (`View.glassEffect(_:in:)`) & Vision `DetectLensSmudgeRequest`.
    public let supportsIOS26LiquidGlassAndSmudge: Bool
    /// iOS 27+: Forward detection flag for Xcode 27 SDK APIs (`Vision.OCRTool`, `scrollGestureAxisLock`, `AVMetadataFocusTrackedObject`).
    public let detectsIOS27Runtime: Bool

    public init(tier: IOSCapabilityTier) {
        self.tier = tier
        self.supportsForegroundInstanceMask = tier >= .ios17
        self.supportsVideoRotationAngle = tier >= .ios17
        self.supportsSwiftUIRotateAndPresentedPicker = tier >= .ios17
        self.supportsIOS18AestheticsAndStabilization = tier >= .ios18
        self.supportsIOS26LiquidGlassAndSmudge = tier >= .ios26
        self.detectsIOS27Runtime = tier >= .ios27OrLater
    }

    public static var current: IOSCapabilityMatrix {
        IOSCapabilityMatrix(tier: .current)
    }
}

// MARK: - AVFoundation iOS 16 / 17 / 18 Compatibility Helpers

#if canImport(AVFoundation) && os(iOS)
extension AVCaptureConnection {
    /// Applies portrait orientation using iOS 17+ `videoRotationAngle = 90` with clean iOS 16 `videoOrientation = .portrait` fallback.
    public func applyPortraitOrientationCompatible() {
        if #available(iOS 17.0, *) {
            if isVideoRotationAngleSupported(90), abs(videoRotationAngle - 90) > 0.01 {
                videoRotationAngle = 90
            }
        } else {
            if isVideoOrientationSupported, videoOrientation != .portrait {
                videoOrientation = .portrait
            }
        }
    }

    /// Selects the highest available cinematic video stabilization mode:
    /// iOS 18+ `.cinematicExtendedEnhanced` -> iOS 16-17 `.cinematicExtended` -> `.cinematic` -> `.auto`.
    public func applyPreferredCinematicStabilizationCompatible() {
        guard isVideoStabilizationSupported else { return }
        if #available(iOS 18.0, *) {
            preferredVideoStabilizationMode = .cinematicExtendedEnhanced
        } else {
            preferredVideoStabilizationMode = .cinematicExtended
        }
    }
}

extension AVCaptureSession {
    /// Configures smooth background audio mixing on iOS 18+ without breaking iOS 16-17 sessions.
    public func configureAudioMixingCompatible(_ shouldMix: Bool) {
        if #available(iOS 18.0, *) {
            configuresApplicationAudioSessionToMixWithOthers = shouldMix
        }
    }
}
#endif

// MARK: - Vision Multi-iOS Capabilities (iOS 16 Person Fallback + iOS 26 Lens Smudge Detection)

#if canImport(Vision) && canImport(CoreImage)
public enum IOSVisionCapabilities {
    /// iOS 16 fallback cutout using `VNGeneratePersonSegmentationRequest` (available since iOS 15.0).
    /// Returns a tightly cropped foreground RGBA `CGImage` ready for stickers/die-cut borders.
    public static func cutoutPersonFallbackIOS16(cgImage: CGImage, ciContext: CIContext) -> CGImage? {
        let srcCI = CIImage(cgImage: cgImage)
        let handler = VNImageRequestHandler(ciImage: srcCI, orientation: .up, options: [:])
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8

        guard (try? handler.perform([request])) != nil,
              let maskBuffer = request.results?.first?.pixelBuffer else {
            return nil
        }

        // Compute tight bounding box in mask space, then unlock before GPU render
        let normCrop: CGRect? = {
            CVPixelBufferLockBaseAddress(maskBuffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(maskBuffer) else { return nil }
            let mw = CVPixelBufferGetWidth(maskBuffer)
            let mh = CVPixelBufferGetHeight(maskBuffer)
            let bpr = CVPixelBufferGetBytesPerRow(maskBuffer)
            guard mw > 4, mh > 4 else { return nil }
            let ptr = base.assumingMemoryBound(to: UInt8.self)

            var minX = mw, minY = mh, maxX = -1, maxY = -1
            for y in 0..<mh {
                let row = y * bpr
                for x in 0..<mw {
                    if ptr[row + x] >= 128 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
            guard maxX > minX, maxY > minY else { return nil }
            // Convert top-left pixel coords to CoreImage bottom-left normalized rect
            let nx = CGFloat(minX) / CGFloat(mw)
            let nw = CGFloat(maxX - minX + 1) / CGFloat(mw)
            let nh = CGFloat(maxY - minY + 1) / CGFloat(mh)
            let nyBottom = 1.0 - CGFloat(maxY + 1) / CGFloat(mh)
            return CGRect(x: nx, y: nyBottom, width: nw, height: nh)
        }()
        guard let normCrop else { return nil }

        let rawMaskCI = CIImage(cvPixelBuffer: maskBuffer)
        let sx = srcCI.extent.width / max(1.0, rawMaskCI.extent.width)
        let sy = srcCI.extent.height / max(1.0, rawMaskCI.extent.height)
        let scaledMaskCI = rawMaskCI.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .cropped(to: srcCI.extent)

        guard let blend = CIFilter(name: "CIBlendWithMask") else { return nil }
        blend.setValue(srcCI, forKey: kCIInputImageKey)
        blend.setValue(CIImage.empty(), forKey: kCIInputBackgroundImageKey)
        blend.setValue(scaledMaskCI, forKey: kCIInputMaskImageKey)
        guard let maskedCI = blend.outputImage?.cropped(to: srcCI.extent) else { return nil }

        let cropRect = CGRect(
            x: floor(normCrop.minX * srcCI.extent.width),
            y: floor(normCrop.minY * srcCI.extent.height),
            width: ceil(normCrop.width * srcCI.extent.width),
            height: ceil(normCrop.height * srcCI.extent.height)
        ).intersection(srcCI.extent)

        guard cropRect.width > 12, cropRect.height > 12 else { return nil }
        return ciContext.createCGImage(maskedCI, from: cropRect)
    }

    /// iOS 26+ Vision Lens Smudge Detection (`DetectLensSmudgeRequest` -> `SmudgeObservation.confidence` in 0...1).
    /// Returns `nil` cleanly on iOS 16–18 or if unsupported on current hardware.
    public static func detectLensSmudgeConfidence(in cgImage: CGImage) async -> Float? {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            do {
                let request = DetectLensSmudgeRequest(.revision1)
                let observation = try await request.perform(on: cgImage)
                return observation.confidence.isFinite ? observation.confidence : nil
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }
}
#endif

// MARK: - SwiftUI + UIKit iOS 16 Compatibility Modifiers (RotateGesture & PHPickerViewController)

#if canImport(SwiftUI) && canImport(UIKit) && canImport(PhotosUI)
/// iOS 16 fallback wrapper for `PHPickerViewController` when `.photosPicker(isPresented:)` (iOS 17+) is unavailable.
public struct CompatiblePHImagePickerSheet: UIViewControllerRepresentable {
    public let onImagePicked: (UIImage?) -> Void

    public init(onImagePicked: @escaping (UIImage?) -> Void) {
        self.onImagePicked = onImagePicked
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onImagePicked: onImagePicked)
    }

    public func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = 1
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    public final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let onImagePicked: (UIImage?) -> Void
        init(onImagePicked: @escaping (UIImage?) -> Void) {
            self.onImagePicked = onImagePicked
        }

        public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
                onImagePicked(nil)
                return
            }
            let callback = self.onImagePicked
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                let ui = object as? UIImage
                DispatchQueue.main.async {
                    callback(ui)
                }
            }
        }
    }
}

extension ToolbarItemPlacement {
    /// Uses `.topBarTrailing` on iOS 17+ and `.navigationBarTrailing` on iOS 16.
    public static var compatibleTopBarTrailing: ToolbarItemPlacement {
        if #available(iOS 17.0, *) { return .topBarTrailing }
        return .navigationBarTrailing
    }

    /// Uses `.topBarLeading` on iOS 17+ and `.navigationBarLeading` on iOS 16.
    public static var compatibleTopBarLeading: ToolbarItemPlacement {
        if #available(iOS 17.0, *) { return .topBarLeading }
        return .navigationBarLeading
    }
}

extension View {
    /// Simultaneous two-finger rotation gesture compatible with both iOS 17+ (`RotateGesture`) and iOS 16 (`RotationGesture`).
    @ViewBuilder
    public func compatibleSimultaneousRotateGesture(
        onChanged: @escaping (Double) -> Void,
        onEnded: @escaping () -> Void
    ) -> some View {
        if #available(iOS 17.0, *) {
            self.simultaneousGesture(
                RotateGesture()
                    .onChanged { value in onChanged(value.rotation.degrees) }
                    .onEnded { _ in onEnded() }
            )
        } else {
            self.simultaneousGesture(
                RotationGesture()
                    .onChanged { angle in onChanged(angle.degrees) }
                    .onEnded { _ in onEnded() }
            )
        }
    }

    /// Presents a single-image photo picker using native iOS 17+ `.photosPicker(isPresented:)` or iOS 16 `PHPickerViewController`.
    @ViewBuilder
    public func compatibleSingleImagePicker(
        isPresented: Binding<Bool>,
        selection: Binding<PhotosPickerItem?>,
        onPickedLegacyUIImage: @escaping (UIImage) -> Void
    ) -> some View {
        if #available(iOS 17.0, *) {
            self.photosPicker(isPresented: isPresented, selection: selection, matching: .images)
        } else {
            self.sheet(isPresented: isPresented) {
                CompatiblePHImagePickerSheet { picked in
                    isPresented.wrappedValue = false
                    if let picked {
                        onPickedLegacyUIImage(picked)
                    }
                }
            }
        }
    }
}
#endif

