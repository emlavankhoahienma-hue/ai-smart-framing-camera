//
//  SettingsSheetView.swift
//  AISmartFramingCamera
//
//  Clean Flat Dark Native Settings Architecture (Zero Boxed Card Clutter, Zero Subtitle Bloat,
//  Bespoke 1.5pt Monoline Vector Icons, Dedicated Cloud AI Engine View, Redesigned Donate & About Align).
//

import SwiftUI
import UIKit
import PhotosUI

// MARK: - Settings Tab Compatibility Enum (Preserved for Snapshot Runner Compatibility)
public enum SettingsSheetTab: String, CaseIterable, Identifiable {
    case capture = "Chụp"
    case ai = "Bố cục"
    case advanced = "Nâng cao"

    public var id: String { rawValue }
    public var shortTitle: String { rawValue }
}

// MARK: - Main Settings View (Single Flat Clean Dark List)
public struct SettingsSheetView: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject private var geminiService = GeminiService.shared
    @ObservedObject private var directRAWStore = DirectRAWConfigStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var isMasterExpanded: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var isIOS17LiquidGlassEnabled: Bool = LiquidGlassRuntime.isIOS17EmulationPreferenceEnabled

    private let canvasColor = Color.black
    private let surfaceColor = Color(white: 0.105)
    private let presetDevices = ["ALIGN STUDIO", "IPHONE 16 PRO", "LEICA M11-P", "XIAOMI 15 ULTRA"]

    public init(viewModel: CameraViewModel, initialTab: SettingsSheetTab = .capture) {
        self.viewModel = viewModel
    }

    private var activeAIEngineSummary: String {
        viewModel.useGeminiForAnalysis ? geminiService.selectedProvider.shortBadge : "Trên máy"
    }

    private var activeCompositionRuleSummary: String {
        if viewModel.activeGuideline.isVisible {
            return viewModel.activeGuideline.shortLabel
        }
        switch viewModel.activeCompositionRule {
        case .ruleOfThirds: return "Quy tắc 1/3"
        case .goldenRatio: return "Tỷ lệ vàng"
        case .goldenSpiral: return "Xoắn ốc"
        case .centerSymmetry: return "Tâm đối xứng"
        case .leadingLines: return "Đường dẫn"
        case .diagonal: return "Đường chéo"
        case .frameInFrame: return "Khung lồng"
        case .negativeSpace: return "Không gian âm"
        case .lookingRoom: return "Hướng nhìn"
        case .dynamicAI: return "AI Tự động"
        }
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                canvasColor.ignoresSafeArea()

                VStack(spacing: 0) {
                    // Clean Header Bar (Circular Back/Close Button + Centered Title)
                    ZStack {
                        Text("Cài đặt")
                            .font(.system(size: 16.5, weight: .semibold))
                            .foregroundColor(.white)

                        HStack {
                            AlignCircularBackButton {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                dismiss()
                            }
                            .accessibilityLabel("Đóng cài đặt")
                            Spacer()
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 8)

                    Divider()
                        .background(Color.white.opacity(0.08))

                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            // MARK: Group 1 — Máy ảnh
                            sectionHeader("Máy ảnh")

                            flatToggleRow(title: "Direct RAW", isOn: $viewModel.isDirectRAWEnabled) {
                                AlignDirectRAWIcon(color: .white.opacity(0.88))
                            }

                            if viewModel.isDirectRAWEnabled {
                                NavigationLink(destination: DirectRAWSettingsView(viewModel: viewModel)) {
                                    flatNavRowContent(title: "Cấu hình Direct RAW", trailingValue: directRAWStore.activeConfig.name) {
                                        Image(systemName: "slider.horizontal.3")
                                            .font(.system(size: 15, weight: .regular))
                                            .foregroundColor(.white.opacity(0.84))
                                    }
                                }
                                .buttonStyle(.plain)
                            }

                            flatToggleRow(title: "Lưu kèm ảnh gốc", isOn: $viewModel.isSaveOriginalPhotoEnabled) {
                                AlignSaveOriginalIcon(color: .white.opacity(0.88))
                            }

                            flatToggleRow(title: "Làm nét ảnh", isOn: $viewModel.isAISharpenEnabled) {
                                AlignOpticalSharpenIcon(color: .white.opacity(0.88))
                            }

                            if viewModel.isAISharpenEnabled && !geminiService.hasImageEditProviderKey {
                                NavigationLink(destination: AIEngineSettingsView(viewModel: viewModel)) {
                                    HStack(spacing: 8) {
                                        Text("Cần thêm khóa Pollinations hoặc Gemini trong Động cơ AI")
                                            .font(.system(size: 12.5, weight: .regular))
                                            .foregroundColor(Color.white.opacity(0.48))
                                            .lineLimit(1)
                                        Spacer()
                                        AlignCleanChevron(color: Color.white.opacity(0.36))
                                    }
                                    .padding(.leading, 56)
                                    .padding(.trailing, 20)
                                    .padding(.bottom, 10)
                                }
                                .buttonStyle(.plain)
                            }

                            flatToggleRow(title: "Khung nhận diện chủ thể", isOn: $viewModel.showDetectionBoxes) {
                                AlignSubjectBoxIcon(color: .white.opacity(0.88))
                            }

                            if !LiquidGlassRuntime.usesNativeIOS26LiquidGlass {
                                flatToggleRow(
                                    title: "Kính lỏng (Thanh chế độ)",
                                    isOn: Binding(
                                        get: { isIOS17LiquidGlassEnabled },
                                        set: { next in
                                            isIOS17LiquidGlassEnabled = next
                                            LiquidGlassRuntime.isIOS17EmulationPreferenceEnabled = next
                                        }
                                    )
                                ) {
                                    Image(systemName: "drop")
                                        .font(.system(size: 16, weight: .regular))
                                        .foregroundColor(.white.opacity(0.88))
                                }
                            }

                            masterFrameRowBlock

                            sectionDivider

                            // MARK: Group 2 — Bố cục & AI
                            sectionHeader("Bố cục & AI")

                            NavigationLink(destination: CompositionGuidelinesPickerView(viewModel: viewModel, initialTab: .guidelines)) {
                                flatNavRowContent(title: "Bố cục & Khung ngắm", trailingValue: activeCompositionRuleSummary) {
                                    AlignCompositionRuleIcon(color: .white.opacity(0.88))
                                }
                            }
                            .buttonStyle(.plain)

                            flatToggleRow(title: "AI Compose 2 Beta", isOn: $viewModel.isAIComposeV2BetaEnabled) {
                                AlignAIEngineIcon(color: .white.opacity(0.88))
                            }

                            if viewModel.isAIComposeV2BetaEnabled {
                                NavigationLink(destination: AIComposeV2SettingsView(viewModel: viewModel)) {
                                    flatNavRowContent(title: "Cấu hình AI Compose 2", trailingValue: viewModel.aiComposeV2ConfigSummary) {
                                        Image(systemName: "slider.horizontal.3")
                                            .font(.system(size: 15, weight: .regular))
                                            .foregroundColor(.white.opacity(0.84))
                                    }
                                }
                                .buttonStyle(.plain)
                            }

                            flatToggleRow(title: "Tự động chụp khi đúng bố cục", isOn: $viewModel.isAutoCaptureOnAlignEnabled) {
                                AlignAutoCaptureIcon(color: .white.opacity(0.88))
                            }

                            flatToggleRow(title: "Hiển thị tia hướng dẫn", isOn: $viewModel.isGuidanceRayEnabled) {
                                AlignGuidanceRayIcon(color: .white.opacity(0.88))
                            }

                            NavigationLink(destination: AIEngineSettingsView(viewModel: viewModel)) {
                                flatNavRowContent(title: "Động cơ AI", trailingValue: activeAIEngineSummary) {
                                    AlignAIEngineIcon(color: .white.opacity(0.88))
                                }
                            }
                            .buttonStyle(.plain)

                            sectionDivider

                            // MARK: Group 3 — Dịch vụ
                            sectionHeader("Dịch vụ")

                            NavigationLink(destination: FeedbackView()) {
                                flatNavRowContent(title: "Góp ý & Hỗ trợ") {
                                    AlignFeedbackIcon(color: .white.opacity(0.88))
                                }
                            }
                            .buttonStyle(.plain)

                            NavigationLink(destination: SupportDeveloperView()) {
                                flatNavRowContent(title: "Ủng hộ tác giả") {
                                    AlignDonateCupIcon(color: .white.opacity(0.88))
                                }
                            }
                            .buttonStyle(.plain)

                            NavigationLink(destination: AboutAlignView()) {
                                flatNavRowContent(title: "About Align") {
                                    AlignAboutIcon(color: .white.opacity(0.88))
                                }
                            }
                            .buttonStyle(.plain)

                            NavigationLink(destination: LiquidGlassDiagnosticsView()) {
                                flatNavRowContent(
                                    title: "Chẩn đoán Liquid Glass",
                                    trailingValue: LiquidGlassDiagnostics.shared.isEnabled ? "Đang ghi" : "Tắt"
                                ) {
                                    Image(systemName: "waveform.path.ecg")
                                        .font(.system(size: 15, weight: .regular))
                                        .foregroundColor(.white.opacity(0.84))
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.bottom, 36)
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .preferredColorScheme(.dark)
        }
    }

    // MARK: - Section & Flat Row Primitives (Zero Subtitles, Zero Boxed Cards)

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .regular))
            .foregroundColor(Color.white.opacity(0.42))
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 6)
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.6)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
    }

    private func flatToggleRow<Icon: View>(
        title: String,
        isOn: Binding<Bool>,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        HStack(spacing: 14) {
            icon()
                .frame(width: 22, height: 22)

            Text(title)
                .font(.system(size: 15.5, weight: .regular))
                .foregroundColor(.white.opacity(0.92))
                .lineLimit(1)
                .layoutPriority(1)

            Spacer(minLength: 10)

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(AlignCleanToggleStyle())
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 54)
    }

    private func flatNavRowContent<Icon: View>(
        title: String,
        trailingValue: String? = nil,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        HStack(spacing: 14) {
            icon()
                .frame(width: 22, height: 22)

            Text(title)
                .font(.system(size: 15.5, weight: .regular))
                .foregroundColor(.white.opacity(0.92))
                .lineLimit(1)
                .layoutPriority(1)

            Spacer(minLength: 8)

            if let val = trailingValue, !val.isEmpty {
                Text(val)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(Color.white.opacity(0.44))
                    .lineLimit(1)
            }

            AlignCleanChevron(color: Color.white.opacity(0.45))
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
    }

    // MARK: - Collapsible Master Frame Row (Compact by Default -> Expand with Arrow Button)

    private var masterFrameRowBlock: some View {
        let hasCustomLogo = viewModel.masterWatermarkCustomLogoImage != nil
        let isCustomStyle = viewModel.masterWatermarkLogoStyle == .customImage

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                AlignMasterFrameIcon(color: .white.opacity(0.88))
                    .frame(width: 22, height: 22)

                Text("Khung Master")
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)

                Spacer(minLength: 6)

                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        isMasterExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(isMasterExpanded ? "Thu gọn" : "Mở rộng")
                            .font(.system(size: 12.5, weight: .medium))
                        Image(systemName: isMasterExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundColor(.white.opacity(0.76))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(
                        Capsule()
                            .fill(Color.white.opacity(0.08))
                    )
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isMasterExpanded ? "Thu gọn tùy biến Khung Master" : "Mở rộng tùy biến Khung Master")

                Toggle("", isOn: $viewModel.isMasterWatermarkEnabled)
                    .labelsHidden()
                    .toggleStyle(AlignCleanToggleStyle())
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 54)

            if isMasterExpanded {
                VStack(alignment: .leading, spacing: 14) {
                    // 1. Chữ ký
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Chữ ký")
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundColor(Color.white.opacity(0.46))

                        TextField(
                            "",
                            text: $viewModel.masterWatermarkDeviceName,
                            prompt: Text("Nhập chữ ký thiết bị...").foregroundColor(Color.white.opacity(0.30))
                        )
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.white.opacity(0.94))
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(surfaceColor)
                        )

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(presetDevices, id: \.self) { name in
                                    let isPicked = viewModel.masterWatermarkDeviceName == name
                                    Button {
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        viewModel.masterWatermarkDeviceName = name
                                    } label: {
                                        Text(name)
                                            .font(.system(size: 11, weight: isPicked ? .semibold : .regular))
                                            .padding(.horizontal, 10)
                                            .frame(height: 28)
                                            .background(
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .fill(isPicked ? Color.white : Color.white.opacity(0.07))
                                            )
                                            .foregroundColor(isPicked ? .black : .white.opacity(0.72))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    // 2. Logo (Real AppLogo asset)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Logo")
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundColor(Color.white.opacity(0.46))

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                appLogoChip
                                logoChip("Apple", style: .appleIcon, icon: "apple.logo")
                                logoChip("Ống kính", style: .aperturePro, icon: "camera.aperture")
                                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "photo")
                                            .font(.system(size: 11, weight: .regular))
                                        Text(hasCustomLogo ? "Ảnh riêng" : "Tự chọn")
                                            .font(.system(size: 12, weight: isCustomStyle ? .semibold : .regular))
                                    }
                                    .padding(.horizontal, 11)
                                    .frame(height: 32)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isCustomStyle ? Color.white : Color.white.opacity(0.07))
                                    )
                                    .foregroundColor(isCustomStyle ? .black : .white.opacity(0.78))
                                }
                                .onChangeCompatible(of: selectedPhotoItem) { item in
                                    guard let item else { return }
                                    Task { @MainActor in
                                        if let data = try? await item.loadTransferable(type: Data.self),
                                           let img = UIImage(data: data) {
                                            viewModel.setMasterWatermarkCustomLogo(img)
                                        }
                                    }
                                }
                                logoChip("Ẩn", style: .none, icon: "slash.circle")
                            }
                        }
                    }

                    // 3. Nền khung
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Nền khung")
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundColor(Color.white.opacity(0.46))

                        HStack(spacing: 4) {
                            themeSegment("Trắng Leica", theme: .white, dot: .white)
                            themeSegment("Đen Studio", theme: .black, dot: Color(white: 0.16))
                        }
                        .padding(3)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(surfaceColor)
                        )
                    }
                }
                .padding(.leading, 56)
                .padding(.trailing, 20)
                .padding(.top, 4)
                .padding(.bottom, 14)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var appLogoChip: some View {
        let isSelected = viewModel.masterWatermarkLogoStyle == .alignStudio
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            viewModel.masterWatermarkLogoStyle = .alignStudio
        } label: {
            HStack(spacing: 5) {
                Image("AppLogo")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 14, height: 14)
                    .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                Text("Align")
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
            }
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.white : Color.white.opacity(0.07))
            )
            .foregroundColor(isSelected ? .black : .white.opacity(0.78))
        }
        .buttonStyle(.plain)
    }

    private func logoChip(_ title: String, style: WatermarkLogoStyle, icon: String) -> some View {
        let isSelected = viewModel.masterWatermarkLogoStyle == style
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            viewModel.masterWatermarkLogoStyle = style
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .regular))
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
            }
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.white : Color.white.opacity(0.07))
            )
            .foregroundColor(isSelected ? .black : .white.opacity(0.78))
        }
        .buttonStyle(.plain)
    }

    private func themeSegment(_ title: String, theme: WatermarkTheme, dot: Color) -> some View {
        let isSelected = viewModel.masterWatermarkTheme == theme
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            viewModel.masterWatermarkTheme = theme
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(dot)
                    .overlay(Circle().stroke(Color.black.opacity(theme == .white ? 0.18 : 0), lineWidth: 0.6))
                    .overlay(Circle().stroke(Color.white.opacity(theme == .black ? 0.28 : 0), lineWidth: 0.6))
                    .frame(width: 10, height: 10)
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.white : Color.clear)
            )
            .foregroundColor(isSelected ? .black : .white.opacity(0.72))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - DEDICATED CLEAN AI ENGINE VIEW (Default: Google Gemini · Zero Bloat Banners)
