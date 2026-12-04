//
//  AIComposeV2LiveCoach.swift
//  AISmartFramingCamera
//
//  Real-Time Editorial Coach & 0–100 Live Composition Score Calculator for AI Compose 2.
//  Translates 120Hz C++20 3D Optical Director state (`NCV2DirectorStateC`) + 15Hz live frame
//  aesthetics (`NCV2LiveFrameMetricsC`) + active photographic plan into calm, authoritative
//  Vietnamese photography feedback and a smooth 0–100 Composition Score Meter.
//  Zero robotic pan-command ping-pong ("sang trái / sang phải / lên / xuống").
//

import Foundation
import CoreGraphics

public enum AIComposeV2LiveCoach {
    // MARK: - 120Hz 3D Optical Director -> Live Coaching & 0..100 Score Meter

    public static func evaluate(
        directorState: NCV2DirectorStateC,
        liveMetrics: NCV2LiveFrameMetricsC,
        plan: AIComposeV2Plan,
        currentZoom: CGFloat,
        rollDegrees: Double
    ) -> AIComposeV2CoachingUpdate {
        let phase = AIComposeV2AlignmentPhase(nativePhase: directorState.alignPhase)
        let subjectRect = directorState.subjectRect
        let clipped = AIComposeV2EdgeClip.detect(for: subjectRect, margin: 0.022)
        let needsZoom = abs(plan.recommendedZoom - currentZoom) >= 0.22
        let horizonSensitive = plan.genre.isHorizonSensitive || isHorizonSensitiveGuideline(plan.guideline)
        let rollPenalty = horizonSensitive && abs(rollDegrees) > 3.8

        let isAligned = (phase == .locked || phase == .ready) && !rollPenalty
        let isReady = (phase == .ready) && !rollPenalty

        // Compute smooth 0..100 Composition Score Breakdown from real optical & perceptual signals
        let alignmentPts: Int = {
            if isReady { return 98 }
            if isAligned { return max(92, Int((Double(directorState.alignmentScore) * 100.0).rounded())) }
            return Int((max(0.08, min(0.92, Double(directorState.alignmentScore))) * 100.0).rounded())
        }()

        let horizonPts: Int = {
            let absRoll = abs(rollDegrees)
            if absRoll <= 1.2 { return 100 }
            let weight = horizonSensitive ? 9.5 : 4.2
            return max(30, min(100, Int((100.0 - (absRoll - 1.2) * weight).rounded())))
        }()

        let borderPts = max(25, min(100, Int((Double(liveMetrics.borderCleanliness) * 100.0).rounded())))
        let exposurePts = max(30, min(100, Int((Double(liveMetrics.exposureQuality) * 100.0).rounded())))
        let framingBase = max(0.50, min(0.98, plan.compositeScore * 0.65 + plan.opticalScore * 0.35))
        let clipDeduct = clipped.isEmpty ? 0.0 : 0.16
        let framingPts = max(35, min(100, Int(((framingBase - clipDeduct) * 100.0).rounded())))

        let scoreBreakdown = AIComposeV2ScoreBreakdown(
            alignmentScore: alignmentPts,
            horizonScore: horizonPts,
            borderCleanScore: borderPts,
            framingScore: framingPts,
            exposureScore: exposurePts
        )

        // Compose calm, non-flickering Vietnamese editorial note (2D aim is handled visually by the 3D diamond!)
        let instruction: String = {
            if isReady {
                if needsZoom {
                    return "Khớp tâm · Thử \(AIComposeV2FocalOptics.compactFocalChip(plan.recommendedZoom))"
                }
                return "Khớp bố cục · Bấm chụp"
            }
            if isAligned {
                return "Giữ yên máy…"
            }
            if phase == .offscreen || directorState.isAimOnScreen == 0 {
                return "Xoay theo mũi tên về tâm ngắm"
            }
            if rollPenalty {
                return "Cân thẳng đường chân trời"
            }
            if !clipped.isEmpty {
                return conciseClipNote(clipped: clipped, subject: plan.subject)
            }
            if phase == .fineTuning && directorState.aimErrorDegrees <= 4.5 {
                return "Gần khớp tâm · Chỉnh nhẹ"
            }
            return plan.initialCoachingText
        }()

        let progress = isReady
            ? 1.0
            : (isAligned ? max(0.94, Double(directorState.alignmentScore)) : max(0.05, min(0.92, Double(directorState.alignmentScore))))

        return AIComposeV2CoachingUpdate(
            instruction: instruction,
            alignmentProgress: progress,
            alignmentError: Double(directorState.aimErrorNorm),
            isAligned: isAligned,
            isReadyToCapture: isReady,
            clippedEdges: clipped,
            needsZoomAction: needsZoom,
            recommendedZoom: plan.recommendedZoom,
            liveSubjectAnchor: directorState.subjectAnchorPoint,
            rollDegrees: rollDegrees,
            filteredAimPoint: directorState.filteredAimPoint,
            rawAimPoint: directorState.rawAimPoint,
            isAimOnScreen: directorState.isAimOnScreen != 0,
            aimErrorDegrees: Double(directorState.aimErrorDegrees),
            alignPhase: phase,
            scoreBreakdown: scoreBreakdown,
            isVisualVerified: directorState.isVisualVerified != 0,
            visualConfidence: Double(directorState.visualConfidence)
        )
    }

