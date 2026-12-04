//
//  AIComposeV2GeometryAnalyzer.swift
//  AISmartFramingCamera
//
//  C++20 Vision Lab + Apple Vision + DepthAnythingV2 Scene Geometry & Lighting Analyzer for AI Compose 2.
//  Delegates pixel-level heavy lifting to `NativeComposeV2Vision.cpp` (CIE L*a*b*, connected PCA line
//  segments that reject leaf/fabric noise, pairwise RANSAC vanishing point, sky/ground horizon solver,
//  Arnheim visual mass, and 6-channel Summed-Area Tables for O(1) crop scoring) while preserving
//  100% backwards-compatible Swift API.
//

import Foundation
import CoreGraphics
import Vision

public enum AIComposeV2GeometryAnalyzer {
    /// Analyzes image geometry & CIE L*a*b* lighting from an upright `CGImage` plus optional 64x64
    /// `DepthAnythingV2` disparity grid, returning the unified `AIComposeV2SceneSignature`.
    public static func analyze(
        cgImage: CGImage,
        subjectRect: CGRect?,
        depthGrid: [Double]? = nil,
        depthSide: Int = 64
    ) -> AIComposeV2SceneSignature {
        let bundle = analyzeWithVisionLab(
            cgImage: cgImage,
            subjectRect: subjectRect,
            depthGrid: depthGrid,
            depthSide: depthSide
        )
        return bundle.signature
    }

    /// Extended entry point returning both the C++20 `NCV2SceneAnalysisC` and the warm
    /// `NativeComposeV2VisionLab` handle (with precomputed 6-channel SAT integral images!)
    /// so `AIComposeV2ShotArchitect` & `AIComposeV2CloudAdvisor` can score 200+ crops in < 1.5ms.
    public static func analyzeWithVisionLab(
        cgImage: CGImage,
        subjectRect: CGRect?,
        depthGrid: [Double]? = nil,
        depthSide: Int = 64
    ) -> (signature: AIComposeV2SceneSignature, nativeAnalysis: NCV2SceneAnalysisC, lab: NativeComposeV2VisionLab) {
        let lab = NativeComposeV2VisionLab()
        let horizonDeg = detectHorizonDegrees(cgImage: cgImage)

        guard let extracted = NativeComposeV2RGBExtractor.extract(from: cgImage, maxSide: 224) else {
            return (.neutral, .neutral, lab)
        }

        let native = lab.analyzeScene(
            rgb24: extracted.rgb,
            width: extracted.width,
            height: extracted.height,
            depthGrid: depthGrid,
            depthSide: depthSide,
            subjectRect: subjectRect
        )
        let signature = AIComposeV2SceneSignature.fromNative(
            native,
            horizonAngleDegrees: horizonDeg
        )
        return (signature, native, lab)
    }

    public static func detectHorizonDegrees(cgImage: CGImage) -> Double {
        let request = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil,
              let obs = request.results?.first,
              obs.confidence >= 0.45 else {
            return 0.0
        }
        let deg = Double(obs.angle) * 180.0 / .pi
        return deg.isFinite ? max(-25.0, min(25.0, deg)) : 0.0
    }
}