public struct AIEngineSettingsView: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject private var geminiService = GeminiService.shared
    @ObservedObject private var directRAWStore = DirectRAWConfigStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var geminiKeyInput: String = ""
    @State private var isKeyVisible: Bool = false
    @State private var selectedModel: AIVisionModel = .gemini35FlashLiteDirect
    @State private var customModelInput: String = ""
    @State private var customEndpointInput: String = ""
    @State private var showCustomModelField: Bool = false
    @State private var isSyncingInputsFromProvider: Bool = false
    @State private var isTestingKey: Bool = false
    @State private var testResult: String? = nil
    @State private var showDeleteKeyConfirmation: Bool = false
    @State private var toastMessage: String? = nil

    private let canvasColor = Color.black
    private let surfaceColor = Color(white: 0.105)
    private let primaryProviders: [AICloudProvider] = [.googleGemini, .groq, .openRouter, .pollinations]
    private let commercialProviders: [AICloudProvider] = [.openAI, .anthropic, .deepSeek, .xAI, .custom]

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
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
                        engineModeSwitcher

                        if viewModel.useGeminiForAnalysis {
                            cloudConfigContent
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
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
            syncLocalInputsWithActiveProvider()
            if geminiService.hasAPIKey && geminiService.discoveredModels.isEmpty {
                Task { _ = await geminiService.fetchAvailableModels() }
            }
        }
        .confirmationDialog("Xóa khóa API?", isPresented: $showDeleteKeyConfirmation, titleVisibility: .visible) {
            Button("Xóa khóa API", role: .destructive) {
                geminiService.apiKey = ""
                geminiKeyInput = ""
                testResult = nil
                toastMessage = "Đã xóa khóa API"
            }
            Button("Hủy", role: .cancel) {}
        }
        .onChangeCompatible(of: toastMessage) { newMsg in
            guard let newMsg, !newMsg.isEmpty else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                withAnimation(.easeInOut(duration: 0.22)) {
                    if toastMessage == newMsg { toastMessage = nil }
                }
            }
        }
    }

    private var headerBar: some View {
        ZStack {
            Text("Động cơ AI")
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundColor(.white)

            HStack {
                AlignCircularBackButton {
                    dismiss()
                }
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var engineModeSwitcher: some View {
        HStack(spacing: 4) {
            modeSegment(title: "Trên máy", isSelected: !viewModel.useGeminiForAnalysis) {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                    viewModel.useGeminiForAnalysis = false
                }
            }
            modeSegment(title: "Cloud AI", isSelected: viewModel.useGeminiForAnalysis) {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                    viewModel.useGeminiForAnalysis = true
                }
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(surfaceColor)
        )
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
    }

    private var cloudConfigContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            hairline
            providerSection
            hairline
            apiKeySection
            hairline
            modelSection
            hairline
            diagnosticsSection
        }
    }

    private var providerSection: some View {
        let provider = geminiService.selectedProvider
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("Nhà cung cấp")
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundColor(.white.opacity(0.92))

                Spacer(minLength: 8)

                Menu {
                    Section("Phổ biến") {
                        ForEach(primaryProviders) { prov in
                            providerMenuButton(prov)
                        }
                    }
                    Section("Khác") {
                        ForEach(commercialProviders) { prov in
                            providerMenuButton(prov)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if geminiService.hasAPIKey {
                            Circle()
                                .fill(AlignTheme.studioPositive)
                                .frame(width: 6, height: 6)
                        }
                        Text(provider.shortBadge)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.white.opacity(0.88))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(0.45))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(
                        Capsule()
                            .fill(surfaceColor)
                    )
                }
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 54)

            if provider == .custom {
                TextField(
                    "",
                    text: $customEndpointInput,
                    prompt: Text("https://api.example.com/v1/chat/completions").foregroundColor(Color.white.opacity(0.30))
                )
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundColor(.white.opacity(0.92))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(surfaceColor)
                )
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .onChangeCompatible(of: customEndpointInput) { newVal in
                    guard !isSyncingInputsFromProvider else { return }
                    geminiService.customEndpointURL = newVal.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
    }

    private var apiKeySection: some View {
        let provider = geminiService.selectedProvider
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Khóa API")
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundColor(.white.opacity(0.92))

                Spacer()

                if geminiService.hasAPIKey {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(AlignTheme.studioPositive)
                            .frame(width: 5.5, height: 5.5)
                        Text("Đã lưu")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(AlignTheme.studioPositive)
                    }
                }
            }

            HStack(spacing: 8) {
                Group {
                    if isKeyVisible {
                        TextField(
                            "",
                            text: $geminiKeyInput,
                            prompt: Text(provider.keyPlaceholder).foregroundColor(Color.white.opacity(0.30))
                        )
                    } else {
                        SecureField(
                            "",
                            text: $geminiKeyInput,
                            prompt: Text(provider.keyPlaceholder).foregroundColor(Color.white.opacity(0.30))
                        )
                    }
                }
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(.white.opacity(0.94))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .submitLabel(.done)
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(surfaceColor)
                )
                .onChangeCompatible(of: geminiKeyInput) { newVal in
                    guard !isSyncingInputsFromProvider else { return }
                    applyEditedAPIKey(newVal, announceToast: false)
                }

                Button(action: pasteAPIKeyFromClipboard) {
                    Text("Dán")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white.opacity(0.90))
                        .padding(.horizontal, 12)
                        .frame(height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.white.opacity(0.09))
                        )
                }
                .buttonStyle(.plain)

                Button { isKeyVisible.toggle() } label: {
                    Image(systemName: isKeyVisible ? "eye.slash" : "eye")
                        .font(.system(size: 13.5))
                        .foregroundColor(.white.opacity(0.68))
                        .frame(width: 40, height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.white.opacity(0.07))
                        )
                }
                .buttonStyle(.plain)

                if geminiService.hasAPIKey {
                    Button { showDeleteKeyConfirmation = true } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13.5))
                            .foregroundColor(AlignTheme.studioRecordRed)
                            .frame(width: 40, height: 42)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(AlignTheme.studioRecordRed.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var modelSection: some View {
        let provider = geminiService.selectedProvider
        let curatedModels = AIVisionModel.models(for: provider)
        let apiModels = geminiService.discoveredModels
        let activeLabel = geminiService.customModelName.isEmpty ? selectedModel.shortName : geminiService.customModelName

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("Mô hình")
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundColor(.white.opacity(0.92))

                Spacer(minLength: 8)

                Menu {
                    Section("Đề xuất") {
                        ForEach(curatedModels) { model in
                            curatedModelButton(model)
                        }
                    }

                    if !apiModels.isEmpty {
                        Section("Từ API (\(apiModels.count))") {
                            ForEach(Array(apiModels.prefix(50)), id: \.self) { modelID in
                                apiModelButton(modelID)
                            }
                        }
                    }

                    Section {
                        Button {
                            Task {
                                let (_, msg) = await geminiService.fetchAvailableModels()
                                await MainActor.run { toastMessage = msg }
                            }
                        } label: {
                            Label("Đồng bộ danh sách từ API", systemImage: "arrow.triangle.2.circlepath")
                        }

                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showCustomModelField.toggle()
                            }
                        } label: {
                            Label(showCustomModelField ? "Ẩn mã tùy chỉnh" : "Nhập mã tùy chỉnh...", systemImage: "character.cursor.ibeam")
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if geminiService.isFetchingModels {
                            ProgressView()
                                .scaleEffect(0.65)
                                .tint(.white)
                        }
                        Text(activeLabel)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.88))
                            .lineLimit(1)
                            .frame(maxWidth: 165, alignment: .trailing)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(0.45))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(
                        Capsule()
                            .fill(surfaceColor)
                    )
                }
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 54)

            if showCustomModelField || !geminiService.customModelName.isEmpty {
                HStack(spacing: 6) {
                    TextField(
                        "",
                        text: $customModelInput,
                        prompt: Text("Nhập mã Model ID...").foregroundColor(Color.white.opacity(0.30))
                    )
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundColor(.white.opacity(0.92))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(surfaceColor)
                    )
                    .onChangeCompatible(of: customModelInput) { newVal in
                        guard !isSyncingInputsFromProvider else { return }
                        geminiService.customModelName = newVal.trimmingCharacters(in: .whitespacesAndNewlines)
                    }

                    if !customModelInput.isEmpty {
                        Button {
                            customModelInput = ""
                            geminiService.customModelName = ""
                            showCustomModelField = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundColor(.white.opacity(0.42))
                                .frame(width: 34, height: 40)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
        }
    }

    private func curatedModelButton(_ model: AIVisionModel) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            selectedModel = model
            geminiService.selectedModel = model
            geminiService.customModelName = ""
            customModelInput = ""
            showCustomModelField = false
        } label: {
            HStack {
                Text(model.displayName)
                if selectedModel == model && geminiService.customModelName.isEmpty {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private func apiModelButton(_ modelID: String) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            customModelInput = modelID
            geminiService.customModelName = modelID
            if let matched = AIVisionModel.allCases.first(where: { $0.rawValue == modelID }) {
                selectedModel = matched
                geminiService.selectedModel = matched
            }
        } label: {
            HStack {
                Text(modelID)
                if geminiService.activeModelID == modelID {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: runConnectionDiagnostics) {
                HStack(spacing: 8) {
                    if isTestingKey {
                        ProgressView()
                            .scaleEffect(0.76)
                            .tint(.black)
                    }
                    Text(isTestingKey ? "Đang kiểm tra..." : "Kiểm tra kết nối")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.black)

                    if !isTestingKey && geminiService.lastLatencyMs > 0 {
                        Text("· \(geminiService.lastLatencyMs)ms")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundColor(.black.opacity(0.65))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(red: 0.96, green: 0.95, blue: 0.80))
                )
            }
            .buttonStyle(.plain)
            .disabled(isTestingKey)

            if let res = testResult {
                let isSuccess = res.contains("thành công") || res.contains("✅")
                Text(res.replacingOccurrences(of: "✅ ", with: "").replacingOccurrences(of: "❌ ", with: ""))
                    .font(.system(size: 12.5))
                    .foregroundColor(isSuccess ? AlignTheme.studioPositive : AlignTheme.studioWarmNotice)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let cloudError = viewModel.geminiError, !cloudError.isEmpty {
                HStack(spacing: 6) {
                    Text(cloudError)
                        .font(.system(size: 12.5))
                        .foregroundColor(AlignTheme.studioWarmNotice)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Ẩn") { viewModel.geminiError = nil }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.60))
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 24)
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.6)
            .padding(.horizontal, 20)
    }

    private func modeSegment(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? .black : .white.opacity(0.62))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? Color.white : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func providerMenuButton(_ prov: AICloudProvider) -> some View {
        Button { selectProvider(prov) } label: {
            HStack {
                Text(prov.displayName)
                if geminiService.selectedProvider == prov {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private func selectProvider(_ provider: AICloudProvider) {
        UISelectionFeedbackGenerator().selectionChanged()
        isSyncingInputsFromProvider = true
        geminiService.activeProfileID = nil
        geminiService.selectedProvider = provider
        geminiKeyInput = geminiService.apiKey
        selectedModel = geminiService.selectedModel
        customModelInput = geminiService.customModelName
        customEndpointInput = geminiService.customEndpointURL
        testResult = nil
        DispatchQueue.main.async { self.isSyncingInputsFromProvider = false }
        if geminiService.hasAPIKey {
            Task { _ = await geminiService.fetchAvailableModels() }
        }
    }

    private func syncLocalInputsWithActiveProvider() {
        isSyncingInputsFromProvider = true
        geminiKeyInput = geminiService.apiKey
        selectedModel = geminiService.selectedModel
        customModelInput = geminiService.customModelName
        customEndpointInput = geminiService.customEndpointURL
        DispatchQueue.main.async { self.isSyncingInputsFromProvider = false }
    }

    private func applyEditedAPIKey(_ raw: String, announceToast: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           geminiService.selectedProvider != .custom,
           geminiService.selectedProvider != .pollinations,
           let detected = AICloudProvider.detectProvider(fromKey: trimmed),
           detected != geminiService.selectedProvider {
            isSyncingInputsFromProvider = true
            geminiService.selectedProvider = detected
            selectedModel = geminiService.selectedModel
            customModelInput = geminiService.customModelName
            customEndpointInput = geminiService.customEndpointURL
            DispatchQueue.main.async { self.isSyncingInputsFromProvider = false }
        }
        if geminiService.apiKey != trimmed {
            geminiService.apiKey = trimmed
        }
        if !trimmed.isEmpty {
            if !viewModel.useGeminiForAnalysis {
                viewModel.useGeminiForAnalysis = true
            }
            if announceToast {
                toastMessage = "Đã lưu khóa \(geminiService.selectedProvider.shortBadge)"
            }
        } else if announceToast {
            toastMessage = "Đã xóa khóa API"
        }
    }

    private func pasteAPIKeyFromClipboard() {
        guard let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !pasted.isEmpty else {
            toastMessage = "Bộ nhớ tạm đang trống"
            return
        }
        UISelectionFeedbackGenerator().selectionChanged()
        isSyncingInputsFromProvider = true
        geminiKeyInput = pasted
        applyEditedAPIKey(pasted, announceToast: true)
        selectedModel = geminiService.selectedModel
        testResult = nil
        DispatchQueue.main.async { self.isSyncingInputsFromProvider = false }
        Task { _ = await geminiService.fetchAvailableModels() }
    }

    private func runConnectionDiagnostics() {
        let trimmedKey = geminiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedKey != geminiService.apiKey {
            applyEditedAPIKey(trimmedKey, announceToast: false)
        }
        let trimmedModel = customModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedModel != geminiService.customModelName {
            geminiService.customModelName = trimmedModel
        }
        let trimmedURL = customEndpointInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedURL != geminiService.customEndpointURL {
            geminiService.customEndpointURL = trimmedURL
        }

        isTestingKey = true
        testResult = nil
        Task {
            let (ok, msg) = await geminiService.testAPIKey()
            await MainActor.run {
                isTestingKey = false
                testResult = msg
                if ok {
                    viewModel.geminiError = nil
                    if !viewModel.useGeminiForAnalysis {
                        viewModel.useGeminiForAnalysis = true
                    }
                }
            }
        }
    }
}

// MARK: - REDESIGNED SUPPORT DEVELOPER VIEW (Clean Matte Minimalist + Direct VietQR)
public struct SupportDeveloperView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var toastMessage: String? = nil
    @State private var qrReloadID = UUID()

    private let canvasColor = Color.black
    private let accountNumber = "0344197212"
    private let accountHolder = "TRAN VAN TRINH"
    private let vietQRURLString = "https://img.vietqr.io/image/mbbank-0344197212-compact2.png?amount=50000&addInfo=Donate%20Align%20Camera&accountName=TRAN%20VAN%20TRINH"

    public init() {}

    public var body: some View {
        ZStack {
            canvasColor.ignoresSafeArea()

            VStack(spacing: 0) {
                // Header
                ZStack {
                    Text("Ủng hộ tác giả")
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundColor(.white)

                    HStack {
                        AlignCircularBackButton {
                            dismiss()
                        }
                        Spacer()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 8)

                Divider()
                    .background(Color.white.opacity(0.08))

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 24) {
                        // Brand mark + 1 quiet honest line
                        VStack(spacing: 10) {
                            Image("AppLogo")
                                .resizable()
                                .scaledToFill()
                                .frame(width: 58, height: 58)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(Color.white.opacity(0.12), lineWidth: 0.6)
                                )

                            Text("Mời tác giả một ly cà phê")
                                .font(.system(size: 15, weight: .regular))
                                .foregroundColor(Color.white.opacity(0.68))
                        }
                        .padding(.top, 12)

                        // Direct Clean VietQR Frame
                        AsyncImage(url: URL(string: vietQRURLString)) { phase in
                            switch phase {
                            case .success(let image):
                                image
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: 230, maxHeight: 230)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            case .failure:
                                VStack(spacing: 10) {
                                    Image(systemName: "wifi.slash")
                                        .font(.system(size: 22, weight: .light))
                                        .foregroundColor(Color.white.opacity(0.45))
                                    Text("Không tải được mã QR")
                                        .font(.system(size: 13))
                                        .foregroundColor(Color.white.opacity(0.55))
                                    Button("Thử lại") {
                                        qrReloadID = UUID()
                                    }
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 16)
                                    .frame(height: 34)
                                    .background(Capsule().fill(Color.white.opacity(0.10)))
                                }
                                .frame(width: 230, height: 180)
                                .background(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(Color.white.opacity(0.05))
                                )
                            default:
                                ProgressView()
                                    .tint(.white)
                                    .frame(width: 230, height: 220)
                                    .background(
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .fill(Color.white.opacity(0.05))
                                    )
                            }
                        }
                        .id(qrReloadID)

                        // Flat Clean Bank Info Rows (Zero Card Boxing)
                        VStack(spacing: 0) {
                            detailDivider
                            bankRow(label: "Ngân hàng", value: "MB Bank")
                            detailDivider
                            bankRow(label: "Chủ tài khoản", value: accountHolder)
                            detailDivider

                            HStack {
                                Text("Số tài khoản")
                                    .font(.system(size: 14.5, weight: .regular))
                                    .foregroundColor(Color.white.opacity(0.52))

                                Spacer()

                                Text(accountNumber)
                                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.94))

                                Button {
                                    UIPasteboard.general.string = accountNumber
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    showToast("Đã sao chép STK: \(accountNumber)")
                                } label: {
                                    Text("Sao chép")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 12)
                                        .frame(height: 30)
                                        .background(
                                            Capsule()
                                                .fill(Color(red: 0.96, green: 0.95, blue: 0.80))
                                        )
                                }
                                .buttonStyle(.plain)
                                .padding(.leading, 10)
                            }
                            .padding(.horizontal, 20)
                            .frame(minHeight: 54)

                            detailDivider
                        }

                        Text("tranvantrinhhd@gmail.com")
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.32))
                            .padding(.top, 4)
                    }
                    .padding(.bottom, 32)
                }
            }

            if let msg = toastMessage {
                VStack {
                    Spacer()
                    ToastBanner(message: msg)
                        .padding(.bottom, 24)
                }
                .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var detailDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.6)
            .padding(.horizontal, 20)
    }

    private func bankRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 14.5, weight: .regular))
                .foregroundColor(Color.white.opacity(0.52))
            Spacer()
            Text(value)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundColor(.white.opacity(0.92))
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 52)
    }

    private func showToast(_ msg: String) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            toastMessage = msg
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            withAnimation(.easeInOut(duration: 0.22)) {
                if toastMessage == msg { toastMessage = nil }
            }
        }
    }
}

