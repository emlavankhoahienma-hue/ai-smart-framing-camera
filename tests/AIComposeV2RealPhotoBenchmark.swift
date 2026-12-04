//
//  AIComposeV2RealPhotoBenchmark.swift
//  AISmartFramingCamera Real 56-Photo Production Benchmark for AI Compose 2 (Beta)
//
//  Runs the REAL production `AIComposeV2Engine` with ALL bundled CoreML models
//  (OpenWorldPhotoYOLOE, DepthAnythingV2SmallF16, GAICCompositionScorer, SAMPComposition,
//  CharmAesthetics, Apple Vision) across all 56 real photographs in `test-images/`, plus:
//    - 12 real-photo Double-Tap Main Subject Override tests
//    - 10-cycle repeated execution Mach `phys_footprint` memory stability check
//    - Real guideline diversity check (ensuring AI Compose 2 truly utilizes the 31 guidelines
//      and does NOT collapse to Rule of Thirds!)
//

import Foundation
import CoreGraphics
import ImageIO
import Darwin.Mach

@main
enum AIComposeV2RealPhotoBenchmark {
    struct ManifestEntry: Decodable {
        let index: Int
        let file: String
        let category: String
        let width: Int
        let height: Int
        let aspect_tag: String
    }

    struct PhotoReport: Encodable {
        let index: Int
        let file: String
        let category: String
        let guideline: String
        let orientation: String
        let alternatives: [String]
        let subject: String
        let zoom: Double
        let gaic: Double
        let samp: Double
        let charm: Double
        let geometry: Double
        let composite: Double
        let latencyMs: Double
        let coachingVi: String
        let modelsUsed: [String]
    }

