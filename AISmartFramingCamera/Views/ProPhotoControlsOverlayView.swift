import SwiftUI
import UIKit

// MARK: - Shared Clean Studio Surface (clean-ui-form-craft: flat obsidian + 0.5pt neutral hairline)
private struct ProStudioSurface: View {
    let cornerRadius: CGFloat
    var fillOpacity: Double = 0.86

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color(red: 0.08, green: 0.08, blue: 0.09).opacity(fillOpacity))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
            )
    }
}

private struct ProStudioCapsuleSurface: View {
    var fillOpacity: Double = 0.82

    var body: some View {
        Capsule()
            .fill(Color(red: 0.08, green: 0.08, blue: 0.09).opacity(fillOpacity))
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
            )
    }
}

// MARK: - Top Pro Photo Telemetry Strip (Single Unified Minimal Optical Bar)
public struct ProPhotoTelemetryHUDView: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject private var pro: ProPhotoManualControlsService

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
        self._pro = ObservedObject(wrappedValue: viewModel.proPhotoService)
    }

    private var apertureText: String {
        String(format: "f/%.1f", pro.hardwareLensAperture)
    }

    private var formatBadgeText: String {
        switch viewModel.selectedPhotoFormat {
        case .dng:
            let base = viewModel.activePhotoFormatBadge
            let effectiveMP = viewModel.activeRAWCaptureTier.supportsHighRes48MPDNG ? pro.maxPhotoMegapixels : min(12, pro.maxPhotoMegapixels)
            return (viewModel.isSuperResolutionRAWEnabled && effectiveMP > 12) ? "\(base)·\(effectiveMP)M" : base
        case .heif, .heic, .jpeg:
            return "HEIF"
        }
    }

    private var meterColor: Color {
        let absOffset = abs(pro.measuredExposureTargetOffset)
        if absOffset <= 0.35 { return AlignTheme.studioPositive }
        if absOffset >= 1.45 { return AlignTheme.studioRecordRed }
        return AlignTheme.studioInkPrimary
    }

    private var liveShutterDisplay: String {
        let sec = pro.isAutoShutter ? pro.measuredLiveShutterSeconds : pro.currentShutterSeconds
        return ProPhotoManualControlsService.formatShutter(sec, includeUnit: false)
    }

    private var liveISODisplay: String {
        let iso = pro.isAutoISO ? pro.measuredLiveISO : pro.currentISO
        guard iso.isFinite else { return "--" }
        return "\(Int(round(max(0, min(1_000_000, iso)))))"
    }

    private var liveKelvinDisplay: String {
        if pro.isAutoWB && !pro.isHardwareCustomWBSupported {
            return pro.isWhiteBalanceLocked ? "AWB-L" : "AWB"
        }
        let k = pro.isAutoWB ? pro.measuredLiveKelvin : pro.currentKelvin
        guard k.isFinite else { return "5500K" }
        let clampedK = max(1000, min(20000, k))
        return "\(Int((clampedK / 50.0).rounded() * 50))K"
    }

    private func focusTab(_ tab: ProPhotoParameterTab) {
        HapticFeedbackService.shared.triggerSelectionChange()
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            if viewModel.isProPhotoPanelExpanded && viewModel.selectedProPhotoTab == tab {
                viewModel.isProPhotoPanelExpanded = false
            } else {
                viewModel.selectedProPhotoTab = tab
                viewModel.isProPhotoPanelExpanded = true
            }
        }
    }

    public var body: some View {
        HStack(spacing: 6) {
            // 1. Exposure Program Tag (M / S / ISO / AUTO)
            Text(pro.exposureProgram.rawValue)
                .font(.system(size: 8.8, weight: .bold, design: .monospaced))
                .foregroundColor(pro.exposureProgram == .auto ? AlignTheme.studioInkSecondary : .black)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 2.2)
                .background(
                    Capsule()
                        .fill(pro.exposureProgram == .auto ? Color.white.opacity(0.10) : Color.white)
                )

            // 2. Optical Focal + Aperture
            Text("\(pro.equivalentFocalLengthMM)mm \(apertureText)")
                .font(.system(size: 9.8, weight: .medium, design: .monospaced))
                .foregroundColor(AlignTheme.studioInkSecondary)

            telemetryDivider

            // 3. Quick-Jump Live Readouts (Tap any value to open its tactile wheel!)
            Button(action: { focusTab(.shutter) }) {
                Text(liveShutterDisplay)
                    .font(.system(size: 10.0, weight: pro.isAutoShutter ? .medium : .bold, design: .monospaced))
                    .foregroundColor(pro.isAutoShutter ? AlignTheme.studioInkSecondary : .white)
            }
            .buttonStyle(.plain)

            Button(action: { focusTab(.iso) }) {
                Text("ISO \(liveISODisplay)")
                    .font(.system(size: 10.0, weight: pro.isAutoISO ? .medium : .bold, design: .monospaced))
                    .foregroundColor(pro.isAutoISO ? AlignTheme.studioInkSecondary : .white)
            }
            .buttonStyle(.plain)

            Button(action: { focusTab(.wb) }) {
                Text(liveKelvinDisplay)
                    .font(.system(size: 10.0, weight: pro.isAutoWB ? .medium : .bold, design: .monospaced))
                    .foregroundColor(pro.isAutoWB ? AlignTheme.studioInkSecondary : .white)
            }
            .buttonStyle(.plain)

            telemetryDivider

            // 4. Compact Live Light Meter (M.M)
            HStack(spacing: 3) {
                Circle()
                    .fill(meterColor)
                    .frame(width: 4.5, height: 4.5)
                Text(ProPhotoManualControlsService.formatEV(pro.measuredExposureTargetOffset))
                    .font(.system(size: 9.2, weight: .semibold, design: .monospaced))
                    .foregroundColor(meterColor)
            }

            // 5. Inline Format Toggle (HEIF / RAW)
            Button(action: {
                viewModel.attemptFeature(.photoFormat) {
                    viewModel.togglePhotoFormat()
                }
            }) {
                Text(formatBadgeText)
                    .font(.system(size: 8.8, weight: .bold, design: .monospaced))
                    .foregroundColor(viewModel.selectedPhotoFormat == .dng ? .black : AlignTheme.studioInkPrimary)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2.2)
                    .background(
                        Capsule()
                            .fill(viewModel.selectedPhotoFormat == .dng ? Color.white : Color.white.opacity(0.10))
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Đổi định dạng ảnh Pro")

            // 6. Compact One-Tap Reset (only visible when any manual parameter is active)
            if pro.hasAnyManualOverride {
                Button(action: {
                    HapticFeedbackService.shared.triggerLight()
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.84)) {
                        pro.resetToFullAuto()
                    }
                }) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 9.0, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Khôi phục toàn bộ thông số Pro về Tự động")
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(ProStudioCapsuleSurface(fillOpacity: 0.82))
        .padding(.horizontal, 8)
    }

    private var telemetryDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 0.5, height: 10)
    }
}

public struct ProPhotoManualDeckView: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject private var pro: ProPhotoManualControlsService

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
        self._pro = ObservedObject(wrappedValue: viewModel.proPhotoService)
    }

    public var body: some View {
        VStack(spacing: 8) {
            if !viewModel.isProPhotoPanelExpanded {
                ViewfinderZoomSelectorPill(viewModel: viewModel)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            VStack(spacing: 0) {
                if viewModel.isProPhotoPanelExpanded {
                    ProPhotoAdjustmentDrawer(viewModel: viewModel, pro: pro)
                        .transition(.opacity)

                    Rectangle()
                        .fill(Color.white.opacity(0.09))
                        .frame(height: 0.5)
                        .padding(.horizontal, 10)
                }

                ProPhotoParameterBar(viewModel: viewModel, pro: pro)
            }
            .background(ProStudioSurface(cornerRadius: 18, fillOpacity: viewModel.isProPhotoPanelExpanded ? 0.92 : 0.88))
        }
        .padding(.horizontal, 8)
        .animation(.spring(response: 0.26, dampingFraction: 0.86), value: viewModel.isProPhotoPanelExpanded)
        .animation(.spring(response: 0.22, dampingFraction: 0.86), value: viewModel.selectedProPhotoTab)
    }
}

