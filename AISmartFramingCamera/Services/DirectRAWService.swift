//
//  DirectRAWService.swift
//  AISmartFramingCamera
//
//  End-to-End Orchestrator for Direct RAW Multi-Frame Bayer Computational Photography.
//  Coordinates:
//    1. `CameraService.captureDirectBayerRAWBurst` (pure Bayer RAW chained bracket on sessionQueue)
//    2. `DirectRAWMetalEngine.processBurst` (8-stage GPU DFT Wiener + Demosaic + LTM + LMC Libpatcher)
//    3. Guaranteed temp-directory cleanup (`defer`) + cancellation safety + zero idle RAM!
//

import Foundation
import CoreGraphics
import Combine

public struct DirectRAWLastShotDiagnostics: Sendable, Equatable {
    public let timestamp: Date
    public let configName: String
    public let lensName: String
    public let pixelFormatFourCC: String
    public let bayerPhase: String
    public let outputWidth: Int
    public let outputHeight: Int
    public let mergedFrames: Int
    public let totalFrames: Int
    public let iso: Float
    public let exposureSeconds: Double
    public let solvedCCT: Float
    public let elapsedMs: Double
    public let hasExifCameraInfo: Bool
    public let engine: DirectRAWEngineDiagnostics

    public var formattedShutter: String {
        guard exposureSeconds > 0 else { return "—" }
        if exposureSeconds >= 0.5 {
            return String(format: "%.1fs", exposureSeconds)
        }
        let denom = max(1, Int((1.0 / exposureSeconds).rounded()))
        return "1/\(denom)s"
    }

    public var formattedReport: String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let timeStr = df.string(from: timestamp)
        return """
        Direct RAW · \(timeStr) · \(configName)
        Ống kính: \(lensName) · \(pixelFormatFourCC) (\(bayerPhase)) · \(outputWidth)×\(outputHeight)
        Phơi sáng: ISO \(Int(iso.rounded())) · \(formattedShutter) · \(mergedFrames)/\(totalFrames) khung · \(Int(solvedCCT.rounded()))K · \(Int(elapsedMs.rounded()))ms
        Raw ADU: min=\(engine.rawMin) p50=\(engine.rawP50) p98=\(engine.rawP98) max=\(engine.rawMax)
        Hiệu chuẩn: shift=>>\(engine.appliedRightShift) · BL=\(String(format: "%.0f", engine.dngBlackLevelMean)) · WL=\(String(format: "%.0f", engine.dngWhiteLevel))→\(String(format: "%.0f", engine.effectiveWhiteLevel)) · BaseEV=\(String(format: "%+.2f", engine.dngBaselineExposureEV))
        Linear/Gain: p50=\(String(format: "%.3f", engine.linearP50)) p98=\(String(format: "%.3f", engine.linearP98)) · gain=\(String(format: "%.2f", engine.rawColorScienceGain))→\(String(format: "%.2f", engine.governedExposureGain))
        Đầu ra BGRA: min=\(String(format: "%.2f", engine.outputLumaMin)) mean=\(String(format: "%.2f", engine.outputLumaMean)) max=\(String(format: "%.2f", engine.outputLumaMax)) · whiteClip=\(String(format: "%.1f%%", engine.outputWhiteClipRatio * 100)) · EXIF=\(hasExifCameraInfo ? "OK" : "fallback")
        """
    }
}

@MainActor
public final class DirectRAWDiagnosticsStore: ObservableObject {
    public static let shared = DirectRAWDiagnosticsStore()
    @Published public private(set) var lastShot: DirectRAWLastShotDiagnostics?

    private init() {}

    public func record(_ snapshot: DirectRAWLastShotDiagnostics) {
        self.lastShot = snapshot
    }
}

public struct DirectRAWCaptureOutcome: @unchecked Sendable {
    public let image: CGImage
    public let sanitizedMetadata: [String: Any]
    public let mergedLinearDNGData: Data?
    public let iso: Float
    public let exposureSeconds: Double
    public let mergedFrameCount: Int
    public let totalCapturedFrames: Int
    public let bayerPhase: BayerCFAPhase
    public let solvedCCT: Float
    public let elapsedMs: Double
    public let configName: String
    public let diagnostics: DirectRAWLastShotDiagnostics
}

public final class DirectRAWService: @unchecked Sendable {
    public static let shared = DirectRAWService()

    private let processingQueue = DispatchQueue(label: "com.alignai.directraw.processing", qos: .userInitiated)
    private let stateLock = NSLock()
    private var activeGeneration: UInt64 = 0
    private var activeCameraService: CameraService?

    private init() {}

    public func cancelCurrentCapture() {
        stateLock.lock()
        activeGeneration &+= 1
        let cam = activeCameraService
        activeCameraService = nil
        stateLock.unlock()
        cam?.cancelDirectBayerRAWBurst()
    }