// MARK: - ABOUT ALIGN VIEW (Terms of Use · Privacy Policy · List of Third-Party SDKs)
public struct AboutAlignView: View {
    @Environment(\.dismiss) private var dismiss

    private let canvasColor = Color.black

    private var versionLabel: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "V \(short) (\(build))"
    }

    public init() {}

    public var body: some View {
        ZStack {
            canvasColor.ignoresSafeArea()

            VStack(spacing: 0) {
                ZStack {
                    Text("About Align")
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundColor(.white)

                    HStack {
                        AlignCircularBackButton {
                            dismiss()
                        }
                        Spacer()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 8)

                Divider()
                    .background(Color.white.opacity(0.08))

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        // Centered App Logo & Version (Matching Kapi Cam About layout)
                        VStack(spacing: 12) {
                            Image("AppLogo")
                                .resizable()
                                .scaledToFill()
                                .frame(width: 78, height: 78)
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .stroke(Color.white.opacity(0.14), lineWidth: 0.7)
                                )

                            VStack(spacing: 4) {
                                Text("Align")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundColor(.white)

                                Text(versionLabel)
                                    .font(.system(size: 13.5, weight: .regular))
                                    .foregroundColor(Color.white.opacity(0.45))
                            }
                        }
                        .padding(.top, 46)
                        .padding(.bottom, 44)

                        // Clean 3-Row Legal List
                        VStack(spacing: 0) {
                            NavigationLink(destination: AlignLegalDocumentView(kind: .termsOfUse)) {
                                aboutRow("Terms of Use")
                            }
                            .buttonStyle(.plain)

                            aboutDivider

                            NavigationLink(destination: AlignLegalDocumentView(kind: .privacyPolicy)) {
                                aboutRow("Privacy Policy")
                            }
                            .buttonStyle(.plain)

                            aboutDivider

                            NavigationLink(destination: AlignLegalDocumentView(kind: .thirdPartySDKs)) {
                                aboutRow("List of Third-Party SDKs")
                            }
                            .buttonStyle(.plain)

                            aboutDivider
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
    }

    private func aboutRow(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 15.5, weight: .regular))
                .foregroundColor(.white.opacity(0.92))
            Spacer()
            AlignCleanChevron(color: Color.white.opacity(0.48))
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }

    private var aboutDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.6)
            .padding(.horizontal, 20)
    }
}

