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

public struct DirectRAWCaptureOutcome: @unchecked Sendable {
    public let image: CGImage
    public let mergedLinearDNGData: Data?
    public let iso: Float
    public let exposureSeconds: Double
    public let mergedFrameCount: Int
    public let totalCapturedFrames: Int
    public let bayerPhase: BayerCFAPhase
    public let solvedCCT: Float
    public let elapsedMs: Double
    public let configName: String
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

                            let outcome = DirectRAWCaptureOutcome(
                                image: gpuResult.outputImage,
                                mergedLinearDNGData: gpuResult.mergedLinearDNGData,
                                iso: burstOutput.capturedISO,
                                exposureSeconds: burstOutput.capturedExposureSeconds,
                                mergedFrameCount: gpuResult.mergedFrameCount,
                                totalCapturedFrames: burstOutput.frames.count,
                                bayerPhase: gpuResult.bayerPhase,
                                solvedCCT: gpuResult.solvedCCT,
                                elapsedMs: gpuResult.elapsedMs,
                                configName: config.name
                            )
                            CameraLogger.success(
                                String(
                                    format: "Direct RAW hoàn tất: %dx%d · %d/%d khung · %@ · %.0fK · %.0fms · config=%@",
                                    outcome.image.width, outcome.image.height,
                                    outcome.mergedFrameCount, outcome.totalCapturedFrames,
                                    outcome.bayerPhase.label, outcome.solvedCCT, outcome.elapsedMs, outcome.configName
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