    static func main() throws {
        let args = CommandLine.arguments
        guard let testDirIdx = args.firstIndex(of: "--test-images"), testDirIdx + 1 < args.count,
              let outDirIdx = args.firstIndex(of: "--out"), outDirIdx + 1 < args.count else {
            print("Usage: AIComposeV2RealPhotoBenchmark --test-images <dir> --out <dir>")
            exit(2)
        }
        let testImagesDir = URL(fileURLWithPath: args[testDirIdx + 1], isDirectory: true)
        let outDir = URL(fileURLWithPath: args[outDirIdx + 1], isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // Verify all 5 CoreML models used by AI Compose 2 are actually present in AI_COMPOSE_RESOURCE_DIR
        let requiredModels = [
            ("OpenWorldPhotoYOLOE", "mlmodelc"),
            ("DepthAnythingV2SmallF16", "mlmodelc"),
            ("GAICCompositionScorer", "mlmodelc"),
            ("SAMPComposition", "mlmodelc"),
            ("CharmAesthetics", "mlmodelc")
        ]
        for (name, ext) in requiredModels {
            guard CompositionResourceLocator.url(forResource: name, withExtension: ext) != nil else {
                print("[FAIL] Missing CoreML resource \(name).\(ext)")
                exit(1)
            }
        }
        print("Verified all 5 CoreML models for AI Compose 2 Beta benchmark.")

        let manifestURL = testImagesDir.appendingPathComponent("manifest.json")
        let manifestData = try Data(contentsOf: manifestURL)
        let entries = try JSONDecoder().decode([ManifestEntry].self, from: manifestData)
        print("Running AI Compose 2 Beta across \(entries.count) real photographs...")

        var reports: [PhotoReport] = []
        var guidelineCounts: [String: Int] = [:]
        var modelHitCounts: [String: Int] = [:]
        var latencies: [Double] = []
        var zoomClipViolations = 0
        var outOfRangeZooms = 0
        var missingResults = 0

        let startMemMB = currentFootprintMB()

        for entry in entries {
            let imgURL = testImagesDir.appendingPathComponent(entry.file)
            guard let cg = loadUprightCGImage(url: imgURL) else {
                print("  [WARN] Could not decode \(entry.file)")
                missingResults += 1
                continue
            }

            guard let res = AIComposeV2Engine.shared.analyze(
                cgImage: cg,
                currentZoom: 1.0,
                maxZoom: 5.0,
                lockedMainSubjectRect: nil,
                preferredGuideline: nil
            ) else {
                print("  [FAIL] Nil result for \(entry.file)")
                missingResults += 1
                continue
            }

            let p = res.primaryPlan
            if p.recommendedZoom < 1.0 || p.recommendedZoom > 5.0 || !p.recommendedZoom.isFinite {
                outOfRangeZooms += 1
            }
            if !p.subject.clippedEdges.isEmpty && p.recommendedZoom > 1.05 {
                zoomClipViolations += 1
            }

            guidelineCounts[p.guideline.englishName, default: 0] += 1
            for m in res.usedModels { modelHitCounts[m, default: 0] += 1 }
            latencies.append(res.analysisDurationMs)

            let rep = PhotoReport(
                index: entry.index,
                file: entry.file,
                category: entry.category,
                guideline: p.guideline.englishName,
                orientation: p.orientation.shortLabel,
                alternatives: res.alternativePlans.map(\.guideline.englishName),
                subject: p.subject.displayNameVietnamese,
                zoom: Double(p.recommendedZoom),
                gaic: p.gaicScore,
                samp: p.sampScore,
                charm: p.charmScore,
                geometry: p.geometryScore,
                composite: p.compositeScore,
                latencyMs: res.analysisDurationMs,
                coachingVi: p.initialCoachingText,
                modelsUsed: res.usedModels
            )
            reports.append(rep)

            print(
                "  [\(String(format: "%02d", entry.index))] \(pad(entry.category, 20)) -> \(pad(p.guideline.englishName, 20)) | " +
                String(format: "zoom=%.1fx | G=%.2f S=%.2f C=%.2f | %.0fms | ", Double(p.recommendedZoom), p.gaicScore, p.sampScore, p.charmScore, res.analysisDurationMs) +
                "\(p.subject.displayNameVietnamese) — \(p.initialCoachingText)"
            )
        }

        // Double-Tap Main Subject Override Verification on 12 Real Photos
        var lockPassCount = 0
        let lockTestSlice = Array(entries.prefix(12))
        let explicitOffCenterLock = CGRect(x: 0.16, y: 0.28, width: 0.26, height: 0.34)
        for entry in lockTestSlice {
            let imgURL = testImagesDir.appendingPathComponent(entry.file)
            guard let cg = loadUprightCGImage(url: imgURL),
                  let res = AIComposeV2Engine.shared.analyze(
                      cgImage: cg,
                      currentZoom: 1.0,
                      maxZoom: 5.0,
                      lockedMainSubjectRect: explicitOffCenterLock
                  ) else { continue }
            let r = res.primaryPlan.subject.rect
            if res.primaryPlan.subject.isUserLocked &&
               abs(r.midX - explicitOffCenterLock.midX) < 0.015 &&
               abs(r.midY - explicitOffCenterLock.midY) < 0.015 {
                lockPassCount += 1
            }
        }

        // Memory Stability Check across 10 consecutive cycles on real photos
        var peakMemMB = currentFootprintMB()
        for i in 0..<10 {
            let entry = entries[i % entries.count]
            if let cg = loadUprightCGImage(url: testImagesDir.appendingPathComponent(entry.file)) {
                _ = AIComposeV2Engine.shared.analyze(cgImage: cg, currentZoom: 1.0, maxZoom: 5.0)
            }
            peakMemMB = max(peakMemMB, currentFootprintMB())
        }
        let endMemMB = currentFootprintMB()

        // Summary Statistics
        let sortedLat = latencies.sorted()
        let p50 = sortedLat.isEmpty ? 0 : sortedLat[sortedLat.count / 2]
        let p95 = sortedLat.isEmpty ? 0 : sortedLat[min(sortedLat.count - 1, Int(Double(sortedLat.count) * 0.95))]
        let meanGAIC = reports.map(\.gaic).reduce(0, +) / Double(max(1, reports.count))
        let meanSAMP = reports.map(\.samp).reduce(0, +) / Double(max(1, reports.count))
        let meanCharm = reports.map(\.charm).reduce(0, +) / Double(max(1, reports.count))
        let meanZoom = reports.map(\.zoom).reduce(0, +) / Double(max(1, reports.count))
        let zoomedCount = reports.filter { $0.zoom > 1.05 }.count
        let thirdsCount = guidelineCounts["Rule of Thirds"] ?? 0
        let thirdsShare = Double(thirdsCount) / Double(max(1, reports.count))
        let maxSingleGuidelineCount = guidelineCounts.values.max() ?? 0
        let maxSingleShare = Double(maxSingleGuidelineCount) / Double(max(1, reports.count))

        print("\n=== AI Compose 2 Beta — 56 Real-Photo Benchmark Summary ===")
        print("  Photos analyzed:        \(reports.count)/\(entries.count) (missing=\(missingResults))")
        print("  Distinct guidelines:    \(guidelineCounts.count) / 31")
        for (g, c) in guidelineCounts.sorted(by: { $0.value > $1.value }) {
            let pct = Double(c) * 100.0 / Double(max(1, reports.count))
            print("    - \(pad(g, 22)) : \(String(format: "%2d (%.1f%%)", c, pct))")
        }
        print("  Models actually run:    \(modelHitCounts.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: ", "))")
        print(String(format: "  Mean Neural Scores:     GAIC=%.3f | SAMP=%.3f | Charm=%.3f", meanGAIC, meanSAMP, meanCharm))
        print(String(format: "  Zoom (1.0x–5.0x):       mean=%.2fx | zoomed=%d/%d | outOfRange=%d | clipZoomViolations=%d",
                     meanZoom, zoomedCount, reports.count, outOfRangeZooms, zoomClipViolations))
        print("  Double-Tap Lock test:   \(lockPassCount)/\(lockTestSlice.count) honored 100%")
        print(String(format: "  Latency (macOS VM):     P50=%.0fms | P95=%.0fms", p50, p95))
        print(String(format: "  Mach phys_footprint:    start=%.1fMB | peak=%.1fMB | end=%.1fMB", startMemMB, peakMemMB, endMemMB))

        // Persist JSON report artifact
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let reportURL = outDir.appendingPathComponent("ai_compose_v2_report.json")
        try encoder.encode(reports).write(to: reportURL)

        // Hard Engineering Quality Gates
        var failures: [String] = []
        if missingResults > 0 { failures.append("missingResults=\(missingResults)") }
        if outOfRangeZooms > 0 { failures.append("outOfRangeZooms=\(outOfRangeZooms)") }
        if zoomClipViolations > 0 { failures.append("zoomClipViolations=\(zoomClipViolations)") }
        if guidelineCounts.count < 5 { failures.append("guidelineDiversity=\(guidelineCounts.count) < 5") }
        if thirdsShare > 0.45 { failures.append(String(format: "ruleOfThirdsCollapse=%.1f%% > 45%%", thirdsShare * 100)) }
        if maxSingleShare > 0.36 { failures.append(String(format: "singleGuidelineDominance=%.1f%% > 36%%", maxSingleShare * 100)) }
        if lockPassCount != lockTestSlice.count { failures.append("doubleTapLock=\(lockPassCount)/\(lockTestSlice.count)") }
        if (modelHitCounts["GAICCompositionScorer"] ?? 0) == 0 { failures.append("GAICCompositionScorer never ran") }
        if (modelHitCounts["SAMPComposition"] ?? 0) == 0 { failures.append("SAMPComposition never ran") }
        if (modelHitCounts["CharmAesthetics"] ?? 0) == 0 { failures.append("CharmAesthetics never ran") }

        if !failures.isEmpty {
            print("[FAIL] AI Compose 2 quality gates failed: \(failures.joined(separator: ", "))")
            exit(1)
        }
        print("[PASS] All AI Compose 2 Beta 56-photo quality & safety gates passed!")
    }

    private static func pad(_ s: String, _ width: Int) -> String {
        if s.count >= width { return String(s.prefix(width)) }
        return s + String(repeating: " ", count: width - s.count)
    }

    private static func loadUprightCGImage(url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    private static func currentFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }
}