// MARK: - Legal & SDK Document Reader (Clean Crisp Editorial Reader)
public enum AlignLegalDocumentKind {
    case termsOfUse
    case privacyPolicy
    case thirdPartySDKs

    var navTitle: String {
        switch self {
        case .termsOfUse: return "Terms of Use"
        case .privacyPolicy: return "Privacy Policy"
        case .thirdPartySDKs: return "List of Third-Party SDKs"
        }
    }

    var headline: String {
        switch self {
        case .termsOfUse: return "Align Terms of Use"
        case .privacyPolicy: return "Align Privacy Policy"
        case .thirdPartySDKs: return "Third-Party SDKs & Platform Notices"
        }
    }

    var updatedDate: String { "Effective & Last Updated: December 3, 2026" }

    var sections: [(heading: String, body: String)] {
        switch self {
        case .termsOfUse:
            return [
                (
                    "1. Acceptance of Terms and Eligibility",
                    "These Terms of Use (\"Terms\") constitute a legally binding agreement between you (\"User\" or \"you\") and the independent developer of Align (\"Align Studio\", \"we\", \"us\", or \"our\") governing your access to and use of the Align mobile application, its related features, visual tools, and updates (collectively, the \"Application\").\n\nBy downloading, installing, accessing, or using the Application on any compatible Apple iOS device, you confirm that you have read, understood, and agree to be bound by these Terms and our Privacy Policy. If you do not agree to these Terms, you must immediately stop using and uninstall the Application.\n\nYou represent that you are at least the age of legal majority in your jurisdiction, or that you have obtained verifiable consent from a parent or legal guardian who agrees to be bound by these Terms on your behalf."
                ),
                (
                    "2. License Grant and Scope of Permitted Use",
                    "Subject to your continuous compliance with these Terms, we grant you a limited, non-exclusive, non-transferable, non-sublicensable, revocable license to download, install, and use the Application on Apple-branded iOS devices that you own or control, solely for lawful personal or professional photography and videography purposes.\n\nThis license does not transfer any title, ownership, or intellectual property interest in the Application to you. All rights not expressly granted under these Terms are reserved exclusively by Align Studio."
                ),
                (
                    "3. Ownership of User Content and Captured Media",
                    "All photographs, video recordings, RAW/DNG captures, color-graded exports, edited media, custom signatures, and framed outputs created or processed by you using the Application (\"User Content\") remain solely and exclusively your property.\n\nAlign Studio claims zero ownership, copyright, license, royalty, or redistribution rights over your User Content. Because media processing occurs locally on your device, you are solely responsible for managing, storing, backing up, and protecting your photographs and videos."
                ),
                (
                    "4. Automated Photography Assistance and Creative Discretion",
                    "The Application provides optional automated framing guidance, visual level indicators, exposure suggestions, and camera controls intended strictly as creative photography aids. Automated recommendations are probabilistic and depend on lighting, optics, motion, and scene conditions.\n\nYou retain complete creative and operational control over every capture. We do not guarantee that any framing suggestion, zoom selection, exposure level, or automated capture will achieve a specific aesthetic, commercial, or technical outcome."
                ),
                (
                    "5. Optional User-Configured Cloud Services (Bring Your Own Key)",
                    "Core camera capture and on-device assistance operate locally without requiring an account or cloud subscription. If you voluntarily choose to enable Cloud AI features and configure your own API credentials for an external third-party service provider (such as Google Gemini or another compatible provider you select), you acknowledge and agree that:\n\n• You are solely responsible for creating, securing, and managing your own third-party API account and credentials.\n• Any usage fees, token charges, rate limits, quotas, or service interruptions imposed by your chosen provider are exclusively your responsibility.\n• Your use of any third-party cloud service is governed strictly by that provider's own terms of service, acceptable use policies, and privacy policies.\n• Align Studio does not operate, resell, audit, or warrant any third-party API endpoint, and bears no liability for third-party billing, quota exhaustion, inaccurate responses, or policy changes."
                ),
                (
                    "6. Custom Watermarks, Signatures, and Third-Party Trademarks",
                    "If you customize frame signatures or import custom logo images for export borders, you represent and warrant that you own or hold all necessary legal rights and permissions to use such names, graphics, or marks. You agree not to use custom frames or labels to falsely imply endorsement, certification, or affiliation with any camera manufacturer, brand, or third party."
                ),
                (
                    "7. Intellectual Property and Confidentiality",
                    "The Application—including its software source code, compiled binaries, visual design system, bespoke vector icons, film color science profiles, rendering pipelines, user interface architecture, documentation, trademarks, and trade secrets—is protected by copyright, trade secret, and other applicable intellectual property laws.\n\nYou agree not to, and not to permit any third party to:\n• Copy, modify, adapt, translate, or create derivative works of the Application;\n• Reverse engineer, decompile, disassemble, inspect, or attempt to extract source code, compiled models, color lookup tables, algorithms, or proprietary assets from the Application bundle, except strictly to the extent expressly permitted by non-waivable applicable law;\n• Rent, lease, lend, sell, redistribute, repackage, or commercially exploit the Application itself without prior written authorization;\n• Remove, obscure, or alter any copyright, trademark, or proprietary notice contained in the Application."
                ),
                (
                    "8. Acceptable Use and Lawful Photography",
                    "You agree to use the Application strictly in compliance with all applicable local, national, and international laws and regulations. In particular, you agree that you will not:\n\n• Record or photograph individuals in private spaces or circumstances where a reasonable expectation of privacy exists without lawful consent;\n• Violate applicable wiretapping, audio recording, biometric, publicity, or copyright laws;\n• Use the Application in restricted, hazardous, or legally prohibited locations;\n• Circumvent, disable, or tamper with technical safeguards or security controls of the Application or the iOS operating system."
                ),
                (
                    "9. Hardware Limitations, Device Permissions, and Physical Safety",
                    "Certain capabilities—including multi-lens switching, optical telephoto magnification, RAW DNG capture, high-frame-rate video recording, dual-camera recording, and sensor-assisted leveling—depend on your specific iPhone hardware, iOS version, available storage, battery level, and thermal conditions. Performance may vary across devices or be throttled automatically by iOS under high temperature or low-memory conditions.\n\nAlways remain aware of your physical surroundings when using viewfinder guides or moving your device to align shots. Never use the Application while driving, operating machinery, or standing in unsafe locations."
                ),
                (
                    "10. Voluntary Developer Support Contributions",
                    "Any voluntary financial contribution made through the Support Developer section is an optional, non-refundable gift intended solely to support independent maintenance and future improvements. Contributions do not constitute a purchase of paid features, software licenses, custom development obligations, or guaranteed technical support."
                ),
                (
                    "11. Updates, Modifications, and Service Availability",
                    "We may release updates, patches, enhancements, or redesigns of the Application from time to time, or modify and discontinue specific features to maintain quality, compatibility with newer iOS releases, or security. We have no obligation to provide continuous updates, backward compatibility with deprecated operating systems, or uninterrupted access to optional external integrations."
                ),
                (
                    "12. Disclaimer of Warranties",
                    "TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, THE APPLICATION AND ALL ASSOCIATED FEATURES ARE PROVIDED ON AN \"AS IS\" AND \"AS AVAILABLE\" BASIS, WITH ALL FAULTS AND WITHOUT WARRANTY OF ANY KIND.\n\nWE EXPRESSLY DISCLAIM ALL WARRANTIES AND CONDITIONS, WHETHER EXPRESS, IMPLIED, OR STATUTORY, INCLUDING WITHOUT LIMITATION IMPLIED WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE, TITLE, NON-INFRINGEMENT, ACCURACY, RELIABILITY, OR UNINTERRUPTED AND ERROR-FREE OPERATION. WE DO NOT WARRANT THAT EVERY PHOTOGRAPH OR VIDEO WILL BE CAPTURED OR SAVED WITHOUT HARDWARE, STORAGE, OR OPERATING SYSTEM INTERRUPTION."
                ),
                (
                    "13. Limitation of Liability and Indemnification",
                    "TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, IN NO EVENT SHALL ALIGN STUDIO OR ITS DEVELOPER BE LIABLE FOR ANY INDIRECT, INCIDENTAL, SPECIAL, CONSEQUENTIAL, EXEMPLARY, OR PUNITIVE DAMAGES, INCLUDING WITHOUT LIMITATION LOSS OF PHOTOGRAPHS, VIDEOS, DATA, PROFITS, GOODWILL, DEVICE FUNCTIONALITY, OR THIRD-PARTY API CHARGES ARISING OUT OF OR RELATING TO YOUR USE OF OR INABILITY TO USE THE APPLICATION, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGES.\n\nWHERE LIABILITY CANNOT BE LAWFULLY EXCLUDED, OUR TOTAL AGGREGATE LIABILITY FOR ALL CLAIMS RELATING TO THE APPLICATION SHALL NOT EXCEED THE GREATER OF THE AMOUNT YOU PAID DIRECTLY TO US FOR THE APPLICATION IN THE TWELVE (12) MONTHS PRECEDING THE CLAIM OR TEN U.S. DOLLARS (USD $10.00). NOTHING IN THESE TERMS EXCLUDES LIABILITY THAT CANNOT BE EXCLUDED UNDER MANDATORY CONSUMER PROTECTION LAW.\n\nYou agree to defend, indemnify, and hold harmless Align Studio from and against any third-party claims, damages, liabilities, and reasonable expenses arising from your unlawful photography, violation of third-party rights, misuse of third-party APIs, or breach of these Terms."
                ),
                (
                    "14. Termination, Severability, and Entire Agreement",
                    "These Terms remain effective until terminated. Your rights under these Terms will terminate automatically without notice if you fail to comply with any material provision, upon which you must cease all use and delete all copies of the Application. Sections relating to User Content ownership, Intellectual Property, Disclaimers, Limitation of Liability, Indemnification, and Governing Law shall survive termination.\n\nIf any provision of these Terms is held invalid or unenforceable by a court of competent jurisdiction, the remaining provisions shall remain in full force and effect. Failure to enforce any right shall not constitute a waiver. These Terms, together with the Privacy Policy, represent the entire agreement between you and Align Studio regarding the Application."
                ),
                (
                    "15. Governing Law, Changes to Terms, and Contact",
                    "These Terms shall be governed by and construed in accordance with applicable laws without regard to conflict-of-law principles, while preserving any mandatory statutory consumer rights afforded to you in your country of residence.\n\nWe may update these Terms periodically to reflect application improvements or legal requirements. Revised Terms become effective upon posting inside the Application with an updated revision date; continued use after such updates constitutes acceptance of the revised Terms.\n\nFor legal notices, support requests, or inquiries regarding these Terms, please contact:\nAlign Studio Developer — tranvantrinhhd@gmail.com"
                )
            ]
        case .privacyPolicy:
            return [
                (
                    "1. Overview and Privacy-by-Design Commitment",
                    "Your privacy is a foundational design principle of Align (\"the Application\"). Align is engineered as a local-first photography and videography studio application that requires no user account, maintains no developer-operated cloud media servers, and processes camera feeds directly on your iPhone.\n\nThis Privacy Policy explains what device data the Application accesses, how optional user-configured cloud connections work, what information we never collect, and the controls you hold over your data."
                ),
                (
                    "2. Information Processed Locally on Your Device",
                    "To deliver camera capture, framing aids, media editing, and playback, the Application accesses the following device resources strictly on your iPhone:\n\n• Camera Video & Image Frames: Accessed exclusively while the Application is active to render the live viewfinder, assist framing, detect QR codes, and capture photos or videos. Live preview frames are processed transiently in volatile device memory and are never uploaded to Align Studio.\n• Photo Library: Accessed solely when you grant permission to save captured photos/videos, browse your captured gallery, open an image for editing, or select a custom frame logo image.\n• Microphone Audio: Accessed solely while you actively record video with audio. Align never records, monitors, or listens to audio in the background.\n• Motion & Orientation Sensors: Gyroscope and accelerometer readings are processed transiently in memory to drive horizon leveling and frame stabilization, and are immediately discarded.\n• Standard Media Metadata: Technical photography parameters (such as resolution, exposure, focal length, and capture timestamp) may be written into files saved to your Photos library in standard EXIF/HEIF/DNG formats."
                ),
                (
                    "3. Information We Do NOT Collect",
                    "Align Studio does not operate backend tracking infrastructure and does NOT collect, harvest, rent, sell, or share:\n\n• Personal identity details (name, phone number, address, or account credentials);\n• Your photo library, captured media, videos, or darkroom edits;\n• Advertising identifiers (IDFA), device fingerprinting profiles, or cross-app behavioral tracking data;\n• Background location history or continuous GPS logs;\n• Third-party analytics events or automated remote crash telemetry."
                ),
                (
                    "4. Optional User-Configured Cloud AI Services (BYOK)",
                    "Cloud vision assistance is completely optional and inactive unless you explicitly enable Cloud AI and enter your own API key in Settings -> AI Engine.\n\n• Direct Device-to-Provider Transmission: When you enable Cloud AI and manually trigger an AI composition request, your iPhone sends a downscaled JPEG preview of the current viewfinder frame along with minimal non-identifying lighting/framing parameters directly over encrypted HTTPS to the external provider endpoint you selected.\n• Developer Isolation: Neither your preview frame nor your API key passes through or is stored on any server operated by Align Studio.\n• Third-Party Privacy Policies: Once transmitted to your chosen API provider (such as Google Gemini or another provider you configure), that provider processes the request strictly under its own privacy policy, security standards, and data retention rules. You should review your chosen provider's privacy documentation before enabling Cloud AI."
                ),
                (
                    "5. Local Preferences and Hardware-Backed Keychain Storage",
                    "Your application settings (such as selected composition rule, export format, film look, custom watermark label, and optional custom logo) are stored exclusively inside your device's local iOS application sandbox.\n\nAny optional Cloud AI API key you enter is stored locally using Apple's encrypted iOS Keychain Services and never leaves your device except inside direct Authorization headers to the endpoint you configured."
                ),
                (
                    "6. Voluntary Feedback and Support Emails",
                    "If you choose to contact us through the Feedback & Support screen or by emailing tranvantrinhhd@gmail.com, your message is composed inside your own email client so you can review every detail before sending. We receive only the email address, text, optional attachments, and basic app/device version details you deliberately choose to include, and we use that information solely to troubleshoot issues or respond to your request."
                ),
                (
                    "7. Data Retention and Your Deletion Controls",
                    "Because Align stores no user data on developer servers, you remain in direct control of retention and deletion at all times:\n\n• Remove Cloud API Keys: Open Settings -> AI Engine -> Delete API Key to immediately erase stored credentials from iOS Keychain.\n• Manage Captured Media: Delete any photo or video directly inside Apple's Photos app.\n• Revoke Permissions: Adjust or revoke Camera, Photos, or Microphone permissions at any time in iOS Settings -> Align.\n• Erase All Local App Data: Uninstalling the Application permanently removes all locally stored preferences, custom logo files, and sandboxed caches from your device.\n• Support Emails: You may email tranvantrinhhd@gmail.com at any time to request deletion of prior support correspondence."
                ),
                (
                    "8. Data Security and Technical Safeguards",
                    "We employ Apple platform security protections including iOS App Sandbox isolation, hardware-backed Keychain encryption for user-supplied API keys, strict HTTPS/TLS transport for optional external API calls, and minimal-privilege runtime permission prompts. No software or network transmission can be guaranteed 100% immune to risk, so we encourage protecting your device with a strong passcode and Face ID/Touch ID."
                ),
                (
                    "9. Children's Privacy",
                    "Align is not directed to children under the age of 13 (or the applicable minimum age of digital consent in your jurisdiction, such as 16 in certain EEA jurisdictions), and we do not knowingly collect personal data from children. If you are a parent or guardian and believe a child has sent us personal information via support email, please contact tranvantrinhhd@gmail.com so we can promptly delete it."
                ),
                (
                    "10. International Data Transfers",
                    "All core on-device processing takes place exclusively on your physical iPhone. If you voluntarily opt into a third-party Cloud AI provider, preview images transmitted directly from your device to that provider may be routed to and processed in countries outside your place of residence subject to that provider's international transfer mechanisms."
                ),
                (
                    "11. Your Privacy Rights and Regional Disclosures",
                    "Depending on your jurisdiction—including under the European Union / UK General Data Protection Regulation (GDPR), the California Consumer Privacy Act as amended by the CPRA (CCPA/CPRA), and Vietnam's Decree No. 13/2023/ND-CP on Personal Data Protection—you may have rights to know, access, correct, restrict, or delete personal data, withdraw consent, and remain free from discrimination for exercising privacy rights.\n\nWe do not \"sell\" or \"share\" personal information for cross-context behavioral advertising as those terms are defined under California law. Because core app usage collects no personal data on developer servers, most privacy controls can be exercised immediately on your device; for any request relating to support emails, contact us directly."
                ),
                (
                    "12. Changes to This Privacy Policy",
                    "We may update this Privacy Policy periodically to reflect new features, operating system changes, or regulatory requirements. Any material updates will be reflected by an updated effective date at the top of this document inside the Application."
                ),
                (
                    "13. Contact Information",
                    "If you have any questions, privacy requests, or security concerns regarding this Privacy Policy or Align's data practices, please contact:\nAlign Studio Privacy Contact — tranvantrinhhd@gmail.com"
                )
            ]
        case .thirdPartySDKs:
            return [
                (
                    "1. Zero Embedded Third-Party Tracking or Analytics SDKs",
                    "Align is engineered natively for iOS with a strict privacy-first dependency footprint. The Application does NOT link, bundle, or embed any third-party advertising SDKs, behavioral analytics SDKs, social login SDKs, attribution trackers, or remote crash-reporting binaries."
                ),
                (
                    "2. Apple First-Party iOS Platform Frameworks",
                    "All camera, media, graphics, motion, and system capabilities are built directly upon standard Apple iOS SDK frameworks provided by Apple Inc.:\n\n• Media & Capture: AVFoundation, CoreMedia, CoreVideo, Photos, PhotosUI, AVKit, ImageIO.\n• Graphics & System Acceleration: Metal, MetalKit, CoreImage, CoreGraphics, Accelerate, CoreML, Vision.\n• Sensors, Security & System Services: CoreMotion, CoreHaptics, Security (iOS Keychain), Network, MessageUI, UniformTypeIdentifiers, SwiftUI, UIKit.\n\nUse of Apple system frameworks is subject to Apple's iOS platform terms and device privacy controls."
                ),
                (
                    "3. Optional User-Configured External API Services",
                    "Optional Cloud AI integration contains no bundled third-party vendor SDK binaries. When enabled by the user with their own credentials, Align communicates solely via Apple's native URLSession HTTPS client directly with the endpoint chosen by the user (such as Google Gemini API or another user-specified OpenAI-compatible API endpoint).\n\nEach external provider operates independently under its own terms of service and privacy policy. Align Studio does not embed vendor tracking code from any external API provider."
                ),
                (
                    "4. Open-Source Software & Proprietary Technology Notice",
                    "Align combines proprietary photography, rendering, and software engineering developed by Align Studio with select standard open-source components redistributed under their respective permissive open-source licenses (including the Apache License 2.0 and the MIT License).\n\nTo protect proprietary product architecture and trade secrets, internal imaging pipelines, custom heuristics, and confidential technical configurations are not enumerated in this public summary. Applicable open-source license texts are preserved within the application package and full license attribution notices are available upon written request to tranvantrinhhd@gmail.com."
                )
            ]
        }
    }
}