    // MARK: - Editorial Shot Tag & Genre/Lighting-Aware Insight Synthesis

    public static func composeStyleTag(
        subject: AIComposeV2Subject,
        genre: AIComposeV2Genre,
        guideline: CompositionGuideline,
        recommendedZoom: CGFloat,
        portraitCutLabel: String? = nil
    ) -> String {
        let mm = AIComposeV2FocalOptics.focalLengthMM(for: recommendedZoom)
        if let cut = portraitCutLabel, !cut.isEmpty {
            return "\(cut) \(mm)mm"
        }
        if genre == .groupPortrait {
            return "Nhóm \(mm)mm"
        }
        if genre == .foodCulinary && recommendedZoom >= 1.5 {
            return "Cận món \(mm)mm"
        }
        if recommendedZoom >= 2.8 {
            return "Tele \(mm)mm"
        }
        if recommendedZoom >= 1.8 {
            return subject.isPortrait ? "Bán thân \(mm)mm" : "Cận \(mm)mm"
        }
        if recommendedZoom >= 1.35 {
            return "Gọn \(mm)mm"
        }
        switch guideline {
        case .goldenSpiral: return "Xoắn ốc \(mm)mm"
        case .frameInFrame: return "Khung lồng \(mm)mm"
        case .convergingLines, .radialCenter, .radialUpperLeft, .radialUpperRight, .radialLowerLeft, .radialLowerRight:
            return "Chiều sâu \(mm)mm"
        case .centerVertical, .centerHorizontal, .cross, .circle:
            return "Đối xứng \(mm)mm"
        case .oneThirdHorizontal, .twoThirdsHorizontal, .horizontalThirds:
            return "Toàn cảnh \(mm)mm"
        default:
            return "\(guideline.shortLabel) · \(mm)mm"
        }
    }

    public static func composeEditorialInsight(
        subject: AIComposeV2Subject,
        genre: AIComposeV2Genre,
        guideline: CompositionGuideline,
        targetAnchor: CGPoint,
        currentZoom: CGFloat,
        recommendedZoom: CGFloat,
        signature: AIComposeV2SceneSignature
    ) -> String {
        if !subject.clippedEdges.isEmpty {
            return conciseClipNote(clipped: subject.clippedEdges, subject: subject)
        }
        let mm = AIComposeV2FocalOptics.focalLengthMM(for: recommendedZoom)
        let nameLower = subject.displayNameVietnamese.lowercased()
        let dist = Double(hypot(targetAnchor.x - subject.visualAnchor.x, targetAnchor.y - subject.visualAnchor.y))

        if recommendedZoom >= currentZoom + 0.45 {
            if genre == .portraitCloseup || genre == .portraitFullBody {
                return "Khung \(mm)mm nén nền gọn, nổi rõ \(nameLower)"
            }
            if signature.borderClutterScore > 0.25 {
                return "Cắt gọn viền rối ở tiêu cự \(mm)mm"
            }
            return "Tách gọn \(nameLower) ở tiêu cự \(mm)mm"
        }

        if dist <= 0.065 && abs(signature.horizonAngleDegrees) < 3.5 {
            if signature.lighting.character == .sideLitLeft || signature.lighting.character == .sideLitRight {
                return "Ánh sáng xiên đẹp · Khớp tâm để chụp"
            }
            return "Bố cục cân bằng · Khớp tâm để chụp"
        }

        if genre == .groupPortrait {
            return "Cân trọn nhóm người thoáng hai biên"
        }
        if subject.isPortrait && abs(subject.gazeDirectionX) > 0.14 {
            return "Chừa khoảng thở theo hướng nhìn"
        }
        if signature.lighting.character == .backLit {
            return "Giữ nổi viền sáng tách rõ \(nameLower)"
        }

        switch guideline {
        case .convergingLines, .radialCenter, .radialUpperLeft, .radialUpperRight, .radialLowerLeft, .radialLowerRight:
            return "Dẫn ánh nhìn theo chiều sâu phối cảnh"
        case .frameInFrame:
            return "Đóng khung tự nhiên làm nổi \(nameLower)"
        case .goldenSpiral:
            return "Dẫn mắt tự nhiên vào tâm xoắn ốc vàng"
        case .circle:
            return "Cô lập \(nameLower) gọn giữa khung hình"
        case .centerVertical, .centerHorizontal, .cross:
            return "Nhấn bố cục đối xứng tối giản"
        case .oneThirdHorizontal, .twoThirdsHorizontal, .horizontalThirds:
            return "Chia tầng trời đất cân bằng thoáng mắt"
        case .compoundCurve:
            return "Ôm theo đường cong dẫn mắt mềm mại"
        default:
            return "Đặt \(nameLower) vào \(shortVietnameseGuidePhrase(guideline))"
        }
    }

