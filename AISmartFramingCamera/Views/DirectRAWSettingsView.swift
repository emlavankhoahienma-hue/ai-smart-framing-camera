//
//  DirectRAWSettingsView.swift
//  AISmartFramingCamera
//
//  Clean Flat Dark Native Settings & LMC 8.4-Style XML Config Editor for Direct RAW.
//  Follows Align Studio's flat #000000 surface hierarchy, 1.5pt monoline icons, zero card clutter,
//  and real-time binding to every C++20 / Metal Bayer RAW pipeline parameter.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Monoline 1.5pt Bayer Sensor Grid Icon (Align Settings Style)

public struct AlignDirectRAWIcon: View {
    public let color: Color

    public init(color: Color) {
        self.color = color
    }

    public var body: some View {
        Canvas { ctx, size in
            let pad: CGFloat = 2.4
            let rect = CGRect(x: pad, y: pad, width: size.width - pad * 2, height: size.height - pad * 2)
            let outer = Path(roundedRect: rect, cornerRadius: 3.4)
            ctx.stroke(outer, with: .color(color), lineWidth: 1.45)

            // 2x2 Bayer CFA grid inside sensor frame
            var cross = Path()
            cross.move(to: CGPoint(x: rect.midX, y: rect.minY))
            cross.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            cross.move(to: CGPoint(x: rect.minX, y: rect.midY))
            cross.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            ctx.stroke(cross, with: .color(color.opacity(0.75)), lineWidth: 1.1)

            // Corner pixel dots denoting raw sensor mosaic
            let dotR: CGFloat = 1.15
            let pts: [CGPoint] = [
                CGPoint(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.25),
                CGPoint(x: rect.minX + rect.width * 0.75, y: rect.minY + rect.height * 0.75)
            ]
            for p in pts {
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - dotR, y: p.y - dotR, width: dotR * 2, height: dotR * 2)), with: .color(color))
            }
        }
    }
}

// MARK: - Direct RAW Config & Deep Tuning View