public struct AlignLegalDocumentView: View {
    let kind: AlignLegalDocumentKind
    @Environment(\.dismiss) private var dismiss

    private var appVersionMeta: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "Align v\(short) (\(build))"
    }

    public init(kind: AlignLegalDocumentKind) {
        self.kind = kind
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Crisp Light Editorial Header (Matching Kapi Cam Document Screen)
            ZStack {
                Text(kind.navTitle)
                    .font(.system(size: 16.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.10))

                HStack {
                    Button {
                        dismiss()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color.black.opacity(0.06))
                                .frame(width: 36, height: 36)
                            Image(systemName: "chevron.left")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(Color(white: 0.14))
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 8)
            .background(Color.white)

            Divider()
                .background(Color.black.opacity(0.08))

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(kind.headline)
                            .font(.system(size: 23, weight: .bold))
                            .foregroundColor(Color(white: 0.08))
                            .fixedSize(horizontal: false, vertical: true)

                        Text("\(kind.updatedDate) · \(appVersionMeta)")
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundColor(Color(white: 0.46))
                    }
                    .padding(.bottom, 6)

                    Rectangle()
                        .fill(Color.black.opacity(0.07))
                        .frame(height: 0.75)

                    ForEach(Array(kind.sections.enumerated()), id: \.offset) { index, section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.heading)
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundColor(Color(white: 0.09))
                                .fixedSize(horizontal: false, vertical: true)

                            Text(section.body)
                                .font(.system(size: 14.0, weight: .regular))
                                .foregroundColor(Color(white: 0.22))
                                .lineSpacing(4.8)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }

                        if index < kind.sections.count - 1 {
                            Rectangle()
                                .fill(Color.black.opacity(0.05))
                                .frame(height: 0.6)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 44)
            }
            .background(Color.white)
        }
        .background(Color.white.ignoresSafeArea())
        .preferredColorScheme(.light)
        .toolbar(.hidden, for: .navigationBar)
    }
}