    public static func isHorizonSensitiveGuideline(_ guideline: CompositionGuideline) -> Bool {
        switch guideline {
        case .oneThirdHorizontal, .twoThirdsHorizontal, .centerHorizontal,
             .horizontalThirds, .centerVertical, .cross, .grid4x4:
            return true
        default:
            return false
        }
    }

    public static func conciseClipNote(clipped: AIComposeV2EdgeClip, subject: AIComposeV2Subject) -> String {
        let nameLower = subject.displayNameVietnamese.lowercased()
        if clipped.contains(.left) { return "Mở rộng trái lấy trọn \(nameLower)" }
        if clipped.contains(.right) { return "Mở rộng phải lấy trọn \(nameLower)" }
        if clipped.contains(.top) { return "Lấy thêm khoảng trên cho \(nameLower)" }
        if clipped.contains(.bottom) {
            return (subject.isPortrait || subject.isAnimal)
                ? "Lấy trọn phần chân \(nameLower)"
                : "Lấy trọn phần dưới \(nameLower)"
        }
        return "Lấy trọn \(nameLower) vào khung"
    }

    public static func shortVietnameseGuidePhrase(_ g: CompositionGuideline) -> String {
        switch g {
        case .oneThirdVertical: return "trục dọc 1/3 trái"
        case .twoThirdsVertical: return "trục dọc 2/3 phải"
        case .centerVertical: return "trục đối xứng giữa"
        case .centerHorizontal: return "trục ngang giữa"
        case .oneThirdHorizontal: return "đường ngang 1/3 trên"
        case .twoThirdsHorizontal: return "đường ngang 2/3 dưới"
        case .verticalThirds: return "hai trục dọc 1/3"
        case .horizontalThirds: return "hai đường ngang 1/3"
        case .ruleOfThirds: return "điểm giao 1/3"
        case .phiGrid: return "điểm tỷ lệ vàng"
        case .goldenSpiral: return "tâm xoắn ốc vàng"
        case .goldenTriangle: return "tam giác vàng"
        case .harmoniousTriangle: return "tam giác hài hòa"
        case .baroqueDiagonal: return "đường chéo Baroque"
        case .diagonalTopLeft, .diagonalBottomLeft: return "đường chéo chính"
        case .triangleV: return "khối tam giác chữ V"
        case .xDiagonal: return "tâm giao chéo X"
        case .cross: return "tâm chữ thập"
        case .grid4x4: return "lưới 4×4"
        case .circle: return "vòng tròn tâm"
        case .frameInFrame: return "khung lồng trung tâm"
        case .diamond: return "khung hình thoi"
        case .lArrangement: return "bố cục chữ L"
        case .convergingLines: return "điểm hội tụ phối cảnh"
        case .radialCenter, .radialUpperLeft, .radialUpperRight, .radialLowerLeft, .radialLowerRight:
            return "tâm tia hội tụ"
        case .compoundCurve: return "đường cong chữ S"
        case .off: return "khung hình"
        }
    }
}