public struct DirectRAWSettingsView: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject private var store = DirectRAWConfigStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var draftConfig: DirectRAWConfig = DirectRAWConfigStore.shared.activeConfig
    @State private var hasUnsavedEdits: Bool = false
    @State private var expandedSection: ParameterSection? = .denoise
    @State private var isImportingXML: Bool = false
    @State private var isImportingLUT: Bool = false
    @State private var isShowingSaveAsAlert: Bool = false
    @State private var saveAsNameInput: String = ""
    @State private var exportedXMLURL: URL? = nil
    @State private var toastMessage: String? = nil

    private let canvasColor = Color.black
    private let surfaceColor = Color(white: 0.105)

    private enum ParameterSection: String, CaseIterable, Identifiable {
        case capture = "Thu RAW & Phơi sáng"
        case merge   = "Gộp khung DFT & Mô hình nhiễu"
        case denoise = "Khử nhiễu tách kênh (Luma / Chroma)"
        case sharpen = "Độ nét đa tần số & Chống Halo"
        case tone    = "Dải sáng cục bộ & Đường cong tông"
        case color   = "Màu sắc, Cân bằng trắng & LUT 3D"

        var id: String { rawValue }
    }

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
    }

    private var hardwareStatusLabel: String {
        if !viewModel.isDirectRAWEnabled {
            return "Đang tắt — app chạy luồng chụp mặc định"
        }
        switch viewModel.directRAWSessionStatus {
        case .activePureBayer(let lensName, let bayerFormat):
            return "\(lensName) · Bayer \(bayerFormat) thuần"
        case .fallbackStandard(let reason):
            return reason
        case .inactive:
            return "Sẵn sàng chuyển sang Bayer RAW khi chụp"
        }
    }

    private var cubeFileType: UTType {
        UTType(filenameExtension: "cube") ?? .plainText
    }

    public var body: some View {
        ZStack {
            canvasColor.ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar

                Divider()
                    .background(Color.white.opacity(0.08))

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        statusHeaderRow
                        sectionDivider
                        configLibrarySection
                        sectionDivider
                        parameterGroupsSection
                    }
                    .padding(.bottom, 40)
                }
            }

            if let msg = toastMessage {
                VStack {
                    Spacer()
                    ToastBanner(message: msg)
                        .padding(.bottom, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            store.reloadFromDisk()
            loadConfigIntoDraft(store.activeConfig)
        }
        .onChangeCompatible(of: toastMessage) { newMsg in
            guard let newMsg, !newMsg.isEmpty else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                withAnimation(.easeInOut(duration: 0.22)) {
                    if toastMessage == newMsg { toastMessage = nil }
                }
            }
        }
        .fileImporter(
            isPresented: $isImportingXML,
            allowedContentTypes: [.xml],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                do {
                    let imported = try store.importXMLFile(from: url)
                    loadConfigIntoDraft(imported)
                    toastMessage = "Đã nhập XML: \(imported.name)"
                } catch {
                    toastMessage = error.localizedDescription
                }
            case .failure(let error):
                toastMessage = "Lỗi chọn XML: \(error.localizedDescription)"
            }
        }
        .fileImporter(
            isPresented: $isImportingLUT,
            allowedContentTypes: [cubeFileType, .plainText, .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                do {
                    let name = try store.importCubeLUTFile(from: url)
                    draftConfig.color.lutFileName = name
                    if draftConfig.color.lutIntensity < 0.05 {
                        draftConfig.color.lutIntensity = 0.75
                    }
                    markEdited()
                    toastMessage = "Đã nhập LUT: \(name)"
                } catch {
                    toastMessage = "Lỗi nhập LUT: \(error.localizedDescription)"
                }
            case .failure(let error):
                toastMessage = "Lỗi chọn LUT: \(error.localizedDescription)"
            }
        }
        .alert("Lưu file Config XML", isPresented: $isShowingSaveAsAlert) {
            TextField("Tên cấu hình (vd: Nét ban ngày)", text: $saveAsNameInput)
            Button("Lưu") {
                var toSave = draftConfig
                let trimmed = saveAsNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    toSave.name = trimmed
                }
                toSave.isBuiltIn = false
                if toSave.id.hasPrefix("builtin.") {
                    toSave.id = "custom.\(UUID().uuidString.lowercased())"
                }
                let saved = store.saveEditedConfig(toSave)
                loadConfigIntoDraft(saved)
                toastMessage = "Đã lưu: \(saved.name).xml"
            }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text("Cấu hình được lưu dưới dạng tệp .xml chuẩn để dễ dàng chia sẻ hoặc nhập lại.")
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        ZStack {
            Text("Direct RAW")
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundColor(.white)

            HStack {
                AlignCircularBackButton {
                    dismiss()
                }
                Spacer()
                if let shareURL = exportedXMLURL {
                    ShareLink(item: shareURL) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.white.opacity(0.90))
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.white.opacity(0.10)))
                    }
                    .accessibilityLabel("Xuất file XML")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    // MARK: - Status Strip & Master Toggle

    private var statusHeaderRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                AlignDirectRAWIcon(color: .white.opacity(0.88))
                    .frame(width: 22, height: 22)

                Text("Kích hoạt Direct RAW")
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundColor(.white.opacity(0.92))

                Spacer(minLength: 10)

                Toggle("", isOn: $viewModel.isDirectRAWEnabled)
                    .labelsHidden()
                    .toggleStyle(AlignCleanToggleStyle())
            }
            .frame(minHeight: 50)

            Text(hardwareStatusLabel)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundColor(Color.white.opacity(0.46))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    // MARK: - XML Preset & Custom File Library

    private var configLibrarySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("File cấu hình XML")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(Color.white.opacity(0.44))
                Spacer()
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    isImportingXML = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 11.5, weight: .medium))
                        Text("Nhập XML")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundColor(.white.opacity(0.86))
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: 2) {
                ForEach(store.allConfigs) { cfg in
                    let isSelected = (store.activeConfigID == cfg.id)
                    HStack(spacing: 10) {
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            store.selectConfig(id: cfg.id)
                            loadConfigIntoDraft(cfg)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 15, weight: .regular))
                                    .foregroundColor(isSelected ? .white : Color.white.opacity(0.32))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(cfg.name)
                                        .font(.system(size: 14.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundColor(isSelected ? .white : Color.white.opacity(0.84))
                                        .lineLimit(1)
                                    if !cfg.notes.isEmpty {
                                        Text(cfg.notes)
                                            .font(.system(size: 11.5))
                                            .foregroundColor(Color.white.opacity(0.42))
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 6)
                                Text("\(cfg.capture.frameCount)F")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundColor(Color.white.opacity(0.44))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if !cfg.isBuiltIn {
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                store.deleteCustomConfig(id: cfg.id)
                                loadConfigIntoDraft(store.activeConfig)
                                toastMessage = "Đã xóa \(cfg.name)"
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(Color.white.opacity(0.46))
                                    .frame(width: 30, height: 30)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Xóa cấu hình \(cfg.name)")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? surfaceColor : Color.clear)
                    )
                }
            }

            // Action buttons for active config: Save / Save As / Duplicate / Reset
            HStack(spacing: 8) {
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    if draftConfig.isBuiltIn {
                        saveAsNameInput = "\(draftConfig.name) (Tùy chỉnh)"
                        isShowingSaveAsAlert = true
                    } else {
                        let saved = store.saveEditedConfig(draftConfig)
                        loadConfigIntoDraft(saved)
                        toastMessage = "Đã lưu \(saved.name).xml"
                    }
                } label: {
                    Text(hasUnsavedEdits ? "Lưu cấu hình" : "Lưu bản mới")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(hasUnsavedEdits ? .black : .white.opacity(0.86))
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(hasUnsavedEdits ? Color.white : Color.white.opacity(0.11))
                        )
                }
                .buttonStyle(.plain)

                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    saveAsNameInput = "\(draftConfig.name) Copy"
                    isShowingSaveAsAlert = true
                } label: {
                    Text("Nhân bản")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white.opacity(0.82))
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                        )
                }
                .buttonStyle(.plain)

                if hasUnsavedEdits {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        loadConfigIntoDraft(store.activeConfig)
                        toastMessage = "Đã hoàn tác thay đổi"
                    } label: {
                        Text("Hoàn tác")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white.opacity(0.68))
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.white.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - Deep Pipeline Parameter Sections

    private var parameterGroupsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Tinh chỉnh lõi thuật toán (Libpatcher)")
                .font(.system(size: 13, weight: .regular))
                .foregroundColor(Color.white.opacity(0.44))
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 6)

            ForEach(ParameterSection.allCases) { section in
                let isExpanded = (expandedSection == section)
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.easeInOut(duration: 0.20)) {
                            expandedSection = isExpanded ? nil : section
                        }
                    } label: {
                        HStack {
                            Text(section.rawValue)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundColor(.white.opacity(0.92))
                            Spacer()
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.white.opacity(0.42))
                        }
                        .padding(.horizontal, 20)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isExpanded {
                        sectionBody(for: section)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 14)
                    }

                    Rectangle()
                        .fill(Color.white.opacity(0.06))
                        .frame(height: 0.6)
                        .padding(.horizontal, 20)
                }
            }
        }
    }

    @ViewBuilder
    private func sectionBody(for section: ParameterSection) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            switch section {
            case .capture:
                intSliderRow(
                    title: "Số khung hình gộp (Burst)",
                    value: bindingInt(\.capture.frameCount),
                    range: 4...16,
                    unit: " khung"
                )
                floatSliderRow(
                    title: "Bù trừ bảo toàn vùng sáng (EV)",
                    value: bindingFloat(\.capture.exposureBiasEV),
                    range: -2.0...0.5,
                    step: 0.05,
                    format: "%+.2f EV"
                )
                floatSliderRow(
                    title: "Tốc độ màn trập sàn (cầm tay)",
                    value: Binding(
                        get: { Float(1.0 / max(1.0 / 2000.0, draftConfig.capture.minHandheldShutterSeconds)) },
                        set: { next in
                            draftConfig.capture.minHandheldShutterSeconds = 1.0 / Double(max(4.0, min(1000.0, next)))
                            markEdited()
                        }
                    ),
                    range: 4...500,
                    step: 2,
                    format: "1/%.0fs"
                )
                intSliderRow(
                    title: "Khung cứu cháy sáng (Highlight)",
                    value: bindingInt(\.capture.highlightRecoveryFrames),
                    range: 0...3,
                    unit: " khung"
                )
                HStack {
                    Text("Lưu kèm Linear DNG 16-bit đã gộp")
                        .font(.system(size: 13.5))
                        .foregroundColor(.white.opacity(0.84))
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { draftConfig.capture.saveMergedLinearDNG },
                        set: { v in draftConfig.capture.saveMergedLinearDNG = v; markEdited() }
                    ))
                    .labelsHidden()
                    .toggleStyle(AlignCleanToggleStyle())
                }

            case .merge:
                floatSliderRow(title: "Hệ số nhiễu Shot (Noise Alpha)", value: bindingFloat(\.merge.noiseModelAlphaScale), range: 0.25...3.0, step: 0.05, format: "%.2fx")
                floatSliderRow(title: "Hệ số nhiễu Read (Noise Beta)", value: bindingFloat(\.merge.noiseModelBetaScale), range: 0.25...3.0, step: 0.05, format: "%.2fx")
                floatSliderRow(title: "Cường độ gộp Wiener theo thời gian", value: bindingFloat(\.merge.temporalMergeStrength), range: 0.30...4.0, step: 0.05, format: "%.2f")
                floatSliderRow(title: "Độ gắt chống bóng ma (Ghosting)", value: bindingFloat(\.merge.ghostRejectionStrictness), range: 0.20...2.5, step: 0.05, format: "%.2f")
                floatSliderRow(title: "Tái tạo vi chi tiết đa khung (Sabre)", value: bindingFloat(\.merge.sabreDetailAccumulation), range: 0.0...1.0, step: 0.02, format: "%.2f")
                floatSliderRow(title: "Lọc không gian trong DFT (0 = thuần)", value: bindingFloat(\.merge.spatialPreMergeDenoise), range: 0.0...1.0, step: 0.02, format: "%.2f")

            case .denoise:
                floatSliderRow(title: "Khử nhiễu màu (Chroma)", value: bindingFloat(\.denoise.chromaDenoiseStrength), range: 0.0...1.5, step: 0.02, format: "%.2f")
                floatSliderRow(title: "Bán kính lọc nhiễu màu", value: bindingFloat(\.denoise.chromaDenoiseRadius), range: 1.0...4.0, step: 0.1, format: "%.1f px")
                floatSliderRow(title: "Khử nhiễu độ sáng (Luma — giữ thấp)", value: bindingFloat(\.denoise.lumaDenoiseStrength), range: 0.0...1.0, step: 0.02, format: "%.2f")
                floatSliderRow(title: "Bảo toàn cạnh sắc (Luma Edge)", value: bindingFloat(\.denoise.lumaEdgePreserve), range: 0.2...2.5, step: 0.05, format: "%.2f")
                floatSliderRow(title: "Giữ hạt mịn tự nhiên (Fine Grain)", value: bindingFloat(\.denoise.preserveFineGrain), range: 0.0...1.0, step: 0.02, format: "%.2f")

            case .sharpen:
                floatSliderRow(title: "Độ nét siêu mịn (Fine · 1px)", value: bindingFloat(\.sharpen.sharpnessFine), range: 0.0...2.0, step: 0.02, format: "%.2f")
                floatSliderRow(title: "Độ nét trung bình (Medium · 2–3px)", value: bindingFloat(\.sharpen.sharpnessMedium), range: 0.0...2.0, step: 0.02, format: "%.2f")
                floatSliderRow(title: "Tương phản vi mô (Micro-Contrast)", value: bindingFloat(\.sharpen.microContrast), range: 0.0...1.5, step: 0.02, format: "%.2f")
                floatSliderRow(title: "Ngưỡng lọc nhiễu vùng phẳng", value: bindingFloat(\.sharpen.sharpenNoiseThreshold), range: 0.0...0.06, step: 0.001, format: "%.3f")
                floatSliderRow(title: "Giới hạn chống viền trắng (Halo Clamp)", value: bindingFloat(\.sharpen.haloClampLimit), range: 0.005...0.12, step: 0.002, format: "%.3f")

            case .tone:
                floatSliderRow(title: "Kéo sáng vùng tối (Shadow Lift LTM)", value: bindingFloat(\.tone.shadowLift), range: 0.0...1.5, step: 0.02, format: "%.2f")
                floatSliderRow(title: "Nén vùng sáng cao (Highlight Roll-off)", value: bindingFloat(\.tone.highlightCompression), range: 0.0...1.5, step: 0.02, format: "%.2f")
                floatSliderRow(title: "Tương phản cục bộ (Laplacian LTM)", value: bindingFloat(\.tone.localContrast), range: 0.0...1.5, step: 0.02, format: "%.2f")
                floatSliderRow(title: "Điểm đen (Black Point)", value: bindingFloat(\.tone.blackPoint), range: -0.05...0.08, step: 0.002, format: "%+.3f")
                floatSliderRow(title: "Gamma trung tính (Midtone)", value: bindingFloat(\.tone.midtoneGamma), range: 0.75...1.35, step: 0.01, format: "%.2f")
                floatSliderRow(title: "Tone Curve · Vùng tối", value: bindingFloat(\.tone.curveShadows), range: -0.30...0.30, step: 0.01, format: "%+.2f")
                floatSliderRow(title: "Tone Curve · Tối sâu", value: bindingFloat(\.tone.curveDarks), range: -0.30...0.30, step: 0.01, format: "%+.2f")
                floatSliderRow(title: "Tone Curve · Trung tính", value: bindingFloat(\.tone.curveMidtones), range: -0.30...0.30, step: 0.01, format: "%+.2f")
                floatSliderRow(title: "Tone Curve · Vùng sáng", value: bindingFloat(\.tone.curveLights), range: -0.30...0.30, step: 0.01, format: "%+.2f")
                floatSliderRow(title: "Tone Curve · Vùng sáng cao", value: bindingFloat(\.tone.curveHighlights), range: -0.30...0.30, step: 0.01, format: "%+.2f")

            case .color:
                floatSliderRow(title: "Dịch nhiệt độ màu (WB Kelvin)", value: bindingFloat(\.color.wbTemperatureShift), range: -1500...1500, step: 25, format: "%+.0f K")
                floatSliderRow(title: "Sắc độ Xanh ↔ Hồng (WB Tint)", value: bindingFloat(\.color.wbTintShift), range: -50...50, step: 1, format: "%+.0f")
                floatSliderRow(title: "Độ bão hòa màu (Saturation)", value: bindingFloat(\.color.saturation), range: 0.5...1.6, step: 0.02, format: "%.2f")
                floatSliderRow(title: "Độ tươi bảo vệ da (Vibrance)", value: bindingFloat(\.color.vibrance), range: -0.5...0.8, step: 0.02, format: "%+.2f")
                floatSliderRow(title: "Kênh Đỏ (CCM Red Gain)", value: bindingFloat(\.color.redGain), range: 0.80...1.20, step: 0.01, format: "%.2f")
                floatSliderRow(title: "Kênh Xanh lá (CCM Green Gain)", value: bindingFloat(\.color.greenGain), range: 0.80...1.20, step: 0.01, format: "%.2f")
                floatSliderRow(title: "Kênh Xanh dương (CCM Blue Gain)", value: bindingFloat(\.color.blueGain), range: 0.80...1.20, step: 0.01, format: "%.2f")

                // 3D .cube LUT Selection & Import
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Bảng màu 3D LUT (.cube)")
                            .font(.system(size: 13.5))
                            .foregroundColor(.white.opacity(0.84))
                        Spacer()
                        Button("Nhập .cube") {
                            UISelectionFeedbackGenerator().selectionChanged()
                            isImportingLUT = true
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.86))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                        .buttonStyle(.plain)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            lutChip(label: "Không dùng", fileName: "")
                            ForEach(store.availableLUTFiles, id: \.self) { lut in
                                lutChip(label: lut.replacingOccurrences(of: ".cube", with: ""), fileName: lut)
                            }
                        }
                    }

                    if !draftConfig.color.lutFileName.isEmpty {
                        floatSliderRow(
                            title: "Cường độ 3D LUT",
                            value: bindingFloat(\.color.lutIntensity),
                            range: 0.0...1.0,
                            step: 0.02,
                            format: "%.2f"
                        )
                    }
                }
            }
        }
    }

    private func lutChip(label: String, fileName: String) -> some View {
        let isPicked = (draftConfig.color.lutFileName == fileName)
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            draftConfig.color.lutFileName = fileName
            if fileName.isEmpty {
                draftConfig.color.lutIntensity = 0.0
            } else if draftConfig.color.lutIntensity < 0.05 {
                draftConfig.color.lutIntensity = 0.75
            }
            markEdited()
        } label: {
            Text(label)
                .font(.system(size: 12, weight: isPicked ? .semibold : .regular))
                .foregroundColor(isPicked ? .black : .white.opacity(0.76))
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isPicked ? Color.white : Color.white.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Clean Flat Slider Primitives

    private func floatSliderRow(
        title: String,
        value: Binding<Float>,
        range: ClosedRange<Float>,
        step: Float,
        format: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.80))
                Spacer(minLength: 8)
                Text(String(format: format, locale: Locale(identifier: "en_US_POSIX"), value.wrappedValue))
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.92))
            }
            Slider(value: value, in: range, step: step)
                .tint(.white)
        }
    }

    private func intSliderRow(
        title: String,
        value: Binding<Int>,
        range: ClosedRange<Int>,
        unit: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.80))
                Spacer(minLength: 8)
                Text("\(value.wrappedValue)\(unit)")
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.92))
            }
            Slider(
                value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: { value.wrappedValue = Int($0.rounded()) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: 1.0
            )
            .tint(.white)
        }
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.6)
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
    }

    // MARK: - Draft State Helpers

    private func bindingFloat(_ keyPath: WritableKeyPath<DirectRAWConfig, Float>) -> Binding<Float> {
        Binding(
            get: { draftConfig[keyPath: keyPath] },
            set: { next in
                draftConfig[keyPath: keyPath] = next
                markEdited()
            }
        )
    }

    private func bindingInt(_ keyPath: WritableKeyPath<DirectRAWConfig, Int>) -> Binding<Int> {
        Binding(
            get: { draftConfig[keyPath: keyPath] },
            set: { next in
                draftConfig[keyPath: keyPath] = next
                markEdited()
            }
        )
    }

    private func markEdited() {
        draftConfig.clampAll()
        hasUnsavedEdits = (draftConfig != store.activeConfig)
        exportedXMLURL = store.exportTemporaryXMLFile(for: draftConfig)
    }

    private func loadConfigIntoDraft(_ config: DirectRAWConfig) {
        draftConfig = config
        hasUnsavedEdits = false
        exportedXMLURL = store.exportTemporaryXMLFile(for: config)
    }
}
