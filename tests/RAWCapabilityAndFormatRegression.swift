import Foundation

@main
enum RAWCapabilityAndFormatRegression {
    private static var failures = 0
    private static var checks = 0

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        checks += 1
        if !condition() {
            failures += 1
            fputs("FAIL [line \(line)]: \(message)\n", stderr)
        }
    }

    static func main() {
        let kFakeBayerRAW: UInt32 = 0x72676762 // 'rggb'
        let kFakeProRAW: UInt32   = 0x6C6A7067 // 'ljpg'
        let dim12MP = RAWPixelDimensions(width: 4032, height: 3024)
        let dim24MP = RAWPixelDimensions(width: 5712, height: 4284)
        let dim48MP = RAWPixelDimensions(width: 8064, height: 6048)

        // 1. iPhone XS / XS Max (A12): builtInDualCamera (Wide + 2x Tele), NO ProRAW
        do {
            // 1a. Session prep at 1x on virtual DualCamera -> MUST switch to physical Wide!
            let xsVirtual1x = RAWHardwareSnapshot(
                isFrontCamera: false, isDualCameraActive: false, isVideoMode: false,
                isActiveCameraVirtualMultiCam: true,
                isAppleProRAWSupportedOnVirtual: false, isAppleProRAWSupportedOnCurrentOutput: false,
                isAppleProRAWEnabled: false,
                availableProRAWFormats: [], availableBayerRAWFormats: [],
                hasVirtualMultiCam: true, hasPhysicalWide: true, hasPhysicalTelephoto: true,
                hasPhysicalUltraWide: false, physicalUltraWideSupportsBayerRAW: false,
                requestedDisplayZoom: 1.0, telephotoOpticalDisplayZoom: 2.0,
                supportedMaxDimensions: [dim12MP], photoOutputMaxDimensions: dim12MP,
                wantsHighResolution: false, availablePhotoCodecsContainHEVC: true, availableProcessedFileTypesContainHEIC: true
            )
            let prep1x = RAWCaptureCapabilityEngine.resolveSessionPreparation(snapshot: xsVirtual1x, wantsDNG: true)
            expect(prep1x.tier == .bayerRAWPhysical, "XS 1x should resolve to bayerRAWPhysical")
            expect(prep1x.requiresLensSwitch, "XS 1x virtual must switch to physical lens")
            expect(prep1x.targetLens == .physicalWide, "XS 1x should bind physicalWide")
            expect(!prep1x.shouldEnableAppleProRAW, "XS must never enable ProRAW")
            expect(prep1x.shouldDisableLivePhoto, "XS Bayer RAW must disable Live Photo")

            // 1b. Session prep at 2x on XS -> MUST switch to physical Telephoto!
            let xsVirtual2x = RAWHardwareSnapshot(
                isFrontCamera: false, isDualCameraActive: false, isVideoMode: false,
                isActiveCameraVirtualMultiCam: true,
                isAppleProRAWSupportedOnVirtual: false, isAppleProRAWSupportedOnCurrentOutput: false,
                isAppleProRAWEnabled: false,
                availableProRAWFormats: [], availableBayerRAWFormats: [],
                hasVirtualMultiCam: true, hasPhysicalWide: true, hasPhysicalTelephoto: true,
                hasPhysicalUltraWide: false, physicalUltraWideSupportsBayerRAW: false,
                requestedDisplayZoom: 2.0, telephotoOpticalDisplayZoom: 2.0,
                supportedMaxDimensions: [dim12MP], photoOutputMaxDimensions: dim12MP,
                wantsHighResolution: false, availablePhotoCodecsContainHEVC: true, availableProcessedFileTypesContainHEIC: true
            )
            let prep2x = RAWCaptureCapabilityEngine.resolveSessionPreparation(snapshot: xsVirtual2x, wantsDNG: true)
            expect(prep2x.targetLens == .physicalTelephoto, "XS 2x should bind physicalTelephoto for Bayer RAW")

            // 1c. Shutter after switching to physical Wide -> captures 12MP Bayer RAW with HEIC companion
            let xsPhysicalWide = RAWHardwareSnapshot(
                isFrontCamera: false, isDualCameraActive: false, isVideoMode: false,
                isActiveCameraVirtualMultiCam: false,
                isAppleProRAWSupportedOnVirtual: false, isAppleProRAWSupportedOnCurrentOutput: false,
                isAppleProRAWEnabled: false,
                availableProRAWFormats: [], availableBayerRAWFormats: [kFakeBayerRAW],
                hasVirtualMultiCam: true, hasPhysicalWide: true, hasPhysicalTelephoto: true,
                hasPhysicalUltraWide: false, physicalUltraWideSupportsBayerRAW: false,
                requestedDisplayZoom: 1.0, telephotoOpticalDisplayZoom: 2.0,
                supportedMaxDimensions: [dim12MP], photoOutputMaxDimensions: dim12MP,
                wantsHighResolution: false, availablePhotoCodecsContainHEVC: true, availableProcessedFileTypesContainHEIC: true
            )
            let capXS = RAWCaptureCapabilityEngine.resolveShutterCapturePlan(snapshot: xsPhysicalWide, wantsDNG: true)
            expect(capXS.willCaptureDNG && !capXS.isProRAWFormat, "XS physical Wide must capture Bayer DNG")
            expect(capXS.selectedRawPixelFormat == kFakeBayerRAW, "XS must select Bayer pixel format")
            expect(capXS.resolvedPhotoDimensions == dim12MP, "XS Bayer DNG must use 12MP")
            expect(capXS.companionUsesHEIF, "XS DNG companion should prefer HEIF/HEIC")

            // 1d. Toggling back to HEIF on XS -> MUST restore virtual multi-cam!
            let prepExit = RAWCaptureCapabilityEngine.resolveSessionPreparation(snapshot: xsPhysicalWide, wantsDNG: false)
            expect(prepExit.requiresLensSwitch && prepExit.targetLens == .virtualMultiCam, "Exiting DNG on XS must restore virtualMultiCam")
        }

        // 2. iPhone XR / SE 2 / SE 3: Single physical Wide rear camera
        do {
            let xrWide = RAWHardwareSnapshot(
                isFrontCamera: false, isDualCameraActive: false, isVideoMode: false,
                isActiveCameraVirtualMultiCam: false,
                isAppleProRAWSupportedOnVirtual: false, isAppleProRAWSupportedOnCurrentOutput: false,
                isAppleProRAWEnabled: false,
                availableProRAWFormats: [], availableBayerRAWFormats: [kFakeBayerRAW],
                hasVirtualMultiCam: false, hasPhysicalWide: true, hasPhysicalTelephoto: false,
                hasPhysicalUltraWide: false, physicalUltraWideSupportsBayerRAW: false,
                requestedDisplayZoom: 1.0, telephotoOpticalDisplayZoom: nil,
                supportedMaxDimensions: [dim12MP], photoOutputMaxDimensions: dim12MP,
                wantsHighResolution: false, availablePhotoCodecsContainHEVC: true, availableProcessedFileTypesContainHEIC: true
            )
            let prepXR = RAWCaptureCapabilityEngine.resolveSessionPreparation(snapshot: xrWide, wantsDNG: true)
            expect(prepXR.tier == .bayerRAWPhysical && !prepXR.requiresLensSwitch, "XR/SE should use active Wide directly without lens switch")
            let capXR = RAWCaptureCapabilityEngine.resolveShutterCapturePlan(snapshot: xrWide, wantsDNG: true)
            expect(capXR.willCaptureDNG && capXR.resolvedPhotoDimensions == dim12MP, "XR/SE should capture 12MP Bayer DNG")
        }

        // 3. iPhone 11 / 12 / 11 Pro at 0.5x (Ultra-Wide does NOT support Bayer RAW)
        do {
            let ip11AtUW = RAWHardwareSnapshot(
                isFrontCamera: false, isDualCameraActive: false, isVideoMode: false,
                isActiveCameraVirtualMultiCam: true,
                isAppleProRAWSupportedOnVirtual: false, isAppleProRAWSupportedOnCurrentOutput: false,
                isAppleProRAWEnabled: false,
                availableProRAWFormats: [], availableBayerRAWFormats: [],
                hasVirtualMultiCam: true, hasPhysicalWide: true, hasPhysicalTelephoto: false,
                hasPhysicalUltraWide: true, physicalUltraWideSupportsBayerRAW: false,
                requestedDisplayZoom: 0.5, telephotoOpticalDisplayZoom: nil,
                supportedMaxDimensions: [dim12MP], photoOutputMaxDimensions: dim12MP,
                wantsHighResolution: false, availablePhotoCodecsContainHEVC: true, availableProcessedFileTypesContainHEIC: true
            )
            let prepUW = RAWCaptureCapabilityEngine.resolveSessionPreparation(snapshot: ip11AtUW, wantsDNG: true)
            expect(prepUW.targetLens == .physicalWide, "iPhone 11/12 non-RAW UW must route to physicalWide")
            expect(prepUW.statusNotice?.contains("0.5x") == true, "iPhone 11/12 non-RAW UW must explain 0.5x -> 1x switch")
        }

        // 4. iPhone 15 / 16 / 17 / 18 non-Pro (48MP Wide sensor, NO ProRAW) — CRITICAL 48MP BAYER CRASH GUARD!
        do {
            let ip16NonProWide = RAWHardwareSnapshot(
                isFrontCamera: false, isDualCameraActive: false, isVideoMode: false,
                isActiveCameraVirtualMultiCam: false,
                isAppleProRAWSupportedOnVirtual: false, isAppleProRAWSupportedOnCurrentOutput: false,
                isAppleProRAWEnabled: false,
                availableProRAWFormats: [], availableBayerRAWFormats: [kFakeBayerRAW],
                hasVirtualMultiCam: true, hasPhysicalWide: true, hasPhysicalTelephoto: false,
                hasPhysicalUltraWide: true, physicalUltraWideSupportsBayerRAW: true,
                requestedDisplayZoom: 1.0, telephotoOpticalDisplayZoom: nil,
                supportedMaxDimensions: [dim12MP, dim24MP, dim48MP], photoOutputMaxDimensions: dim48MP,
                wantsHighResolution: true,
                availablePhotoCodecsContainHEVC: true, availableProcessedFileTypesContainHEIC: true
            )
            let capBayer48 = RAWCaptureCapabilityEngine.resolveShutterCapturePlan(snapshot: ip16NonProWide, wantsDNG: true)
            expect(capBayer48.willCaptureDNG && !capBayer48.isProRAWFormat, "15-18 non-Pro must capture Bayer RAW")
            expect(capBayer48.resolvedPhotoDimensions == dim12MP, "CRITICAL: Bayer RAW on 48MP non-Pro MUST clamp to 12MP to avoid NSInvalidArgumentException")
            expect(capBayer48.resolvedPhotoDimensions.pixelCount <= RAWCaptureCapabilityEngine.maxBayerRAWPixelCount, "Bayer pixel count must never exceed 13M")

            // Whereas HEIF HiRes on the exact same 15-18 non-Pro sensor MUST unlock 48MP!
            let capHEIF48 = RAWCaptureCapabilityEngine.resolveShutterCapturePlan(snapshot: ip16NonProWide, wantsDNG: false)
            expect(!capHEIF48.willCaptureDNG && capHEIF48.usesHEVCCodec, "Standard capture on 15-18 non-Pro must use HEIF/HEVC")
            expect(capHEIF48.resolvedPhotoDimensions == dim48MP, "HEIF HiRes on 15-18 non-Pro must unlock 48MP")
        }

        // 5. iPhone 12 Pro / 13 Pro (12MP Apple ProRAW on virtual TripleCamera)
        do {
            let ip13Pro = RAWHardwareSnapshot(
                isFrontCamera: false, isDualCameraActive: false, isVideoMode: false,
                isActiveCameraVirtualMultiCam: true,
                isAppleProRAWSupportedOnVirtual: true, isAppleProRAWSupportedOnCurrentOutput: true,
                isAppleProRAWEnabled: true,
                availableProRAWFormats: [kFakeProRAW], availableBayerRAWFormats: [],
                hasVirtualMultiCam: true, hasPhysicalWide: true, hasPhysicalTelephoto: true,
                hasPhysicalUltraWide: true, physicalUltraWideSupportsBayerRAW: true,
                requestedDisplayZoom: 3.0, telephotoOpticalDisplayZoom: 3.0,
                supportedMaxDimensions: [dim12MP], photoOutputMaxDimensions: dim12MP,
                wantsHighResolution: true, availablePhotoCodecsContainHEVC: true, availableProcessedFileTypesContainHEIC: true
            )
            let prep13P = RAWCaptureCapabilityEngine.resolveSessionPreparation(snapshot: ip13Pro, wantsDNG: true)
            expect(prep13P.tier == .appleProRAW && prep13P.shouldEnableAppleProRAW && !prep13P.requiresLensSwitch, "12/13 Pro must keep virtual TripleCamera with ProRAW")
            let cap13P = RAWCaptureCapabilityEngine.resolveShutterCapturePlan(snapshot: ip13Pro, wantsDNG: true)
            expect(cap13P.willCaptureDNG && cap13P.isProRAWFormat && cap13P.resolvedPhotoDimensions == dim12MP, "12/13 Pro must shoot 12MP ProRAW")
        }

        // 6. iPhone 14 Pro / 15 Pro / 16 Pro / 17 Pro / 18 Pro Max (48MP Apple ProRAW on virtual TripleCamera)
        do {
            let ip18PMHiRes = RAWHardwareSnapshot(
                isFrontCamera: false, isDualCameraActive: false, isVideoMode: false,
                isActiveCameraVirtualMultiCam: true,
                isAppleProRAWSupportedOnVirtual: true, isAppleProRAWSupportedOnCurrentOutput: true,
                isAppleProRAWEnabled: true,
                availableProRAWFormats: [kFakeProRAW], availableBayerRAWFormats: [],
                hasVirtualMultiCam: true, hasPhysicalWide: true, hasPhysicalTelephoto: true,
                hasPhysicalUltraWide: true, physicalUltraWideSupportsBayerRAW: true,
                requestedDisplayZoom: 1.0, telephotoOpticalDisplayZoom: 5.0,
                supportedMaxDimensions: [dim12MP, dim24MP, dim48MP], photoOutputMaxDimensions: dim48MP,
                wantsHighResolution: true, availablePhotoCodecsContainHEVC: true, availableProcessedFileTypesContainHEIC: true
            )
            let cap48Pro = RAWCaptureCapabilityEngine.resolveShutterCapturePlan(snapshot: ip18PMHiRes, wantsDNG: true)
            expect(cap48Pro.tier == .appleProRAW && cap48Pro.willCaptureDNG && cap48Pro.isProRAWFormat, "14P-18PM must capture Apple ProRAW")
            expect(cap48Pro.resolvedPhotoDimensions == dim48MP, "14P-18PM HiRes ProRAW must unlock 48MP (8064x6048)")
            expect(cap48Pro.companionUsesHEIF, "14P-18PM ProRAW companion must use HEIF")

            let ip18PM12 = RAWHardwareSnapshot(
                isFrontCamera: false, isDualCameraActive: false, isVideoMode: false,
                isActiveCameraVirtualMultiCam: true,
                isAppleProRAWSupportedOnVirtual: true, isAppleProRAWSupportedOnCurrentOutput: true,
                isAppleProRAWEnabled: true,
                availableProRAWFormats: [kFakeProRAW], availableBayerRAWFormats: [],
                hasVirtualMultiCam: true, hasPhysicalWide: true, hasPhysicalTelephoto: true,
                hasPhysicalUltraWide: true, physicalUltraWideSupportsBayerRAW: true,
                requestedDisplayZoom: 1.0, telephotoOpticalDisplayZoom: 5.0,
                supportedMaxDimensions: [dim12MP, dim24MP, dim48MP], photoOutputMaxDimensions: dim48MP,
                wantsHighResolution: false, availablePhotoCodecsContainHEVC: true, availableProcessedFileTypesContainHEIC: true
            )
            let cap12Pro = RAWCaptureCapabilityEngine.resolveShutterCapturePlan(snapshot: ip18PM12, wantsDNG: true)
            expect(cap12Pro.resolvedPhotoDimensions == dim12MP, "14P-18PM standard ProRAW (HiRes OFF) must stay 12MP")
        }

        // 7. Unsupported Hardware / Modes (Front TrueDepth, Dual Cam, Dead-End Sensor) -> Graceful HEIF Fallback (NEVER crash!)
        do {
            let frontCam = RAWHardwareSnapshot(
                isFrontCamera: true, isDualCameraActive: false, isVideoMode: false,
                isActiveCameraVirtualMultiCam: false,
                isAppleProRAWSupportedOnVirtual: false, isAppleProRAWSupportedOnCurrentOutput: false,
                isAppleProRAWEnabled: false,
                availableProRAWFormats: [], availableBayerRAWFormats: [],
                hasVirtualMultiCam: false, hasPhysicalWide: false, hasPhysicalTelephoto: false,
                hasPhysicalUltraWide: false, physicalUltraWideSupportsBayerRAW: false,
                requestedDisplayZoom: 1.0, telephotoOpticalDisplayZoom: nil,
                supportedMaxDimensions: [dim12MP], photoOutputMaxDimensions: dim12MP,
                wantsHighResolution: false, availablePhotoCodecsContainHEVC: true, availableProcessedFileTypesContainHEIC: true
            )
            let prepFront = RAWCaptureCapabilityEngine.resolveSessionPreparation(snapshot: frontCam, wantsDNG: true)
            expect(prepFront.tier == .unsupportedFallbackHEIF && !prepFront.requiresLensSwitch, "Front cam must report unsupportedFallbackHEIF")
            let capFront = RAWCaptureCapabilityEngine.resolveShutterCapturePlan(snapshot: frontCam, wantsDNG: true)
            expect(!capFront.willCaptureDNG && capFront.didFallbackFromRAWToHEIF && capFront.usesHEVCCodec, "Front cam RAW shutter must gracefully fall back to HEIF")
            expect(capFront.fallbackNotice?.contains("Camera trước") == true, "Front cam fallback must explain why HEIF was captured")

            let dualCam = RAWHardwareSnapshot(
                isFrontCamera: false, isDualCameraActive: true, isVideoMode: false,
                isActiveCameraVirtualMultiCam: false,
                isAppleProRAWSupportedOnVirtual: false, isAppleProRAWSupportedOnCurrentOutput: false,
                isAppleProRAWEnabled: false,
                availableProRAWFormats: [], availableBayerRAWFormats: [],
                hasVirtualMultiCam: true, hasPhysicalWide: true, hasPhysicalTelephoto: true,
                hasPhysicalUltraWide: true, physicalUltraWideSupportsBayerRAW: false,
                requestedDisplayZoom: 1.0, telephotoOpticalDisplayZoom: nil,
                supportedMaxDimensions: [dim12MP], photoOutputMaxDimensions: dim12MP,
                wantsHighResolution: false, availablePhotoCodecsContainHEVC: true, availableProcessedFileTypesContainHEIC: true
            )
            let capDual = RAWCaptureCapabilityEngine.resolveShutterCapturePlan(snapshot: dualCam, wantsDNG: true)
            expect(!capDual.willCaptureDNG && capDual.didFallbackFromRAWToHEIF && capDual.fallbackNotice?.contains("Dual Cam") == true, "Dual Cam RAW must gracefully fall back to HEIF")

            let zeroRawRear = RAWHardwareSnapshot(
                isFrontCamera: false, isDualCameraActive: false, isVideoMode: false,
                isActiveCameraVirtualMultiCam: false,
                isAppleProRAWSupportedOnVirtual: false, isAppleProRAWSupportedOnCurrentOutput: false,
                isAppleProRAWEnabled: false,
                availableProRAWFormats: [], availableBayerRAWFormats: [],
                hasVirtualMultiCam: false, hasPhysicalWide: true, hasPhysicalTelephoto: false,
                hasPhysicalUltraWide: false, physicalUltraWideSupportsBayerRAW: false,
                requestedDisplayZoom: 1.0, telephotoOpticalDisplayZoom: nil,
                supportedMaxDimensions: [dim12MP], photoOutputMaxDimensions: dim12MP,
                wantsHighResolution: false, availablePhotoCodecsContainHEVC: true, availableProcessedFileTypesContainHEIC: true
            )
            let capZero = RAWCaptureCapabilityEngine.resolveShutterCapturePlan(snapshot: zeroRawRear, wantsDNG: true)
            expect(!capZero.willCaptureDNG && capZero.didFallbackFromRAWToHEIF && capZero.usesHEVCCodec, "Zero-RAW rear lens must fall back cleanly to HEIF")
        }

        // 8. Companion container magic-byte UTI detection (HEIC vs JPEG)
        do {
            let fakeHEIC = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63])
            let heicInfo = RAWCaptureCapabilityEngine.detectCompanionImageType(data: fakeHEIC)
            expect(heicInfo.utTypeIdentifier == "public.heic" && heicInfo.fileExtension == "heic", "HEIC ftyp header must detect public.heic")

            let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0x10])
            let jpegInfo = RAWCaptureCapabilityEngine.detectCompanionImageType(data: fakeJPEG)
            expect(jpegInfo.utTypeIdentifier == "public.jpeg" && jpegInfo.fileExtension == "jpg", "JPEG SOI header must detect public.jpeg")
        }

        // 9. Source-level invariants: AI Zoom GPU optimization + crisp ending + HEIF default
        do {
            let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            let shader = try String(contentsOf: root.appendingPathComponent("AISmartFramingCamera/Services/PuraAIZoomShader.metal"), encoding: .utf8)
            expect(!shader.contains("sin(dot("), "PuraAIZoomShader must not use slow sin(dot()) hash")
            expect(shader.contains("for (int dy = 0; dy <= 1; ++dy)"), "PuraAIZoomShader must use 2x2 cell search")
            expect(shader.contains("retractT"), "PuraAIZoomShader must implement crisp arrival beam retraction")
            let waveCalls = shader.components(separatedBy: "puraEval3DWave(").count - 1
            expect(waveCalls == 2, "PuraAIZoomShader must define puraEval3DWave once and call it exactly once per pixel (found \(waveCalls - 1) calls)")

            let framingModels = try String(contentsOf: root.appendingPathComponent("AISmartFramingCamera/Models/FramingModels.swift"), encoding: .utf8)
            expect(framingModels.contains("[.heif, .dng]"), "PhotoSaveFormat.allCases must exclude .jpeg and offer only [.heif, .dng]")
            expect(framingModels.contains("saveFormat: PhotoSaveFormat = .heif"), "CapturedPhotoItem default format must be .heif")
        } catch {
            failures += 1
            fputs("FAIL: Unexpected error reading source files: \(error)\n", stderr)
        }

        if failures > 0 {
            fputs("RAWCapabilityAndFormatRegression: \(failures) / \(checks) checks FAILED\n", stderr)
            exit(1)
        }
        print("PASS: RAWCapabilityAndFormatRegression (\(checks)/\(checks) checks across iPhone XS -> iPhone 18 Pro Max + HEIF default + AI Zoom shader invariants)")
    }
}