    public func captureAndProcess(
        cameraService: CameraService,
        config: DirectRAWConfig,
        lutFileURL: URL?,
        progress: @escaping @Sendable (Float, String) -> Void,
        completion: @escaping @Sendable (Result<DirectRAWCaptureOutcome, Error>) -> Void
    ) {
        stateLock.lock()
        activeGeneration &+= 1
        let gen = activeGeneration
        activeCameraService = cameraService
        stateLock.unlock()

        let isCancelled: @Sendable () -> Bool = { [weak self] in
            guard let self else { return true }
            self.stateLock.lock()
            defer { self.stateLock.unlock() }
            return self.activeGeneration != gen
        }

        cameraService.captureDirectBayerRAWBurst(
            config: config,
            progress: { pct, msg in
                if !isCancelled() {
                    progress(pct, msg)
                }
            },
            completion: { [weak self] burstResult in
                guard let self else { return }
                switch burstResult {
                case .failure(let error):
                    self.clearActiveCameraIfMatching(gen: gen)
                    completion(.failure(error))

                case .success(let burstOutput):
                    self.processingQueue.async {
                        autoreleasepool {
                            // Guaranteed cleanup of ALL temporary raw frame files even on error or cancel!
                            defer {
                                try? FileManager.default.removeItem(at: burstOutput.burstDirectoryURL)
                                self.clearActiveCameraIfMatching(gen: gen)
                            }

                            if isCancelled() {
                                completion(.failure(DirectRAWBurstError.cancelled))
                                return
                            }

                            let lutData: Data? = {
                                guard let url = lutFileURL, config.color.lutIntensity > 0.001 else { return nil }
                                return try? Data(contentsOf: url)
                            }()

                            do {
                                let gpuResult = try DirectRAWMetalEngine.shared.processBurst(
                                    frames: burstOutput.frames,
                                    dngMetadata: burstOutput.dngMetadata,
                                    gainMapRGBA32F: burstOutput.gainMapRGBA32F,
                                    config: config,
                                    lutData: lutData,
                                    isCancelled: isCancelled,
                                    progress: progress
                                )

                                let sanitizedMeta = DirectRAWMetalEngine.sanitizeOutputEXIFMetadata(
                                    burstOutput.primaryMetadata,
                                    iso: burstOutput.capturedISO,
                                    exposureSeconds: burstOutput.capturedExposureSeconds,
                                    configName: config.name,
                                    width: gpuResult.outputImage.width,
                                    height: gpuResult.outputImage.height
                                )
                                let hasRealExif = (burstOutput.primaryMetadata["{Exif}"] as? [String: Any]) != nil
                                    || (burstOutput.primaryMetadata["{TIFF}"] as? [String: Any]) != nil
                                let shotDiag = DirectRAWLastShotDiagnostics(
                                    timestamp: Date(),
                                    configName: config.name,
                                    lensName: burstOutput.deviceLensName,
                                    pixelFormatFourCC: BayerCFAPhase.fourCCString(for: burstOutput.bayerPixelFormat),
                                    bayerPhase: gpuResult.bayerPhase.label,
                                    outputWidth: gpuResult.outputImage.width,
                                    outputHeight: gpuResult.outputImage.height,
                                    mergedFrames: gpuResult.mergedFrameCount,
                                    totalFrames: burstOutput.frames.count,
                                    iso: burstOutput.capturedISO,
                                    exposureSeconds: burstOutput.capturedExposureSeconds,
                                    solvedCCT: gpuResult.solvedCCT,
                                    elapsedMs: gpuResult.elapsedMs,
                                    hasExifCameraInfo: hasRealExif,
                                    engine: gpuResult.diagnostics
                                )
                                Task { @MainActor in
                                    DirectRAWDiagnosticsStore.shared.record(shotDiag)
                                }

                                let outcome = DirectRAWCaptureOutcome(
                                    image: gpuResult.outputImage,
                                    sanitizedMetadata: sanitizedMeta,
                                    mergedLinearDNGData: gpuResult.mergedLinearDNGData,
                                    iso: burstOutput.capturedISO,
                                    exposureSeconds: burstOutput.capturedExposureSeconds,
                                    mergedFrameCount: gpuResult.mergedFrameCount,
                                    totalCapturedFrames: burstOutput.frames.count,
                                    bayerPhase: gpuResult.bayerPhase,
                                    solvedCCT: gpuResult.solvedCCT,
                                    elapsedMs: gpuResult.elapsedMs,
                                    configName: config.name,
                                    diagnostics: shotDiag
                                )
                                CameraLogger.success(
                                    String(
                                        format: "Direct RAW hoàn tất: %dx%d · %d/%d khung · %@ (>>%d) · %.0fK · meanY=%.2f · %.0fms · config=%@",
                                        outcome.image.width, outcome.image.height,
                                        outcome.mergedFrameCount, outcome.totalCapturedFrames,
                                        outcome.bayerPhase.label, gpuResult.diagnostics.appliedRightShift,
                                        outcome.solvedCCT, gpuResult.diagnostics.outputLumaMean,
                                        outcome.elapsedMs, outcome.configName
                                    ),
                                    category: .capture
                                )
                                completion(.success(outcome))
                            } catch {
                                completion(.failure(error))
                            }
                        }
                    }
                }
            }
        )
    }

    private func clearActiveCameraIfMatching(gen: UInt64) {
        stateLock.lock()
        if activeGeneration == gen {
            activeCameraService = nil
        }
        stateLock.unlock()
    }
}