// MARK: - COMPOSITION & VIEWFINDER RULE VIEW (Clean Flat Native Dark Selector)
public struct CompositionRuleSettingsView: View {
    @ObservedObject var viewModel: CameraViewModel
    @Environment(\.dismiss) private var dismiss

    private let canvasColor = Color.black
    private let accentColor = Color(red: 0.96, green: 0.95, blue: 0.80)

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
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
                        Text("Quy tắc bố cục")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundColor(Color.white.opacity(0.42))
                            .padding(.horizontal, 20)
                            .padding(.top, 18)
                            .padding(.bottom, 6)

                        ForEach(Array(CompositionRule.allCases.enumerated()), id: \.element.id) { index, rule in
                            ruleRow(rule)

                            if index < CompositionRule.allCases.count - 1 {
                                Rectangle()
                                    .fill(Color.white.opacity(0.08))
                                    .frame(height: 0.6)
                                    .padding(.leading, 56)
                                    .padding(.trailing, 20)
                            }
                        }
                    }
                    .padding(.bottom, 36)
                }
            }
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var headerBar: some View {
        ZStack {
            Text("Bố cục & Khung ngắm")
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundColor(.white)

            HStack {
                AlignCircularBackButton {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    dismiss()
                }
                .accessibilityLabel("Quay lại")
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private func ruleRow(_ rule: CompositionRule) -> some View {
        let isSelected = viewModel.activeCompositionRule == rule
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            viewModel.activeCompositionRule = rule
        } label: {
            HStack(spacing: 14) {
                Image(systemName: rule.iconName)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundColor(isSelected ? .white.opacity(0.95) : .white.opacity(0.52))
                    .frame(width: 22, height: 22)

                VStack(alignment: .leading, spacing: 3) {
                    Text(rule.displayNameVietnamese)
                        .font(.system(size: 15.5, weight: isSelected ? .medium : .regular))
                        .foregroundColor(.white.opacity(isSelected ? 0.96 : 0.86))
                        .lineLimit(1)

                    Text(rule.descriptionVietnamese)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundColor(Color.white.opacity(0.42))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 10)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(accentColor)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(minHeight: 58, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - DEDICATED AI COMPOSE 2 CONFIGURATION (100% Independent from AI Compose 1)
public struct AIComposeV2SettingsView: View {
    @ObservedObject var viewModel: CameraViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var isTestingCloud: Bool = false
    @State private var cloudDiagnostic: AIComposeV2CloudDiagnosticResult? = nil

    private let canvasColor = Color.black
    private let surfaceColor = Color(white: 0.105)

    private let geminiOverrideOptions: [(id: String, title: String, subtitle: String)] = [
        ("", "Theo Động cơ AI", "Dùng đúng model & chuỗi dự phòng trong mục Động cơ AI"),
        ("gemini-3.5-flash-lite", "Gemini 3.5 Flash-Lite", "Nhanh ~2–3s · Ổn định lâu dài"),
        ("gemini-3.6-flash", "Gemini 3.6 Flash", "Tọa độ khung cắt 0..1000 chính xác cao"),
        ("gemini-3.8-flash", "Gemini 3.8 Flash", "Tư duy thẩm mỹ & bố cục chuyên sâu")
    ]

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack {
            canvasColor.ignoresSafeArea()

            VStack(spacing: 0) {
                // Clean native monochrome top bar
                HStack(spacing: 12) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white.opacity(0.92))
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Text("Cấu hình AI Compose 2")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.white.opacity(0.96))

                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 0.5)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        // 1. Engine Source Mode (Independent from AI Compose 1)
                        VStack(alignment: .leading, spacing: 8) {
                            sectionTitle("Nguồn phân tích")
                            VStack(spacing: 0) {
                                ForEach(Array(AIComposeV2EngineMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                                    let isSelected = viewModel.aiComposeV2EngineMode == mode
                                    Button {
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        viewModel.aiComposeV2EngineMode = mode
                                    } label: {
                                        HStack(spacing: 12) {
                                            Text(mode.titleVietnamese)
                                                .font(.system(size: 15, weight: isSelected ? .medium : .regular))
                                                .foregroundColor(.white.opacity(isSelected ? 0.96 : 0.78))
                                            Spacer()
                                            if isSelected {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 13.5, weight: .semibold))
                                                    .foregroundColor(.white)
                                            }
                                        }
                                        .padding(.horizontal, 16)
                                        .frame(minHeight: 48)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if idx < AIComposeV2EngineMode.allCases.count - 1 {
                                        rowHairline
                                    }
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(surfaceColor))
                        }

                        // 2. Framing Style (Steers BOTH Local scoring & Cloud prompt)
                        VStack(alignment: .leading, spacing: 8) {
                            sectionTitle("Phong cách khung hình")
                            VStack(spacing: 0) {
                                ForEach(Array(AIComposeV2FramingStyle.allCases.enumerated()), id: \.element.id) { idx, style in
                                    let isSelected = viewModel.aiComposeV2FramingStyle == style
                                    Button {
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        viewModel.aiComposeV2FramingStyle = style
                                    } label: {
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(style.titleVietnamese)
                                                    .font(.system(size: 15, weight: isSelected ? .medium : .regular))
                                                    .foregroundColor(.white.opacity(isSelected ? 0.96 : 0.80))
                                                Text(style.subtitleVietnamese)
                                                    .font(.system(size: 12, weight: .regular))
                                                    .foregroundColor(.white.opacity(0.46))
                                                    .lineLimit(2)
                                            }
                                            Spacer(minLength: 8)
                                            if isSelected {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 13.5, weight: .semibold))
                                                    .foregroundColor(.white)
                                            }
                                        }
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 11)
                                        .frame(minHeight: 56, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if idx < AIComposeV2FramingStyle.allCases.count - 1 {
                                        rowHairline
                                    }
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(surfaceColor))
                        }

                        // 3. Optical Zoom & Live Score HUD Behavior
                        VStack(alignment: .leading, spacing: 8) {
                            sectionTitle("Thu phóng & hiển thị kính ngắm")
                            VStack(spacing: 0) {
                                Toggle(isOn: $viewModel.aiComposeV2AutoOpticalZoom) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Tự động trượt tới tiêu cự đề xuất")
                                            .font(.system(size: 15, weight: .regular))
                                            .foregroundColor(.white.opacity(0.92))
                                        Text("Tắt để giữ toàn khung không che tầm nhìn, chạm nút tiêu cự trên thanh điều khiển phía trên khi muốn thu phóng.")
                                            .font(.system(size: 12, weight: .regular))
                                            .foregroundColor(.white.opacity(0.46))
                                    }
                                }
                                .tint(Color.white.opacity(0.85))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)

                                rowHairline

                                Toggle(isOn: $viewModel.aiComposeV2ShowLiveScore) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Điểm bố cục trực tiếp (0–100)")
                                            .font(.system(size: 15, weight: .regular))
                                            .foregroundColor(.white.opacity(0.92))
                                        Text("Hiển thị vòng điểm cân bằng quang học gọn nhẹ trên thanh điều khiển phía trên (ngoài kính ngắm).")
                                            .font(.system(size: 12, weight: .regular))
                                            .foregroundColor(.white.opacity(0.46))
                                    }
                                }
                                .tint(Color.white.opacity(0.85))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                            }
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(surfaceColor))
                        }

                        // 4. Dedicated Cloud Model Override & 1-Tap Connection Self-Test
                        if viewModel.aiComposeV2EngineMode != .localOnly {
                            if viewModel.geminiService.selectedProvider == .googleGemini {
                                VStack(alignment: .leading, spacing: 8) {
                                    sectionTitle("Model Cloud riêng cho AI Compose 2")
                                    VStack(spacing: 0) {
                                        ForEach(Array(geminiOverrideOptions.enumerated()), id: \.element.id) { idx, opt in
                                            let isSelected = viewModel.aiComposeV2CloudModelID == opt.id
                                            Button {
                                                UISelectionFeedbackGenerator().selectionChanged()
                                                viewModel.aiComposeV2CloudModelID = opt.id
                                            } label: {
                                                HStack(spacing: 12) {
                                                    VStack(alignment: .leading, spacing: 2) {
                                                        Text(opt.title)
                                                            .font(.system(size: 14.5, weight: isSelected ? .medium : .regular))
                                                            .foregroundColor(.white.opacity(isSelected ? 0.96 : 0.80))
                                                        Text(opt.subtitle)
                                                            .font(.system(size: 12, weight: .regular))
                                                            .foregroundColor(.white.opacity(0.44))
                                                    }
                                                    Spacer(minLength: 8)
                                                    if isSelected {
                                                        Image(systemName: "checkmark")
                                                            .font(.system(size: 13.5, weight: .semibold))
                                                            .foregroundColor(.white)
                                                    }
                                                }
                                                .padding(.horizontal, 16)
                                                .padding(.vertical, 10)
                                                .frame(minHeight: 52, alignment: .leading)
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)

                                            if idx < geminiOverrideOptions.count - 1 {
                                                rowHairline
                                            }
                                        }
                                    }
                                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(surfaceColor))
                                }
                            }

                            // 1-Tap Honest Cloud Health Diagnostic
                            VStack(alignment: .leading, spacing: 8) {
                                sectionTitle("Kiểm tra kết nối Cloud")
                                VStack(alignment: .leading, spacing: 0) {
                                    Button {
                                        guard !isTestingCloud else { return }
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        isTestingCloud = true
                                        cloudDiagnostic = nil
                                        let cfg = viewModel.aiComposeV2Config
                                        Task {
                                            let res = await AIComposeV2CloudAdvisor.shared.runConnectionSelfTest(config: cfg)
                                            await MainActor.run {
                                                cloudDiagnostic = res
                                                isTestingCloud = false
                                            }
                                        }
                                    } label: {
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(isTestingCloud ? "Đang kiểm tra API Cloud…" : "Kiểm tra kết nối Cloud ngay")
                                                    .font(.system(size: 15, weight: .medium))
                                                    .foregroundColor(.white.opacity(0.94))
                                                Text("Nhà cung cấp: \(viewModel.geminiService.selectedProvider.displayName)")
                                                    .font(.system(size: 12, weight: .regular))
                                                    .foregroundColor(.white.opacity(0.46))
                                            }
                                            Spacer()
                                            if isTestingCloud {
                                                ProgressView()
                                                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                                    .scaleEffect(0.75)
                                            } else {
                                                Image(systemName: "arrow.triangle.2.circlepath")
                                                    .font(.system(size: 14, weight: .medium))
                                                    .foregroundColor(.white.opacity(0.72))
                                            }
                                        }
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 12)
                                        .frame(minHeight: 52)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if let diag = cloudDiagnostic {
                                        rowHairline
                                        HStack(alignment: .top, spacing: 8) {
                                            Image(systemName: diag.success ? "checkmark.circle" : "exclamationmark.triangle")
                                                .font(.system(size: 13.5, weight: .medium))
                                                .foregroundColor(.white.opacity(diag.success ? 0.90 : 0.72))
                                                .padding(.top, 1)
                                            Text(diag.messageVietnamese)
                                                .font(.system(size: 12.5, weight: .regular))
                                                .foregroundColor(.white.opacity(diag.success ? 0.88 : 0.68))
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 11)
                                    }
                                }
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(surfaceColor))
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 40)
                }
            }
        }
        .navigationBarHidden(true)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundColor(.white.opacity(0.48))
            .padding(.leading, 4)
    }

    private var rowHairline: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, 16)
    }
}