private struct ProPhotoParameterBar: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject var pro: ProPhotoManualControlsService
    @Namespace private var activeBarNamespace

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(ProPhotoParameterTab.allCases.enumerated()), id: \.element.id) { idx, tab in
                let isSelected = viewModel.isProPhotoPanelExpanded && viewModel.selectedProPhotoTab == tab
                let isManual = isTabOverridden(tab)

                if idx > 0 {
                    Rectangle()
                        .fill(Color.white.opacity(0.07))
                        .frame(width: 0.5, height: 22)
                }

                Button(action: {
                    HapticFeedbackService.shared.triggerSelectionChange()
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        if viewModel.isProPhotoPanelExpanded && viewModel.selectedProPhotoTab == tab {
                            viewModel.isProPhotoPanelExpanded = false
                        } else {
                            viewModel.selectedProPhotoTab = tab
                            viewModel.isProPhotoPanelExpanded = true
                        }
                    }
                }) {
                    ZStack(alignment: .top) {
                        if isSelected {
                            Capsule()
                                .fill(Color.white)
                                .frame(width: 20, height: 2.0)
                                .matchedGeometryEffect(id: "proPhotoTopIndicator", in: activeBarNamespace)
                                .padding(.top, 3)
                        }

                        VStack(spacing: 2.5) {
                            HStack(spacing: 2.5) {
                                Text(tab.rawValue)
                                    .font(.system(size: 8.8, weight: .semibold, design: .monospaced))
                                    .tracking(0.4)
                                    .foregroundColor(isSelected ? .white : AlignTheme.studioInkSecondary)

                                if isManual {
                                    Circle()
                                        .fill(Color.white)
                                        .frame(width: 3.5, height: 3.5)
                                }
                            }

                            Text(valueText(for: tab))
                                .font(.system(size: 11.0, weight: (isManual || isSelected) ? .bold : .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundColor(isSelected ? .white : (isManual ? .white : AlignTheme.studioInkPrimary.opacity(0.78)))
                                .lineLimit(1)
                                .minimumScaleFactor(0.68)
                        }
                        .padding(.top, 5)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(isSelected ? Color.white.opacity(0.09) : Color.clear)
                            .padding(.vertical, 3)
                            .padding(.horizontal, 2)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(tab.vietnameseTitle): \(valueText(for: tab))")
            }
        }
        .padding(.horizontal, 4)
    }

    private func isTabOverridden(_ tab: ProPhotoParameterTab) -> Bool {
        switch tab {
        case .ev: return abs(pro.currentEVBias) >= 0.05
        case .shutter: return !pro.isAutoShutter
        case .iso: return !pro.isAutoISO
        case .wb: return !pro.isAutoWB || pro.isWhiteBalanceLocked
        case .focus: return !pro.isAutoFocus || pro.isFocusLocked || pro.afRangeMode != .full
        case .film: return viewModel.isFilmSimulationActive || !viewModel.filmTuning.isIdentity
        case .hardware: return viewModel.selectedPhotoFormat == .dng || pro.torchLevel >= 0.05
        }
    }

    private func valueText(for tab: ProPhotoParameterTab) -> String {
        switch tab {
        case .ev:
            return ProPhotoManualControlsService.formatEV(pro.currentEVBias)
        case .shutter:
            let sec = pro.isAutoShutter ? pro.measuredLiveShutterSeconds : pro.currentShutterSeconds
            return ProPhotoManualControlsService.formatShutter(sec, includeUnit: false)
        case .iso:
            let iso = pro.isAutoISO ? pro.measuredLiveISO : pro.currentISO
            guard iso.isFinite else { return "--" }
            return "\(Int(round(max(0, min(1_000_000, iso)))))"
        case .wb:
            if pro.isAutoWB && !pro.isHardwareCustomWBSupported {
                return pro.isWhiteBalanceLocked ? "AWB-L" : "AWB"
            }
            let k = pro.isAutoWB ? pro.measuredLiveKelvin : pro.currentKelvin
            return ProPhotoManualControlsService.formatKelvinShort(k)
        case .focus:
            if pro.isFocusLocked { return "AF-L" }
            if pro.isAutoFocus {
                return pro.afRangeMode == .full ? "AF" : pro.afRangeMode.shortLabel
            }
            return pro.currentLensPosition >= 0.96 ? "∞" : String(format: "%.2f", pro.currentLensPosition)
        case .film:
            if viewModel.isFilmSimulationActive {
                return viewModel.selectedFilmPreset.shortTitle
            }
            return viewModel.filmTuning.isIdentity ? "GỐC" : "TÙY"
        case .hardware:
            return viewModel.activePhotoFormatBadge
        }
    }
}

/// Các trục tinh chỉnh công thức giả lập phim (dùng chung cho cả Chế độ Pro và Ngăn kéo Màu Phim).
public enum FilmTuningAxis: String, CaseIterable, Identifiable, Sendable {
    case intensity = "Cường độ"
    case contrast = "Tương phản"
    case saturation = "Bão hòa"
    case warmth = "Độ ấm"
    case highlights = "Vùng sáng"
    case shadows = "Vùng tối"
    case fade = "Độ phai"
    case halation = "Quầng sáng"
    case grain = "Hạt phim"
    case vignette = "Viền tối"

    public var id: String { rawValue }

    public var isBipolar: Bool {
        switch self {
        case .intensity, .fade, .halation, .grain, .vignette: return false
        default: return true
        }
    }

    public func normalizedValue(intensity: Double, tuning: FilmSimulationTuning) -> Double {
        switch self {
        case .intensity: return max(0, min(1, (intensity - 0.1) / 0.9))
        case .contrast: return max(0, min(1, (Double(tuning.contrast) + 0.35) / 0.70))
        case .saturation: return max(0, min(1, (Double(tuning.saturation) + 0.50) / 1.00))
        case .warmth: return max(0, min(1, (Double(tuning.warmth) + 0.50) / 1.00))
        case .highlights: return max(0, min(1, (Double(tuning.highlights) + 0.40) / 0.80))
        case .shadows: return max(0, min(1, (Double(tuning.shadows) + 0.40) / 0.80))
        case .fade: return max(0, min(1, Double(tuning.fade)))
        case .halation: return max(0, min(1, Double(tuning.halation)))
        case .grain: return max(0, min(1, Double(tuning.grain)))
        case .vignette: return max(0, min(1, Double(tuning.vignette)))
        }
    }

    @MainActor
    public func applyNormalized(_ norm: Double, to viewModel: CameraViewModel) {
        let t = max(0.0, min(1.0, norm))
        switch self {
        case .intensity:
            let val = 0.1 + t * 0.9
            viewModel.filmSimulationIntensity = (val * 20.0).rounded() / 20.0
        case .contrast:
            let v = Float(-0.35 + t * 0.70)
            viewModel.filmTuning.contrast = abs(v) < 0.015 ? 0 : v
        case .saturation:
            let v = Float(-0.50 + t * 1.00)
            viewModel.filmTuning.saturation = abs(v) < 0.02 ? 0 : v
        case .warmth:
            let v = Float(-0.50 + t * 1.00)
            viewModel.filmTuning.warmth = abs(v) < 0.02 ? 0 : v
        case .highlights:
            let v = Float(-0.40 + t * 0.80)
            viewModel.filmTuning.highlights = abs(v) < 0.015 ? 0 : v
        case .shadows:
            let v = Float(-0.40 + t * 0.80)
            viewModel.filmTuning.shadows = abs(v) < 0.015 ? 0 : v
        case .fade:
            viewModel.filmTuning.fade = t < 0.02 ? 0 : Float(t)
        case .halation:
            viewModel.filmTuning.halation = t < 0.02 ? 0 : Float(t)
        case .grain:
            viewModel.filmTuning.grain = t < 0.02 ? 0 : Float(t)
        case .vignette:
            viewModel.filmTuning.vignette = t < 0.02 ? 0 : Float(t)
        }
    }

    public func displayValue(intensity: Double, tuning: FilmSimulationTuning) -> String {
        switch self {
        case .intensity:
            return "\(Int(round(intensity * 100)))%"
        case .contrast:
            let p = Int(round(tuning.contrast * 100))
            return p == 0 ? "0" : String(format: "%+d", p)
        case .saturation:
            let p = Int(round(tuning.saturation * 100))
            return p == 0 ? "0" : String(format: "%+d", p)
        case .warmth:
            let p = Int(round(tuning.warmth * 100))
            return p == 0 ? "0" : String(format: "%+d", p)
        case .highlights:
            let p = Int(round(tuning.highlights * 100))
            return p == 0 ? "0" : String(format: "%+d", p)
        case .shadows:
            let p = Int(round(tuning.shadows * 100))
            return p == 0 ? "0" : String(format: "%+d", p)
        case .fade:
            return "\(Int(round(tuning.fade * 100)))%"
        case .halation:
            return "\(Int(round(tuning.halation * 100)))%"
        case .grain:
            return "\(Int(round(tuning.grain * 100)))%"
        case .vignette:
            return "\(Int(round(tuning.vignette * 100)))%"
        }
    }

    public func isModified(intensity: Double, tuning: FilmSimulationTuning, isFilmActive: Bool) -> Bool {
        switch self {
        case .intensity: return isFilmActive && abs(intensity - 1.0) >= 0.04
        case .contrast: return abs(tuning.contrast) >= 0.01
        case .saturation: return abs(tuning.saturation) >= 0.01
        case .warmth: return abs(tuning.warmth) >= 0.01
        case .highlights: return abs(tuning.highlights) >= 0.01
        case .shadows: return abs(tuning.shadows) >= 0.01
        case .fade: return tuning.fade >= 0.01
        case .halation: return tuning.halation >= 0.01
        case .grain: return tuning.grain >= 0.01
        case .vignette: return tuning.vignette >= 0.01
        }
    }
}