// MARK: - TOAST BANNER NOTIFICATION (Smoked Frosted Glass)
public struct ToastBanner: View {
    let message: String

    public init(message: String) {
        self.message = message
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(Color(red: 0.96, green: 0.95, blue: 0.80))
                .font(.system(size: 13, weight: .semibold))

            Text(message)
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(StudioGlassCapsule(tintOpacity: 0.34))
        .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
    }
}

// MARK: - LIQUID GLASS LIFECYCLE DIAGNOSTICS & LOG EXPORT VIEW (Debug Default OFF)
private struct LiquidGlassDiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var envObserver = LiquidGlassEnvironmentObserver.shared
    @State private var isDiagEnabled: Bool = LiquidGlassDiagnostics.shared.isEnabled
    @State private var selectedTab: Int = 0
    @State private var snapshot: LiquidGlassResourceSnapshot = LiquidGlassDiagnostics.shared.currentSnapshot()
    @State private var logText: String = ""
    @State private var copiedToast: Bool = false

    private func reloadData() {
        snapshot = LiquidGlassDiagnostics.shared.currentSnapshot()
        logText = (selectedTab == 0)
            ? LiquidGlassDiagnostics.shared.loadCurrentSessionLog()
            : LiquidGlassDiagnostics.shared.loadPreviousSessionLog()
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                // Header
                ZStack {
                    Text("Chẩn đoán Liquid Glass")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)

                    HStack {
                        AlignCircularBackButton {
                            dismiss()
                        }
                        Spacer()
                        ShareLink(item: LiquidGlassDiagnostics.shared.exportCombinedReportText()) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(.white.opacity(0.90))
                                .frame(width: 34, height: 34)
                                .background(Circle().fill(Color.white.opacity(0.10)))
                        }
                        .accessibilityLabel("Chia sẻ báo cáo chẩn đoán Liquid Glass")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 10)

                Divider().background(Color.white.opacity(0.08))

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        // Debug Telemetry Toggle (default OFF -> 0% overhead in normal use)
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Ghi log vòng đời (Debug)")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(.white)
                                Text("Mặc định tắt. Bật khi cần chẩn đoán vào/ra camera hoặc kiểm tra rơi về fallback.")
                                    .font(.system(size: 12))
                                    .foregroundColor(.white.opacity(0.48))
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { isDiagEnabled },
                                set: { next in
                                    isDiagEnabled = next
                                    LiquidGlassDiagnostics.shared.isEnabled = next
                                    reloadData()
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(AlignCleanToggleStyle())
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.10)))

                        // Live Resource Counters
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("TRẠNG THÁI TÀI NGUYÊN SỐNG")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.45))
                                Spacer()
                                Button("Làm mới") { reloadData() }
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(AlignTheme.studioAccent)
                            }

                            diagRow("Chế độ đang chạy", envObserver.effectiveTier.rawValue)
                            diagRow("Lý do fallback", envObserver.fallbackReason.displayTextVN)
                            diagRow("Nhiệt / Nguồn", LiquidGlassRuntime.environmentThermalPowerSummaryVN)
                            diagRow("Host Views sống", "\(snapshot.liveHostViews) (tạo \(snapshot.totalSurfacesCreated) / huỷ \(snapshot.totalSurfacesDestroyed))")
                            diagRow("IOSurface sống", "\(snapshot.liveIOSurfaces) (\(String(format: "%.2f", Double(snapshot.liveIOSurfaceBytes) / 1_048_576.0)) MB)")
                            diagRow("Backdrop textures", "\(snapshot.liveBackdropTextures) (\(String(format: "%.2f", Double(snapshot.liveBackdropBytes) / 1_048_576.0)) MB · \(snapshot.currentBackdropOwner))")
                            diagRow("Vào lại / Nền", "cam=\(snapshot.cameraEnterCount) · bg=\(snapshot.backgroundCount) · fg=\(snapshot.foregroundCount)")
                            diagRow("Lỗi CmdBuffer", "\(snapshot.failedCommandBuffers) · khung hình=\(snapshot.totalLiveFramesRendered)")
                            diagRow("Thời gian GPU", "ingest=\(String(format: "%.2f", snapshot.lastBackdropIngestMs))ms · batch=\(String(format: "%.2f", snapshot.lastBatchRenderMs))ms")
                            diagRow("RAM tiến trình", "\(String(format: "%.1f", snapshot.residentMemoryMB)) MB")
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.10)))

                        // Session Log Selector
                        HStack(spacing: 8) {
                            sessionTabButton(title: "Phiên hiện tại", index: 0)
                            sessionTabButton(title: "Phiên trước", index: 1)
                            Spacer()
                            Button(copiedToast ? "Đã chép" : "Sao chép") {
                                UIPasteboard.general.string = LiquidGlassDiagnostics.shared.exportCombinedReportText()
                                copiedToast = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedToast = false }
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.white.opacity(0.14)))

                            Button("Xoá") {
                                LiquidGlassDiagnostics.shared.clearLogs()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { reloadData() }
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.60))
                        }

                        // Monospaced Log View
                        Text(logText)
                            .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                            .foregroundColor(.white.opacity(0.84))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(white: 0.07)))
                            .textSelection(.enabled)
                    }
                    .padding(16)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { reloadData() }
        .onChangeCompatible(of: selectedTab) { _ in reloadData() }
    }

    private func diagRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundColor(.white.opacity(0.56))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.92))
                .multilineTextAlignment(.trailing)
        }
    }

    private func sessionTabButton(title: String, index: Int) -> some View {
        Button(action: { selectedTab = index }) {
            Text(title)
                .font(.system(size: 12.5, weight: selectedTab == index ? .semibold : .regular))
                .foregroundColor(selectedTab == index ? .black : .white.opacity(0.72))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(selectedTab == index ? Color.white : Color.white.opacity(0.10)))
        }
        .buttonStyle(.plain)
    }
}