// MARK: - Collapsible Precision Adjustment Drawer
private struct ProPhotoAdjustmentDrawer: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject var pro: ProPhotoManualControlsService
    @State private var filmSubMode: FilmSubMode = .preset
    @State private var selectedTuningAxis: FilmTuningAxis = .contrast
    @State private var wbAxis: WBAxis = .kelvin

    private enum WBAxis: String, CaseIterable {
        case kelvin = "Nhiệt độ"
        case tint = "Sắc độ"
    }

    private enum FilmSubMode: String, CaseIterable {
        case preset = "Preset"
        case tune = "Tinh chỉnh"
    }

    private struct FocusStopPreset: Identifiable {
        let label: String
        let val: Float
        var id: String { label }
    }

    private static let focusStops: [FocusStopPreset] = [
        FocusStopPreset(label: "Cận", val: 0.05),
        FocusStopPreset(label: "0.35", val: 0.35),
        FocusStopPreset(label: "0.65", val: 0.65),
        FocusStopPreset(label: "∞", val: 1.0)
    ]

    var body: some View {
        VStack(spacing: 10) {
            // Header gọn của bảng chỉnh (clean-ui-form-craft)
            HStack(spacing: 8) {
                Text(viewModel.selectedProPhotoTab.vietnameseTitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(AlignTheme.studioInkSecondary)

                Text(activeHeaderValue)
                    .font(.system(size: 13.0, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(.white)

                Spacer(minLength: 4)

                // Hardware AE-L / AF-L quick lock inside Exposure & Focus tabs
                if (viewModel.selectedProPhotoTab == .ev || viewModel.selectedProPhotoTab == .shutter || viewModel.selectedProPhotoTab == .iso),
                   pro.isExposureLockSupported {
                    Button(action: {
                        HapticFeedbackService.shared.triggerSelectionChange()
                        pro.toggleExposureLock()
                    }) {
                        Text("AE-L")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(pro.isExposureLocked ? .black : AlignTheme.studioInkSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(pro.isExposureLocked ? Color.white : Color.white.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                } else if viewModel.selectedProPhotoTab == .focus, pro.isFocusLockSupported {
                    Button(action: {
                        HapticFeedbackService.shared.triggerSelectionChange()
                        pro.toggleFocusLock()
                    }) {
                        Text("AF-L")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(pro.isFocusLocked ? .black : AlignTheme.studioInkSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(pro.isFocusLocked ? Color.white : Color.white.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                }

                if let autoToggle = autoToggleConfig {
                    Button(action: {
                        HapticFeedbackService.shared.triggerSelectionChange()
                        autoToggle.toggle()
                    }) {
                        Text(autoToggle.label)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(autoToggle.isAuto ? .black : .white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(autoToggle.isAuto ? Color.white : Color.white.opacity(0.10))
                            )
                    }
                    .buttonStyle(.plain)
                }

                Button(action: {
                    HapticFeedbackService.shared.triggerLight()
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        viewModel.isProPhotoPanelExpanded = false
                    }
                }) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.white.opacity(0.07)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Thu gọn bảng chỉnh Pro")
            }

            // Nội dung từng nhóm thông số
            switch viewModel.selectedProPhotoTab {
            case .ev:
                evPanel
            case .shutter:
                shutterPanel
            case .iso:
                isoPanel
            case .wb:
                wbPanel
            case .focus:
                focusPanel
            case .film:
                filmPanel
            case .hardware:
                hardwarePanel
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var activeHeaderValue: String {
        switch viewModel.selectedProPhotoTab {
        case .ev:
            return "\(ProPhotoManualControlsService.formatEV(pro.currentEVBias)) EV"
        case .shutter:
            let sec = pro.isAutoShutter ? pro.measuredLiveShutterSeconds : pro.currentShutterSeconds
            return ProPhotoManualControlsService.formatShutter(sec, includeUnit: true)
        case .iso:
            let iso = pro.isAutoISO ? pro.measuredLiveISO : pro.currentISO
            let safeISO = iso.isFinite ? Int(round(max(0, min(1_000_000, iso)))) : 0
            return "ISO \(safeISO)"
        case .wb:
            if pro.isAutoWB && !pro.isHardwareCustomWBSupported {
                return pro.isWhiteBalanceLocked ? "AWB-L" : "AWB"
            }
            let k = pro.isAutoWB ? pro.measuredLiveKelvin : pro.currentKelvin
            let t = pro.isAutoWB ? pro.measuredLiveTint : pro.currentTint
            let safeK = k.isFinite ? max(1000, min(20000, k)) : 5500
            let safeTint = t.isFinite ? Int(round(max(-150, min(150, t)))) : 0
            let tintStr = safeTint == 0 ? "0" : String(format: "%+d", safeTint)
            return "\(Int((safeK / 50.0).rounded() * 50))K · T\(tintStr)"
        case .focus:
            if pro.isAutoFocus {
                return pro.isFocusLocked ? "AF-L" : "AF · \(pro.afRangeMode.shortLabel)"
            }
            return pro.currentLensPosition >= 0.96 ? "∞" : String(format: "%.2f", pro.currentLensPosition)
        case .film:
            if viewModel.isFilmSimulationActive {
                return "\(viewModel.selectedFilmPreset.displayName) · \(Int(round(viewModel.filmSimulationIntensity * 100)))%"
            }
            return viewModel.filmTuning.isIdentity ? "Tự nhiên" : "Tùy chỉnh"
        case .hardware:
            return "\(pro.activeLensDisplayName) · \(pro.maxPhotoMegapixels)MP"
        }
    }

    private var autoToggleConfig: (label: String, isAuto: Bool, toggle: () -> Void)? {
        switch viewModel.selectedProPhotoTab {
        case .ev:
            return ("0 EV", abs(pro.currentEVBias) < 0.05, { pro.setManualEVBias(0) })
        case .shutter:
            return ("AUTO", pro.isAutoShutter, { pro.setAutoShutter(!pro.isAutoShutter) })
        case .iso:
            return ("AUTO", pro.isAutoISO, { pro.setAutoISO(!pro.isAutoISO) })
        case .wb:
            let isUnlockedAWB = pro.isAutoWB && !pro.isWhiteBalanceLocked
            return ("AWB", isUnlockedAWB, { pro.setAutoWB(!isUnlockedAWB) })
        case .focus:
            let isUnlockedAF = pro.isAutoFocus && !pro.isFocusLocked
            return ("AF", isUnlockedAF, { pro.setAutoFocus(!isUnlockedAF) })
        case .film:
            let hasAnyColor = viewModel.isFilmSimulationActive || !viewModel.filmTuning.isIdentity
            return ("GỐC", !hasAnyColor, { viewModel.resetToNaturalColor() })
        case .hardware:
            return nil
        }
    }

    // MARK: - 1. EV Compensation Panel
    private var evPanel: some View {
        VStack(spacing: 7) {
            let span = max(0.2, Double(pro.maxEVBias - pro.minEVBias))
            let norm = max(0, min(1, Double(pro.currentEVBias - pro.minEVBias) / span))

            ProPrecisionRulerDial(
                normalizedValue: norm,
                tickCount: 31,
                majorEvery: 5,
                centerHighlight: true,
                onChanged: { newNorm in
                    let raw = Double(pro.minEVBias) + newNorm * span
                    let stepped = (raw * 10.0).rounded() / 10.0
                    pro.setManualEVBias(Float(stepped))
                }
            )

            HStack(spacing: 5) {
                ForEach([-2.0, -1.0, 0.0, 1.0, 2.0], id: \.self) { stop in
                    let fStop = Float(stop)
                    if fStop >= pro.minEVBias - 0.05 && fStop <= pro.maxEVBias + 0.05 {
                        let isActive = abs(pro.currentEVBias - fStop) < 0.08
                        presetChip(
                            label: stop == 0 ? "0" : String(format: "%+.0f", stop),
                            isActive: isActive,
                            action: { pro.setManualEVBias(fStop) }
                        )
                    }
                }
            }

            if !pro.isAutoISO || !pro.isAutoShutter {
                Text("Kéo EV sẽ chuyển phơi sáng sang Auto + Bù sáng theo chuẩn Apple AVFoundation.")
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    // MARK: - 2. Shutter Speed Panel
    private var shutterPanel: some View {
        VStack(spacing: 7) {
            if !pro.isCustomExposureSupported {
                unsupportedNotice("Ống kính hiện tại không hỗ trợ chỉnh tốc độ thủ công.")
            } else {
                let minD = max(1.0 / 16000.0, pro.minShutterSeconds)
                let maxD = max(minD * 1.1, pro.maxShutterSeconds)
                let activeSec = pro.isAutoShutter ? pro.measuredLiveShutterSeconds : pro.currentShutterSeconds
                let logRatio = log2(maxD / minD)
                let norm = logRatio > 0
                    ? max(0, min(1, log2(maxD / max(minD, min(maxD, activeSec))) / logRatio))
                    : 0.5

                ProPrecisionRulerDial(
                    normalizedValue: norm,
                    tickCount: 37,
                    majorEvery: 6,
                    centerHighlight: false,
                    onChanged: { newNorm in
                        let sec = maxD / pow(2.0, newNorm * logRatio)
                        pro.setManualShutterSeconds(sec)
                    }
                )

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(pro.supportedShutterStops, id: \.self) { stopSec in
                            let isActive = !pro.isAutoShutter && abs(log2(max(1e-6, pro.currentShutterSeconds / stopSec))) < 0.25
                            presetChip(
                                label: ProPhotoManualControlsService.formatShutter(stopSec, includeUnit: false),
                                isActive: isActive,
                                action: { pro.setManualShutterSeconds(stopSec) }
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3. ISO Panel
    private var isoPanel: some View {
        VStack(spacing: 7) {
            if !pro.isCustomExposureSupported {
                unsupportedNotice("Ống kính hiện tại không hỗ trợ chỉnh ISO thủ công.")
            } else {
                let lo = max(20.0, Double(pro.minISO))
                let hi = max(lo * 1.1, Double(pro.maxISO))
                let activeISO = Double(pro.isAutoISO ? pro.measuredLiveISO : pro.currentISO)
                let logSpan = log2(hi / lo)
                let norm = logSpan > 0
                    ? max(0, min(1, log2(max(lo, min(hi, activeISO)) / lo) / logSpan))
                    : 0.0

                ProPrecisionRulerDial(
                    normalizedValue: norm,
                    tickCount: 33,
                    majorEvery: 4,
                    centerHighlight: false,
                    onChanged: { newNorm in
                        let targetISO = lo * pow(2.0, newNorm * logSpan)
                        if targetISO.isFinite {
                            pro.setManualISO(Float(targetISO.rounded()))
                        }
                    }
                )

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(pro.supportedISOStops, id: \.self) { stopISO in
                            let isActive = !pro.isAutoISO && abs(pro.currentISO - stopISO) <= max(8, stopISO * 0.12)
                            let stopLabel = stopISO.isFinite ? "\(Int(max(0, min(1_000_000, stopISO))))" : "--"
                            presetChip(
                                label: stopLabel,
                                isActive: isActive,
                                action: { pro.setManualISO(stopISO) }
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - 4. White Balance (Full-Width Kelvin / Tint Toggle + Hardware Lock / Gray World)
    private var wbPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(WBAxis.allCases, id: \.self) { axis in
                        let isSelected = (wbAxis == axis)
                        Button(action: {
                            HapticFeedbackService.shared.triggerSelectionChange()
                            withAnimation(.easeInOut(duration: 0.16)) { wbAxis = axis }
                        }) {
                            Text(axis.rawValue)
                                .font(.system(size: 9.8, weight: isSelected ? .bold : .medium))
                                .foregroundColor(isSelected ? .black : AlignTheme.studioInkSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? Color.white : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color.white.opacity(0.07)))

                Spacer(minLength: 4)

                Button(action: {
                    HapticFeedbackService.shared.triggerLight()
                    if pro.isHardwareCustomWBSupported {
                        pro.applyGrayWorldNeutralWB()
                    } else {
                        pro.toggleWhiteBalanceLock()
                    }
                }) {
                    let isLockActive = !pro.isHardwareCustomWBSupported && pro.isWhiteBalanceLocked
                    Text(pro.isHardwareCustomWBSupported ? "Chuẩn xám" : (isLockActive ? "AWB-L" : "Khóa AWB"))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(isLockActive ? .black : AlignTheme.studioInkPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(
                            Capsule()
                                .fill(isLockActive ? Color.white : Color.white.opacity(0.09))
                        )
                }
                .buttonStyle(.plain)
            }

            if wbAxis == .kelvin {
                let kSpan = Double(pro.maxKelvin - pro.minKelvin)
                let activeK = Double(pro.isAutoWB ? (pro.isHardwareCustomWBSupported ? pro.measuredLiveKelvin : 5500) : pro.currentKelvin)
                let kNorm = max(0, min(1, (activeK - Double(pro.minKelvin)) / max(1, kSpan)))

                ProPrecisionRulerDial(
                    normalizedValue: kNorm,
                    tickCount: 41,
                    majorEvery: 5,
                    centerHighlight: false,
                    accentHairline: LinearGradient(
                        colors: [
                            Color(red: 0.52, green: 0.74, blue: 0.98).opacity(0.68),
                            Color.white.opacity(0.28),
                            Color(red: 0.96, green: 0.68, blue: 0.34).opacity(0.68)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    onDoubleTapReset: { pro.setAutoWB(true) },
                    onChanged: { newNorm in
                        let rawK = Double(pro.minKelvin) + newNorm * kSpan
                        let stepped = (rawK / 50.0).rounded() * 50.0
                        pro.setManualWhiteBalance(kelvin: Float(stepped))
                    }
                )
            } else {
                let activeTint = Double(pro.isAutoWB ? (pro.isHardwareCustomWBSupported ? pro.measuredLiveTint : 0) : pro.currentTint)
                let tintSpan = max(1.0, Double(pro.maxTint - pro.minTint))
                let tintNorm = max(0, min(1, (activeTint - Double(pro.minTint)) / tintSpan))

                ProPrecisionRulerDial(
                    normalizedValue: tintNorm,
                    tickCount: 31,
                    majorEvery: 5,
                    centerHighlight: true,
                    accentHairline: LinearGradient(
                        colors: [
                            Color(red: 0.38, green: 0.84, blue: 0.56).opacity(0.58),
                            Color.white.opacity(0.25),
                            Color(red: 0.90, green: 0.44, blue: 0.76).opacity(0.58)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    onDoubleTapReset: { pro.setManualTint(0) },
                    onChanged: { newNorm in
                        let rawT = Double(pro.minTint) + newNorm * tintSpan
                        let rounded = rawT.rounded()
                        pro.setManualTint(abs(rounded) <= 1 ? 0 : Float(rounded))
                    }
                )
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(ProPhotoManualControlsService.standardWBPresets) { preset in
                        let isActive = !pro.isAutoWB && abs(pro.currentKelvin - preset.kelvin) < 150
                        presetChip(
                            label: preset.label,
                            isActive: isActive,
                            action: { pro.setManualWhiteBalance(kelvin: preset.kelvin, tint: 0) }
                        )
                    }
                }
            }
        }
    }

    // MARK: - 5B. Film Simulation & Recipe Fine-Tuning Panel (62 Presets + 8 Trục Tinh Chỉnh GPU)
    private var filmPanel: some View {
        VStack(spacing: 7) {
            if viewModel.selectedPhotoFormat == .dng {
                HStack(spacing: 8) {
                    Text("File RAW DNG giữ màu cảm biến nguyên bản.")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                        .lineLimit(2)
                    Spacer()
                    presetChip(label: "Đổi HEIF", isActive: true) {
                        viewModel.selectedPhotoFormat = .heif
                    }
                }
                .padding(.vertical, 4)
            } else {
                // Chuyển nhanh giữa Chọn Preset và Tinh chỉnh công thức
                HStack(spacing: 6) {
                    HStack(spacing: 3) {
                        ForEach(FilmSubMode.allCases, id: \.self) { mode in
                            let active = filmSubMode == mode
                            Button(action: {
                                HapticFeedbackService.shared.triggerSelectionChange()
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    filmSubMode = mode
                                    if mode == .tune && selectedTuningAxis == .intensity && !viewModel.isFilmSimulationActive {
                                        selectedTuningAxis = .contrast
                                    }
                                }
                            }) {
                                Text(mode.rawValue)
                                    .font(.system(size: 9.5, weight: active ? .bold : .medium, design: .rounded))
                                    .foregroundColor(active ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule()
                                            .fill(active ? AlignTheme.studioActivePillFill : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(
                        Capsule()
                            .fill(Color.white.opacity(0.08))
                    )

                    Spacer()

                    if filmSubMode == .tune && !viewModel.filmTuning.isIdentity {
                        Button(action: {
                            viewModel.resetFilmTuning()
                        }) {
                            Text("Đặt lại")
                                .font(.system(size: 9.2, weight: .semibold, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule()
                                        .fill(Color.white.opacity(0.10))
                                )
                        }
                        .buttonStyle(.plain)
                    } else if filmSubMode == .preset && viewModel.isFilmSimulationActive {
                        Text("\(Int(round(viewModel.filmSimulationIntensity * 100)))%")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                    }
                }

                if filmSubMode == .preset {
                    // Dải chọn nhóm máy phim
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(FilmPresetCategory.allCases) { category in
                                let isSelected = viewModel.selectedFilmCategory == category
                                presetChip(
                                    label: category.displayName,
                                    isActive: isSelected,
                                    action: { viewModel.selectFilmCategory(category) }
                                )
                            }
                        }
                    }

                    // Dải chọn từng Preset màu phim
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            presetChip(
                                label: "Tắt màu",
                                isActive: !viewModel.isFilmSimulationActive,
                                action: { viewModel.disableFilmSimulation() }
                            )

                            ForEach(viewModel.selectedFilmCategory.presets) { preset in
                                let isSelected = viewModel.isFilmSimulationActive && viewModel.selectedFilmPreset == preset
                                presetChip(
                                    label: preset.shortTitle,
                                    isActive: isSelected,
                                    action: { viewModel.selectPreset(preset) }
                                )
                            }
                        }
                    }
                } else {
                    // Tinh chỉnh 8 trục giả lập thời gian thực bằng thước xúc giác 60 FPS
                    let availableAxes: [FilmTuningAxis] = viewModel.isFilmSimulationActive
                        ? FilmTuningAxis.allCases
                        : FilmTuningAxis.allCases.filter { $0 != .intensity }
                    let currentAxis = availableAxes.contains(selectedTuningAxis) ? selectedTuningAxis : .contrast

                    HStack(spacing: 6) {
                        Text(currentAxis.rawValue)
                            .font(.system(size: 10.0, weight: .semibold, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkSecondary)
                        Spacer()
                        Text(currentAxis.displayValue(intensity: viewModel.filmSimulationIntensity, tuning: viewModel.filmTuning))
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                    }

                    ProPrecisionRulerDial(
                        normalizedValue: currentAxis.normalizedValue(intensity: viewModel.filmSimulationIntensity, tuning: viewModel.filmTuning),
                        tickCount: 31,
                        majorEvery: 5,
                        centerHighlight: currentAxis.isBipolar,
                        onChanged: { newNorm in
                            currentAxis.applyNormalized(newNorm, to: viewModel)
                        }
                    )

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(availableAxes) { axis in
                                let isSelected = (axis == currentAxis)
                                let isEdited = axis.isModified(
                                    intensity: viewModel.filmSimulationIntensity,
                                    tuning: viewModel.filmTuning,
                                    isFilmActive: viewModel.isFilmSimulationActive
                                )
                                Button(action: {
                                    HapticFeedbackService.shared.triggerSelectionChange()
                                    selectedTuningAxis = axis
                                }) {
                                    HStack(spacing: 3.5) {
                                        if isEdited {
                                            Circle()
                                                .fill(isSelected ? AlignTheme.studioActivePillInk : Color.white.opacity(0.90))
                                                .frame(width: 4, height: 4)
                                        }
                                        Text(axis.rawValue)
                                            .font(.system(size: 9.5, weight: isSelected ? .bold : .medium, design: .rounded))
                                    }
                                    .foregroundColor(isSelected ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary.opacity(0.84))
                                    .padding(.horizontal, 8.5)
                                    .padding(.vertical, 4.5)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? AlignTheme.studioActivePillFill : Color.white.opacity(0.08))
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 5. Manual Focus + AF Range Panel
    private var focusPanel: some View {
        VStack(spacing: 7) {
            if pro.isManualFocusSupported {
                let activePos = Double(pro.isAutoFocus ? pro.measuredLiveLensPosition : pro.currentLensPosition)
                ProPrecisionRulerDial(
                    normalizedValue: max(0, min(1, activePos)),
                    tickCount: 31,
                    majorEvery: 5,
                    centerHighlight: false,
                    onChanged: { newNorm in
                        pro.setManualFocus(Float(newNorm))
                    }
                )
            } else {
                unsupportedNotice("Camera hiện tại không hỗ trợ kéo nét thủ công (ống kính lấy nét cố định).")
            }

            if pro.isManualFocusSupported {
                HStack(spacing: 5) {
                    ForEach(Self.focusStops) { stop in
                        let isActive = !pro.isAutoFocus && abs(pro.currentLensPosition - stop.val) < 0.06
                        presetChip(
                            label: stop.label,
                            isActive: isActive,
                            action: { pro.setManualFocus(stop.val) }
                        )
                    }
                    Spacer(minLength: 0)
                }
            }

            // Vùng lấy nét tự động (Apple AutoFocusRangeRestriction: Toàn dải / Gần / Xa)
            if pro.isAFRangeSupported {
                HStack(spacing: 6) {
                    Text("Vùng AF")
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkSecondary)

                    Spacer()

                    ForEach(ProPhotoAFRangeMode.allCases) { mode in
                        let isActive = pro.isAutoFocus && pro.afRangeMode == mode
                        presetChip(
                            label: mode.shortLabel,
                            isActive: isActive,
                            action: { pro.setAFRangeMode(mode) }
                        )
                    }
                }
            }
        }
    }

    // MARK: - 6. Apple Pro Hardware Assists Panel
    private var hardwarePanel: some View {
        let formatLabel = viewModel.activePhotoFormatBadge
        let supportsHighResInActiveFormat = (viewModel.selectedPhotoFormat != .dng || viewModel.activeRAWCaptureTier.supportsHighRes48MPDNG) && pro.maxPhotoMegapixels > 12
        let highResLabel = (viewModel.isSuperResolutionRAWEnabled && supportsHighResInActiveFormat) ? "\(pro.maxPhotoMegapixels)MP" : "12MP"

        let safeTorch = pro.torchLevel.isFinite ? max(0, min(1, pro.torchLevel)) : 0
        let torchText: String = safeTorch < 0.05
            ? "Tắt"
            : "\(Int((safeTorch * 100).rounded()))%"

        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            hardwareTile(
                icon: "doc.plaintext",
                title: "Định dạng",
                value: formatLabel,
                isActive: viewModel.selectedPhotoFormat == .dng,
                isSupported: true,
                action: {
                    viewModel.attemptFeature(.photoFormat) {
                        viewModel.togglePhotoFormat()
                    }
                }
            )

            hardwareTile(
                icon: "camera.metering.matrix",
                title: "Phân giải cao",
                value: highResLabel,
                isActive: viewModel.isSuperResolutionRAWEnabled && supportsHighResInActiveFormat,
                isSupported: supportsHighResInActiveFormat,
                action: {
                    HapticFeedbackService.shared.triggerSelectionChange()
                    if supportsHighResInActiveFormat {
                        viewModel.isSuperResolutionRAWEnabled.toggle()
                    } else if viewModel.selectedPhotoFormat == .dng && pro.maxPhotoMegapixels > 12 {
                        viewModel.showHUDNotice("Bayer RAW giới hạn 12MP bởi phần cứng Apple — 48MP khả dụng trên HEIF / ProRAW")
                    }
                }
            )

            hardwareTile(
                icon: "moon.stars",
                title: "Sáng đêm",
                value: pro.isLowLightBoostSupported ? (pro.isLowLightBoostPreferred ? "Tự động" : "Tắt") : "Không có",
                isActive: pro.isLowLightBoostSupported && pro.isLowLightBoostPreferred,
                isSupported: pro.isLowLightBoostSupported,
                action: {
                    HapticFeedbackService.shared.triggerSelectionChange()
                    pro.setLowLightBoostEnabled(!pro.isLowLightBoostPreferred)
                }
            )

            hardwareTile(
                icon: "perspective",
                title: "Chống méo",
                value: pro.isGeometricDistortionCorrectionSupported ? (pro.isGeometricDistortionCorrectionEnabled ? "Bật" : "Tắt") : "Không có",
                isActive: pro.isGeometricDistortionCorrectionSupported && pro.isGeometricDistortionCorrectionEnabled,
                isSupported: pro.isGeometricDistortionCorrectionSupported,
                action: {
                    HapticFeedbackService.shared.triggerSelectionChange()
                    pro.setGeometricDistortionCorrectionEnabled(!pro.isGeometricDistortionCorrectionEnabled)
                }
            )

            hardwareTile(
                icon: pro.torchLevel >= 0.05 ? "flashlight.on.fill" : "flashlight.off.fill",
                title: "Trợ sáng",
                value: pro.isTorchSupported ? torchText : "Không có",
                isActive: pro.torchLevel >= 0.05,
                isSupported: pro.isTorchSupported,
                action: {
                    HapticFeedbackService.shared.triggerSelectionChange()
                    pro.cycleTorchPreset()
                }
            )
        }
    }

    // MARK: - Subcomponents

    private func presetChip(label: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: {
            HapticFeedbackService.shared.triggerSelectionChange()
            action()
        }) {
            Text(label)
                .font(.system(size: 10.0, weight: isActive ? .bold : .medium, design: .monospaced))
                .foregroundColor(isActive ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary.opacity(0.84))
                .padding(.horizontal, 8.5)
                .padding(.vertical, 4.5)
                .background(
                    Capsule()
                        .fill(isActive ? AlignTheme.studioActivePillFill : Color.white.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
    }

    private func hardwareTile(
        icon: String,
        title: String,
        value: String,
        isActive: Bool,
        isSupported: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: {
            if isSupported {
                action()
            } else {
                HapticFeedbackService.shared.triggerError()
            }
        }) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(isActive && isSupported ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                    Spacer(minLength: 0)
                    Text(value)
                        .font(.system(size: 9.0, weight: .bold, design: .monospaced))
                        .foregroundColor(isActive && isSupported ? AlignTheme.studioInkPrimary : AlignTheme.studioInkPrimary.opacity(0.68))
                        .lineLimit(1)
                }

                Text(title)
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isActive && isSupported ? Color.white.opacity(0.15) : Color.white.opacity(0.06))
            )
            .opacity(isSupported ? 1.0 : 0.42)
        }
        .buttonStyle(.plain)
    }

    private func unsupportedNotice(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 11, weight: .regular))
            .foregroundColor(AlignTheme.studioInkSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
    }
}

// MARK: - Precision Horizontal Ruler Slider
struct ProPrecisionRulerDial: View {
    let normalizedValue: Double
    let tickCount: Int
    let majorEvery: Int
    var centerHighlight: Bool = false
    var accentHairline: LinearGradient? = nil
    var showsSteppers: Bool = true
    var height: CGFloat = 46
    var stepDelta: Double? = nil
    var onDoubleTapReset: (() -> Void)? = nil
    let onChanged: (Double) -> Void

    @State private var dragStartNorm: Double? = nil
    @State private var isDirectThumbGrab: Bool = false
    @State private var hasDragged: Bool = false
    @State private var lastHapticBucket: Int = -1
    @State private var isActivelyDragging: Bool = false

    private var clampedValue: Double {
        max(0.0, min(1.0, normalizedValue.isFinite ? normalizedValue : 0.5))
    }

    private func nudge(direction: Double) {
        let count = max(5, tickCount)
        let delta = stepDelta ?? (1.0 / Double(max(12, count - 1)))
        var next = max(0.0, min(1.0, clampedValue + direction * delta))
        if centerHighlight && abs(next - 0.5) < delta * 0.45 {
            next = 0.5
            HapticFeedbackService.shared.triggerLight()
        } else {
            HapticFeedbackService.shared.triggerSelectionChange()
        }
        onChanged(next)
    }

    var body: some View {
        HStack(spacing: 8) {
            if showsSteppers {
                stepperButton(systemName: "minus", accessibility: "Giảm một bước") {
                    nudge(direction: -1)
                }
            }

            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let totalH = max(24, geo.size.height)
                let trackH = min(34, max(22, totalH - 6))
                let trackY = (totalH - trackH) * 0.5
                let pad: CGFloat = 12
                let usableW = max(1, width - pad * 2)
                let clamped = clampedValue
                let count = max(5, tickCount)
                let thumbX = pad + CGFloat(clamped) * usableW

                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.075))
                        .frame(width: width, height: trackH)
                        .overlay(
                            Canvas { context, size in
                                let midX = size.width * 0.5
                                let curX = pad + CGFloat(clamped) * max(1, size.width - pad * 2)

                                if centerHighlight {
                                    let left = min(midX, curX)
                                    let fillW = abs(curX - midX)
                                    if fillW > 0.5 {
                                        let fillRect = CGRect(x: left, y: 0, width: fillW, height: size.height)
                                        context.fill(Path(fillRect), with: .color(Color.white.opacity(0.18)))
                                    }
                                } else if curX > 0.5 {
                                    let fillRect = CGRect(x: 0, y: 0, width: curX, height: size.height)
                                    context.fill(Path(fillRect), with: .color(Color.white.opacity(0.15)))
                                }

                                let majorStep = max(1, majorEvery)
                                let centerIdx = count / 2
                                let innerUsable = max(1, size.width - pad * 2)
                                let centerY = size.height * 0.5

                                for i in 0..<count {
                                    let t = CGFloat(i) / CGFloat(count - 1)
                                    let x = pad + t * innerUsable
                                    let isCenter = centerHighlight && (i == centerIdx)
                                    let isMajor = (i % majorStep == 0) || i == count - 1
                                    let tickH: CGFloat = isCenter ? min(size.height * 0.54, 16) : (isMajor ? min(size.height * 0.36, 11) : min(size.height * 0.22, 6.5))
                                    let tickW: CGFloat = isCenter ? 1.5 : (isMajor ? 1.1 : 0.85)
                                    let alpha: Double = isCenter ? 0.85 : (isMajor ? 0.45 : 0.20)
                                    let rect = CGRect(x: x - tickW * 0.5, y: centerY - tickH * 0.5, width: tickW, height: tickH)
                                    context.fill(Path(rect), with: .color(Color.white.opacity(alpha)))
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        )
                        .overlay(alignment: .bottom) {
                            if let hairline = accentHairline {
                                Capsule()
                                    .fill(hairline)
                                    .frame(height: 2.2)
                                    .padding(.horizontal, 10)
                                    .padding(.bottom, 1.5)
                            }
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.white.opacity(isActivelyDragging ? 0.22 : 0.10), lineWidth: 0.5)
                        )
                        .position(x: width * 0.5, y: trackY + trackH * 0.5)

                    Capsule()
                        .fill(Color.white)
                        .frame(
                            width: isActivelyDragging ? 5.0 : 3.8,
                            height: isActivelyDragging ? min(trackH - 2, 26) : min(trackH - 6, 22)
                        )
                        .shadow(color: Color.black.opacity(0.55), radius: 3, x: 0, y: 1)
                        .position(x: thumbX, y: trackY + trackH * 0.5)
                        .animation(.easeOut(duration: 0.12), value: isActivelyDragging)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            if dragStartNorm == nil {
                                dragStartNorm = clamped
                                isDirectThumbGrab = abs(gesture.startLocation.x - thumbX) <= 28
                                hasDragged = false
                                isActivelyDragging = true
                                lastHapticBucket = Int((clamped * Double(count - 1)).rounded())
                            }

                            if abs(gesture.translation.width) >= 2.5 || hasDragged {
                                hasDragged = true
                                let rawNorm: Double
                                if isDirectThumbGrab {
                                    rawNorm = Double(gesture.location.x - pad) / Double(usableW)
                                } else {
                                    let start = dragStartNorm ?? clamped
                                    rawNorm = start + Double(gesture.translation.width) / Double(usableW)
                                }
                                var nextNorm = max(0.0, min(1.0, rawNorm))
                                if centerHighlight && abs(nextNorm - 0.5) < 0.016 {
                                    nextNorm = 0.5
                                }

                                let bucket = Int((nextNorm * Double(count - 1)).rounded())
                                if bucket != lastHapticBucket {
                                    lastHapticBucket = bucket
                                    if centerHighlight && bucket == count / 2 {
                                        HapticFeedbackService.shared.triggerLight()
                                    } else {
                                        HapticFeedbackService.shared.triggerSelectionChange()
                                    }
                                }
                                onChanged(nextNorm)
                            }
                        }
                        .onEnded { gesture in
                            if !hasDragged && abs(gesture.translation.width) < 6 && abs(gesture.translation.height) < 12 {
                                var tappedNorm = max(0.0, min(1.0, Double(gesture.location.x - pad) / Double(usableW)))
                                if centerHighlight && abs(tappedNorm - 0.5) < 0.025 {
                                    tappedNorm = 0.5
                                    HapticFeedbackService.shared.triggerLight()
                                } else {
                                    HapticFeedbackService.shared.triggerSelectionChange()
                                }
                                onChanged(tappedNorm)
                            }
                            dragStartNorm = nil
                            isDirectThumbGrab = false
                            hasDragged = false
                            lastHapticBucket = -1
                            isActivelyDragging = false
                        }
                )
            }
            .frame(height: height)

            if showsSteppers {
                stepperButton(systemName: "plus", accessibility: "Tăng một bước") {
                    nudge(direction: 1)
                }
            }
        }
        .frame(height: height)
    }

    private func stepperButton(systemName: String, accessibility: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(AlignTheme.studioInkPrimary.opacity(0.88))
                .frame(width: 32, height: min(34, max(24, height - 6)))
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.5)
                        )
                )
                .frame(width: 36, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
    }
}

// MARK: - Pro Video Controls

public struct ProVideoModeToggleButton: View {
    @ObservedObject var viewModel: CameraViewModel

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        Button(action: {
            HapticFeedbackService.shared.triggerSelectionChange()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                viewModel.isProVideoModeEnabled.toggle()
            }
        }) {
            HStack(spacing: 4.5) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11.5, weight: .semibold))
                Text("PRO")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(0.5)
            }
            .foregroundColor(viewModel.isProVideoModeEnabled ? .black : .white)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                Capsule()
                    .fill(viewModel.isProVideoModeEnabled ? Color.white : Color(red: 0.08, green: 0.08, blue: 0.09).opacity(0.84))
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(viewModel.isProVideoModeEnabled ? 0.0 : 0.14), lineWidth: 0.5)
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(viewModel.isProVideoModeEnabled ? "Tắt điều khiển quay Video Pro" : "Mở điều khiển quay Video Pro")
    }
}

public struct ProVideoTelemetryHUDView: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject private var pro: ProVideoManualControlsService

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
        self._pro = ObservedObject(wrappedValue: viewModel.proVideoService)
    }

    private var formatTag: String {
        let opt = viewModel.selectedVideoFormatOption
        let res = opt.width >= 3840 ? "4K" : "1080"
        let fps = Int(round(opt.fps))
        let codec = viewModel.selectedVideoCodec == .hevc ? "HEVC" : "H264"
        return "\(res)·\(fps) \(codec)"
    }

    private var shutterLabel: String {
        let speed = pro.isAutoShutter ? pro.measuredLiveShutterSpeed : pro.currentShutterSpeed
        let denom = max(1, Int(round(speed.isFinite ? speed : 60)))
        return pro.isShutter180Locked ? "1/\(denom) 180°" : "1/\(denom)"
    }

    private var isoLabel: String {
        let iso = pro.isAutoISO ? pro.measuredLiveISO : pro.currentISO
        let safe = iso.isFinite ? Int(round(max(0, min(1_000_000, iso)))) : 100
        return "ISO \(safe)"
    }

    private var wbLabel: String {
        if pro.isAutoWB && !pro.isHardwareCustomWBSupported {
            return pro.isWhiteBalanceLocked ? "AWB-L" : "AWB"
        }
        let k = pro.isAutoWB ? pro.measuredLiveKelvin : pro.currentKelvin
        let safeK = k.isFinite ? max(2000, min(10000, k)) : 5600
        return "\(Int((safeK / 50.0).rounded() * 50))K"
    }

    private func openTab(_ tab: ProVideoParameterTab) {
        HapticFeedbackService.shared.triggerSelectionChange()
        withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
            if viewModel.isProVideoPanelExpanded && viewModel.selectedProTab == tab {
                viewModel.isProVideoPanelExpanded = false
            } else {
                viewModel.selectedProTab = tab
                viewModel.isProVideoPanelExpanded = true
            }
        }
    }

    public var body: some View {
        HStack(spacing: 8) {
            Button(action: {
                guard !viewModel.isRecordingVideo else { return }
                viewModel.attemptFeature(.videoQualityAndCodec) {
                    viewModel.toggleVideoFormat()
                }
            }) {
                Text(formatTag)
                    .font(.system(size: 10.0, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                    .frame(minHeight: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            divider

            Button(action: { openTab(.shutter) }) {
                Text(shutterLabel)
                    .font(.system(size: 10.8, weight: pro.isAutoShutter ? .medium : .bold, design: .monospaced))
                    .foregroundColor(pro.isAutoShutter ? AlignTheme.studioInkSecondary : .white)
                    .frame(minHeight: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: { openTab(.iso) }) {
                Text(isoLabel)
                    .font(.system(size: 10.8, weight: pro.isAutoISO ? .medium : .bold, design: .monospaced))
                    .foregroundColor(pro.isAutoISO ? AlignTheme.studioInkSecondary : .white)
                    .frame(minHeight: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: { openTab(.wb) }) {
                Text(wbLabel)
                    .font(.system(size: 10.8, weight: pro.isAutoWB ? .medium : .bold, design: .monospaced))
                    .foregroundColor(pro.isAutoWB ? AlignTheme.studioInkSecondary : .white)
                    .frame(minHeight: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if pro.isExposureLocked {
                statusTag("AE-L")
            }
            if pro.isFocusLocked {
                statusTag("AF-L")
            }

            if pro.hasAnyManualOverride {
                Button(action: {
                    HapticFeedbackService.shared.triggerLight()
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.84)) {
                        pro.resetToFullAuto()
                    }
                }) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10.0, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                        .frame(width: 30, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Đặt lại toàn bộ thông số Video Pro về Tự động")
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.76)
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(ProStudioCapsuleSurface(fillOpacity: 0.84))
        .padding(.horizontal, 8)
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 0.5, height: 12)
    }

    private func statusTag(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 9.0, weight: .bold, design: .monospaced))
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.16))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.6))
            )
    }
}

public struct ProVideoManualDeckView: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject private var pro: ProVideoManualControlsService
    @Namespace private var activeVideoBarNS

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
        self._pro = ObservedObject(wrappedValue: viewModel.proVideoService)
    }

    private static let orderedTabs: [ProVideoParameterTab] = [.aperture, .shutter, .iso, .wb, .focus]

    public var body: some View {
        VStack(spacing: 8) {
            if !viewModel.isProVideoPanelExpanded {
                ViewfinderZoomSelectorPill(viewModel: viewModel)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            VStack(spacing: 0) {
                if viewModel.isProVideoPanelExpanded {
                    ProVideoAdjustmentDrawer(viewModel: viewModel, pro: pro)
                        .transition(.opacity)

                    Rectangle()
                        .fill(Color.white.opacity(0.09))
                        .frame(height: 0.5)
                        .padding(.horizontal, 10)
                }

                HStack(spacing: 0) {
                    ForEach(Array(Self.orderedTabs.enumerated()), id: \.element.id) { idx, tab in
                        let isSelected = viewModel.isProVideoPanelExpanded && viewModel.selectedProTab == tab
                        let isManual = isTabOverridden(tab)

                        if idx > 0 {
                            Rectangle()
                                .fill(Color.white.opacity(0.07))
                                .frame(width: 0.5, height: 24)
                        }

                        Button(action: {
                            HapticFeedbackService.shared.triggerSelectionChange()
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                                if viewModel.isProVideoPanelExpanded && viewModel.selectedProTab == tab {
                                    viewModel.isProVideoPanelExpanded = false
                                } else {
                                    viewModel.selectedProTab = tab
                                    viewModel.isProVideoPanelExpanded = true
                                }
                            }
                        }) {
                            ZStack(alignment: .top) {
                                if isSelected {
                                    Capsule()
                                        .fill(Color.white)
                                        .frame(width: 24, height: 2.0)
                                        .matchedGeometryEffect(id: "proVideoTopIndicator", in: activeVideoBarNS)
                                        .padding(.top, 3)
                                }

                                VStack(spacing: 3) {
                                    HStack(spacing: 3) {
                                        Text(shortLabel(for: tab))
                                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                            .tracking(0.5)
                                            .foregroundColor(isSelected ? .white : AlignTheme.studioInkSecondary)

                                        if isManual {
                                            Circle()
                                                .fill(Color.white)
                                                .frame(width: 4, height: 4)
                                        }
                                    }

                                    Text(valueText(for: tab))
                                        .font(.system(size: 12.0, weight: (isManual || isSelected) ? .bold : .medium, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundColor(isSelected ? .white : (isManual ? .white : AlignTheme.studioInkPrimary.opacity(0.78)))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.70)
                                }
                                .padding(.top, 5)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(isSelected ? Color.white.opacity(0.10) : Color.clear)
                                    .padding(.vertical, 3)
                                    .padding(.horizontal, 2)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 0.5, height: 24)

                    Button(action: {
                        HapticFeedbackService.shared.triggerLight()
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            viewModel.isProVideoModeEnabled = false
                        }
                    }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(AlignTheme.studioInkSecondary)
                            .frame(width: 42, height: 52)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Đóng bảng quay Video Pro")
                }
                .padding(.horizontal, 4)
            }
            .background(ProStudioSurface(cornerRadius: 18, fillOpacity: viewModel.isProVideoPanelExpanded ? 0.92 : 0.88))
        }
        .padding(.horizontal, 8)
        .animation(.spring(response: 0.26, dampingFraction: 0.86), value: viewModel.isProVideoPanelExpanded)
        .animation(.spring(response: 0.22, dampingFraction: 0.86), value: viewModel.selectedProTab)
    }

    private func shortLabel(for tab: ProVideoParameterTab) -> String {
        switch tab {
        case .aperture: return "EV"
        case .shutter: return "SS"
        case .iso: return "ISO"
        case .wb: return "WB"
        case .focus: return "MF"
        }
    }

    private func isTabOverridden(_ tab: ProVideoParameterTab) -> Bool {
        switch tab {
        case .aperture: return abs(pro.currentEVBias) >= 0.05
        case .shutter: return !pro.isAutoShutter
        case .iso: return !pro.isAutoISO
        case .wb: return !pro.isAutoWB || pro.isWhiteBalanceLocked
        case .focus: return !pro.isAutoFocus || pro.isFocusLocked
        }
    }

    private func valueText(for tab: ProVideoParameterTab) -> String {
        switch tab {
        case .aperture:
            return ProPhotoManualControlsService.formatEV(pro.currentEVBias)
        case .shutter:
            let speed = pro.isAutoShutter ? pro.measuredLiveShutterSpeed : pro.currentShutterSpeed
            let denom = max(1, Int(round(speed.isFinite ? speed : 60)))
            return "1/\(denom)"
        case .iso:
            let iso = pro.isAutoISO ? pro.measuredLiveISO : pro.currentISO
            guard iso.isFinite else { return "--" }
            return "\(Int(round(max(0, min(1_000_000, iso)))))"
        case .wb:
            if pro.isAutoWB && !pro.isHardwareCustomWBSupported {
                return pro.isWhiteBalanceLocked ? "AWB-L" : "AWB"
            }
            let k = pro.isAutoWB ? pro.measuredLiveKelvin : pro.currentKelvin
            return ProPhotoManualControlsService.formatKelvinShort(k)
        case .focus:
            if pro.isFocusLocked { return "AF-L" }
            if pro.isAutoFocus { return "AF" }
            return pro.currentLensPosition >= 0.96 ? "∞" : String(format: "%.2f", pro.currentLensPosition)
        }
    }
}

private struct ProVideoAdjustmentDrawer: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject var pro: ProVideoManualControlsService
    @State private var wbAxis: VideoWBAxis = .kelvin

    private enum VideoWBAxis: String, CaseIterable {
        case kelvin = "Nhiệt độ"
        case tint = "Sắc độ"
    }

    private var activeFPS: Double {
        viewModel.selectedVideoFormatOption.fps
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(headerTitle)
                        .font(.system(size: 11.0, weight: .medium, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                        .lineLimit(1)

                    Text(headerValue)
                        .font(.system(size: 15.0, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(.white)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if viewModel.selectedProTab == .shutter && pro.isCustomExposureSupported {
                    headerTogglePill(label: "180°", isActive: pro.isShutter180Locked) {
                        if pro.isShutter180Locked {
                            pro.setAutoShutter(true)
                        } else {
                            pro.apply180DegreeShutter(forFPS: activeFPS)
                        }
                    }
                }

                if (viewModel.selectedProTab == .iso || viewModel.selectedProTab == .aperture) && pro.isExposureLockSupported {
                    headerTogglePill(label: "AE-L", isActive: pro.isExposureLocked) {
                        pro.toggleExposureLock()
                    }
                } else if viewModel.selectedProTab == .focus && pro.isFocusLockSupported {
                    headerTogglePill(label: "AF-L", isActive: pro.isFocusLocked) {
                        pro.toggleFocusLock()
                    }
                }

                headerTogglePill(label: autoLabelForActiveTab, isActive: isActiveTabAuto) {
                    toggleAutoForActiveTab()
                }

                Button(action: {
                    HapticFeedbackService.shared.triggerLight()
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        viewModel.isProVideoPanelExpanded = false
                    }
                }) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Thu gọn bảng chỉnh Video Pro")
            }

            switch viewModel.selectedProTab {
            case .aperture:
                videoEVPanel
            case .shutter:
                videoShutterPanel
            case .iso:
                videoISOPanel
            case .wb:
                videoWBPanel
            case .focus:
                videoFocusPullPanel
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private func headerTogglePill(label: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: {
            HapticFeedbackService.shared.triggerSelectionChange()
            action()
        }) {
            Text(label)
                .font(.system(size: 11.0, weight: .bold, design: .monospaced))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundColor(isActive ? .white : AlignTheme.studioInkSecondary)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    Capsule()
                        .fill(isActive ? Color.white.opacity(0.18) : Color.white.opacity(0.07))
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(isActive ? 0.65 : 0.08), lineWidth: isActive ? 1.0 : 0.5)
                        )
                )
                .frame(minHeight: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var headerTitle: String {
        switch viewModel.selectedProTab {
        case .aperture: return "Bù sáng EV"
        case .shutter: return "Tốc độ màn trập"
        case .iso: return "Độ nhạy ISO"
        case .wb: return "Cân bằng trắng"
        case .focus: return "Lấy nét thủ công"
        }
    }

    private var headerValue: String {
        switch viewModel.selectedProTab {
        case .aperture:
            return "\(ProPhotoManualControlsService.formatEV(pro.currentEVBias)) EV"
        case .shutter:
            let speed = pro.isAutoShutter ? pro.measuredLiveShutterSpeed : pro.currentShutterSpeed
            let denom = max(1, Int(round(speed.isFinite ? speed : 60)))
            return pro.isShutter180Locked ? "1/\(denom)s · 180°" : "1/\(denom)s"
        case .iso:
            let iso = pro.isAutoISO ? pro.measuredLiveISO : pro.currentISO
            let safe = iso.isFinite ? Int(round(max(0, min(1_000_000, iso)))) : 100
            return "ISO \(safe)"
        case .wb:
            let k = pro.isAutoWB ? pro.measuredLiveKelvin : pro.currentKelvin
            let t = pro.isAutoWB ? pro.measuredLiveTint : pro.currentTint
            let safeK = k.isFinite ? max(2000, min(10000, k)) : 5600
            let safeT = t.isFinite ? Int(round(max(-100, min(100, t)))) : 0
            let tStr = safeT == 0 ? "0" : String(format: "%+d", safeT)
            return "\(Int((safeK / 50.0).rounded() * 50))K · T\(tStr)"
        case .focus:
            if pro.isAutoFocus {
                return pro.isFocusLocked ? "AF-L" : "AF"
            }
            return pro.currentLensPosition >= 0.96 ? "∞" : String(format: "%.2f", pro.currentLensPosition)
        }
    }

    private var autoLabelForActiveTab: String {
        switch viewModel.selectedProTab {
        case .aperture: return "0 EV"
        case .shutter, .iso: return "AUTO"
        case .wb: return "AWB"
        case .focus: return "AF"
        }
    }

    private var isActiveTabAuto: Bool {
        switch viewModel.selectedProTab {
        case .aperture: return abs(pro.currentEVBias) < 0.05
        case .shutter: return pro.isAutoShutter
        case .iso: return pro.isAutoISO
        case .wb: return pro.isAutoWB && !pro.isWhiteBalanceLocked
        case .focus: return pro.isAutoFocus && !pro.isFocusLocked
        }
    }

    private func toggleAutoForActiveTab() {
        switch viewModel.selectedProTab {
        case .aperture: pro.setAutoEV(true)
        case .shutter: pro.setAutoShutter(!pro.isAutoShutter)
        case .iso: pro.setAutoISO(!pro.isAutoISO)
        case .wb: pro.setAutoWB(!isActiveTabAuto)
        case .focus: pro.setAutoFocus(!isActiveTabAuto)
        }
    }

    private var videoEVPanel: some View {
        VStack(spacing: 8) {
            let span = max(0.2, Double(pro.maxEVBias - pro.minEVBias))
            let norm = max(0, min(1, Double(pro.currentEVBias - pro.minEVBias) / span))
            ProPrecisionRulerDial(
                normalizedValue: norm,
                tickCount: 41,
                majorEvery: 5,
                centerHighlight: true,
                stepDelta: 0.1 / span,
                onChanged: { newNorm in
                    let raw = Double(pro.minEVBias) + newNorm * span
                    let stepped = (raw * 10.0).rounded() / 10.0
                    pro.setManualEVBias(Float(stepped))
                }
            )
            HStack(spacing: 6) {
                ForEach([-2.0, -1.0, 0.0, 1.0, 2.0], id: \.self) { stop in
                    let f = Float(stop)
                    if f >= pro.minEVBias - 0.05 && f <= pro.maxEVBias + 0.05 {
                        videoChip(
                            label: stop == 0 ? "0 EV" : String(format: "%+.0f", stop),
                            isActive: abs(pro.currentEVBias - f) < 0.08,
                            expand: true
                        ) {
                            pro.setManualEVBias(f)
                        }
                    }
                }
            }
        }
    }

    private var videoShutterPanel: some View {
        VStack(spacing: 8) {
            let lo = max(24.0, pro.minShutterSpeed)
            let hi = max(lo * 1.1, pro.maxShutterSpeed)
            let activeSpeed = pro.isAutoShutter ? pro.measuredLiveShutterSpeed : pro.currentShutterSpeed
            let logSpan = log2(hi / lo)
            let norm = logSpan > 0 ? max(0, min(1, log2(max(lo, min(hi, activeSpeed)) / lo) / logSpan)) : 0.25

            ProPrecisionRulerDial(
                normalizedValue: norm,
                tickCount: 37,
                majorEvery: 4,
                centerHighlight: false,
                stepDelta: (1.0 / 3.0) / max(1.0, logSpan),
                onChanged: { newNorm in
                    let speed = lo * pow(2.0, newNorm * logSpan)
                    if speed.isFinite {
                        pro.setManualShutterSpeed(speed.rounded())
                    }
                }
            )

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    let rec180 = pro.recommended180Shutter(forFPS: activeFPS)
                    ForEach(pro.supportedCinemaShutters, id: \.self) { stop in
                        let is180Match = abs(stop - rec180) <= 1.0
                        let isAct = !pro.isAutoShutter && abs(pro.currentShutterSpeed - stop) <= max(2, stop * 0.08)
                        videoChip(
                            label: is180Match ? "1/\(Int(stop))·180°" : "1/\(Int(stop))",
                            isActive: isAct
                        ) {
                            if is180Match {
                                pro.apply180DegreeShutter(forFPS: activeFPS)
                            } else {
                                pro.setManualShutterSpeed(stop)
                            }
                        }
                    }
                }
            }
        }
    }

    private var videoISOPanel: some View {
        VStack(spacing: 8) {
            let lo = max(25.0, Double(pro.minISO))
            let hi = max(lo * 1.1, Double(pro.maxISO))
            let activeISO = Double(pro.isAutoISO ? pro.measuredLiveISO : pro.currentISO)
            let logSpan = log2(hi / lo)
            let norm = logSpan > 0 ? max(0, min(1, log2(max(lo, min(hi, activeISO)) / lo) / logSpan)) : 0.0

            ProPrecisionRulerDial(
                normalizedValue: norm,
                tickCount: 37,
                majorEvery: 4,
                centerHighlight: false,
                stepDelta: (1.0 / 3.0) / max(1.0, logSpan),
                onChanged: { newNorm in
                    let target = lo * pow(2.0, newNorm * logSpan)
                    if target.isFinite {
                        pro.setManualISO(Float(target.rounded()))
                    }
                }
            )

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(pro.supportedCinemaISOs, id: \.self) { stop in
                        let isAct = !pro.isAutoISO && abs(pro.currentISO - stop) <= max(8, stop * 0.12)
                        videoChip(label: "\(Int(stop))", isActive: isAct) {
                            pro.setManualISO(stop)
                        }
                    }
                }
            }
        }
    }

    private var videoWBPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(VideoWBAxis.allCases, id: \.self) { axis in
                        let isSel = (wbAxis == axis)
                        Button(action: {
                            HapticFeedbackService.shared.triggerSelectionChange()
                            withAnimation(.easeInOut(duration: 0.16)) { wbAxis = axis }
                        }) {
                            Text(axis.rawValue)
                                .font(.system(size: 11.0, weight: isSel ? .semibold : .medium, design: .rounded))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundColor(isSel ? .white : AlignTheme.studioInkSecondary)
                                .padding(.horizontal, 12)
                                .frame(height: 28)
                                .background(
                                    Capsule()
                                        .fill(isSel ? Color.white.opacity(0.16) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color.white.opacity(0.06)))

                Spacer(minLength: 4)

                if pro.isWhiteBalanceLockSupported {
                    headerTogglePill(
                        label: pro.isWhiteBalanceLocked ? "AWB-L" : "Khóa AWB",
                        isActive: pro.isWhiteBalanceLocked
                    ) {
                        pro.toggleWhiteBalanceLock()
                    }
                }
            }

            if wbAxis == .kelvin {
                let activeK = Double(pro.isAutoWB ? pro.measuredLiveKelvin : pro.currentKelvin)
                let norm = max(0, min(1, (activeK - 2500.0) / 6500.0))
                ProPrecisionRulerDial(
                    normalizedValue: norm,
                    tickCount: 37,
                    majorEvery: 4,
                    centerHighlight: false,
                    accentHairline: LinearGradient(
                        colors: [
                            Color(red: 0.52, green: 0.74, blue: 0.98).opacity(0.68),
                            Color.white.opacity(0.28),
                            Color(red: 0.96, green: 0.68, blue: 0.34).opacity(0.68)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    stepDelta: 100.0 / 6500.0,
                    onChanged: { newNorm in
                        let k = ((2500.0 + newNorm * 6500.0) / 50.0).rounded() * 50.0
                        pro.setManualWhiteBalance(kelvin: Float(k))
                    }
                )
            } else {
                let activeT = Double(pro.isAutoWB ? pro.measuredLiveTint : pro.currentTint)
                let norm = max(0, min(1, (activeT + 50.0) / 100.0))
                ProPrecisionRulerDial(
                    normalizedValue: norm,
                    tickCount: 31,
                    majorEvery: 5,
                    centerHighlight: true,
                    accentHairline: LinearGradient(
                        colors: [
                            Color(red: 0.38, green: 0.84, blue: 0.56).opacity(0.58),
                            Color.white.opacity(0.25),
                            Color(red: 0.90, green: 0.44, blue: 0.76).opacity(0.58)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    stepDelta: 2.0 / 100.0,
                    onChanged: { newNorm in
                        let t = (-50.0 + newNorm * 100.0).rounded()
                        pro.setManualTint(abs(t) <= 1 ? 0 : Float(t))
                    }
                )
            }

            HStack(spacing: 6) {
                ForEach(ProVideoManualControlsService.standardWBPresets, id: \.kelvin) { preset in
                    let isAct = !pro.isAutoWB && abs(pro.currentKelvin - preset.kelvin) < 150
                    videoChip(label: preset.label, isActive: isAct, expand: true) {
                        pro.setManualWhiteBalance(kelvin: preset.kelvin, tint: 0)
                    }
                }
            }
        }
    }

    private var videoFocusPullPanel: some View {
        VStack(spacing: 8) {
            if pro.isManualFocusSupported {
                let activePos = Double(pro.isAutoFocus ? pro.measuredLiveLensPosition : pro.currentLensPosition)
                ProPrecisionRulerDial(
                    normalizedValue: max(0, min(1, activePos)),
                    tickCount: 41,
                    majorEvery: 5,
                    centerHighlight: false,
                    stepDelta: 0.02,
                    onChanged: { newNorm in
                        pro.setManualFocus(Float(newNorm))
                    }
                )

                HStack(spacing: 6) {
                    videoChip(
                        label: pro.focusPointA == nil ? "Đặt A" : String(format: "A %.2f", pro.focusPointA ?? 0),
                        isActive: pro.focusPointA != nil && abs(pro.currentLensPosition - (pro.focusPointA ?? -1)) < 0.03
                    ) {
                        if let ptA = pro.focusPointA, abs(pro.currentLensPosition - ptA) > 0.04 {
                            pro.rackFocus(to: ptA)
                        } else {
                            pro.markFocusPointA()
                        }
                    }
                    .onLongPressGesture(minimumDuration: 0.35) {
                        HapticFeedbackService.shared.triggerMedium()
                        pro.markFocusPointA()
                    }

                    videoChip(
                        label: pro.focusPointB == nil ? "Đặt B" : String(format: "B %.2f", pro.focusPointB ?? 1),
                        isActive: pro.focusPointB != nil && abs(pro.currentLensPosition - (pro.focusPointB ?? -1)) < 0.03
                    ) {
                        if let ptB = pro.focusPointB, abs(pro.currentLensPosition - ptB) > 0.04 {
                            pro.rackFocus(to: ptB)
                        } else {
                            pro.markFocusPointB()
                        }
                    }
                    .onLongPressGesture(minimumDuration: 0.35) {
                        HapticFeedbackService.shared.triggerMedium()
                        pro.markFocusPointB()
                    }

                    Spacer(minLength: 4)

                    Button(action: {
                        HapticFeedbackService.shared.triggerSelectionChange()
                        if pro.rackFocusDurationSeconds < 1.1 {
                            pro.rackFocusDurationSeconds = 1.6
                        } else if pro.rackFocusDurationSeconds < 2.2 {
                            pro.rackFocusDurationSeconds = 2.8
                        } else {
                            pro.rackFocusDurationSeconds = 0.8
                        }
                    }) {
                        Text(String(format: "%.1fs", pro.rackFocusDurationSeconds))
                            .font(.system(size: 11.0, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundColor(AlignTheme.studioInkSecondary)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                            .frame(minHeight: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if pro.focusPointA != nil || pro.focusPointB != nil {
                        Button(action: {
                            HapticFeedbackService.shared.triggerLight()
                            pro.focusPointA = nil
                            pro.focusPointB = nil
                        }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(AlignTheme.studioInkSecondary)
                                .frame(width: 30, height: 30)
                                .background(Circle().fill(Color.white.opacity(0.08)))
                                .frame(width: 36, height: 38)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text("Ống kính hiện tại không hỗ trợ kéo nét thủ công.")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            }
        }
    }

    private func videoChip(label: String, isActive: Bool, expand: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: {
            HapticFeedbackService.shared.triggerSelectionChange()
            action()
        }) {
            Text(label)
                .font(.system(size: 11.2, weight: isActive ? .bold : .medium, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .foregroundColor(isActive ? .black : AlignTheme.studioInkPrimary.opacity(0.86))
                .padding(.horizontal, expand ? 4 : 11)
                .frame(maxWidth: expand ? .infinity : nil)
                .frame(height: 32)
                .background(
                    Capsule()
                        .fill(isActive ? Color.white : Color.white.opacity(0.08))
                )
                .frame(minHeight: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
