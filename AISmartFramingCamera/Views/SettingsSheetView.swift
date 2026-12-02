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
    @Environment(\.dismiss) private var dismiss

    @State private var isMasterExpanded: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var toastMessage: String? = nil

    private let canvasColor = Color(red: 0.063, green: 0.063, blue: 0.071)
    private let surfaceColor = Color(red: 0.115, green: 0.115, blue: 0.125)
    private let presetDevices = ["ALIGN STUDIO", "IPHONE 16 PRO", "LEICA M11-P", "XIAOMI 15 ULTRA"]

    public init(viewModel: CameraViewModel, initialTab: SettingsSheetTab = .capture) {
        self.viewModel = viewModel
    }

    private var activeAIEngineSummary: String {
        viewModel.useGeminiForAnalysis ? geminiService.selectedProvider.shortBadge : "Trên máy"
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

                            flatToggleRow(title: "Lưu kèm ảnh gốc", isOn: $viewModel.isSaveOriginalPhotoEnabled) {
                                AlignSaveOriginalIcon(color: .white.opacity(0.88))
                            }

                            flatToggleRow(title: "Khung nhận diện chủ thể", isOn: $viewModel.showDetectionBoxes) {
                                AlignSubjectBoxIcon(color: .white.opacity(0.88))
                            }

                            masterFrameRowBlock

                            sectionDivider

                            // MARK: Group 2 — Bố cục & AI
                            sectionHeader("Bố cục & AI")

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
                        }
                        .padding(.bottom, 36)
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
            .toolbar(.hidden, for: .navigationBar)
            .preferredColorScheme(.dark)
            .onChangeCompatible(of: toastMessage) { newMsg in
                guard let newMsg, !newMsg.isEmpty else { return }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_100_000_000)
                    withAnimation(.easeInOut(duration: 0.22)) {
                        if toastMessage == newMsg {
                            toastMessage = nil
                        }
                    }
                }
            }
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

                Toggle("", isOn: $viewModel.isMasterFrameFiveTapEnabled)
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

    private let canvasColor = Color(red: 0.063, green: 0.063, blue: 0.071)
    private let surfaceColor = Color(red: 0.115, green: 0.115, blue: 0.125)
    private let primaryProviders: [AICloudProvider] = [.googleGemini, .groq, .openRouter, .pollinations]
    private let commercialProviders: [AICloudProvider] = [.openAI, .anthropic, .deepSeek, .xAI, .custom]

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let provider = geminiService.selectedProvider

        ZStack {
            canvasColor.ignoresSafeArea()

            VStack(spacing: 0) {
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

                Divider()
                    .background(Color.white.opacity(0.08))

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        // 1. Clean 2-Segment Mode Switcher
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

                        if viewModel.useGeminiForAnalysis {
                            // 2. Nhà cung cấp
                            VStack(alignment: .leading, spacing: 0) {
                                hairline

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

                                hairline

                                // 3. Khóa API
                                VStack(alignment: .leading, spacing: 10) {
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

                                hairline

                                // 4. Mô hình
                                VStack(alignment: .leading, spacing: 0) {
                                    let curatedModels = AIVisionModel.models(for: provider)
                                    let apiModels = geminiService.discoveredModels

                                    HStack(spacing: 12) {
                                        Text("Mô hình")
                                            .font(.system(size: 15.5, weight: .regular))
                                            .foregroundColor(.white.opacity(0.92))

                                        Spacer(minLength: 8)

                                        Menu {
                                            Section("Đề xuất") {
                                                ForEach(curatedModels) { model in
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
                                            }

                                            if !apiModels.isEmpty {
                                                Section("Từ API (\(apiModels.count))") {
                                                    ForEach(apiModels.prefix(50), id: \.self) { modelID in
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
                                                Text(geminiService.customModelName.isEmpty ? selectedModel.shortName : geminiService.customModelName)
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

                                hairline

                                // 5. Kiểm tra kết nối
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
                geminiService.clearAPIKey()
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
            geminiService.selectedProvider = detected
            selectedModel = geminiService.selectedModel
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

    private let canvasColor = Color(red: 0.063, green: 0.063, blue: 0.071)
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

    private let canvasColor = Color(red: 0.063, green: 0.063, blue: 0.071)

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
        case .termsOfUse: return "Align User Service Agreement"
        case .privacyPolicy: return "Align Privacy Policy"
        case .thirdPartySDKs: return "Third-Party SDKs & On-Device Models"
        }
    }

    var updatedDate: String { "Last Updated: 2026-12-02" }

    var sections: [(heading: String, body: String)] {
        switch self {
        case .termsOfUse:
            return [
                (
                    "1. Acceptance of Terms",
                    "By installing or using Align (Align Studio Camera), you agree to these Terms of Use. Align is an independent photography and smart composition camera application developed by ace4youblade (VanKhoa)."
                ),
                (
                    "2. Ownership of Content",
                    "All photographs, videos, RAW DNG captures, darkroom edits, and exported Master Frame media created with Align belong solely to you. Align does not claim ownership, license, or distribution rights over your personal media."
                ),
                (
                    "3. On-Device & Optional Cloud AI",
                    "Core framing, subject tracking, depth estimation, histogram telemetry, film simulation, and QR recognition execute locally on your device. If you voluntarily enable Cloud AI and configure an API key for a third-party provider (such as Google Gemini, Groq, OpenRouter, OpenAI, Anthropic, xAI, DeepSeek, or a custom endpoint), your use of that provider is subject to that provider's own terms and billing policies."
                ),
                (
                    "4. Acceptable Use",
                    "You agree to comply with applicable local privacy and photography laws when capturing photos or videos in public or private spaces."
                ),
                (
                    "5. Disclaimer & Contact",
                    "Align is provided \"as is\" without warranties of any kind. For support, bug reports, or legal inquiries, please contact tranvantrinhhd@gmail.com."
                )
            ]
        case .privacyPolicy:
            return [
                (
                    "1. Local-First Processing",
                    "Align is engineered as a local-first camera application. Live viewfinder video frames, Neural Engine composition analysis, optical tracking, film color rendering, OCR text recognition, and QR code scanning run directly on your iPhone."
                ),
                (
                    "2. Zero Analytics or Advertising Tracking",
                    "Align does not embed advertising networks, behavioral tracking SDKs, or remote analytics servers. We do not collect, sell, or share your personal identity, photo library, or location history."
                ),
                (
                    "3. Device Permissions",
                    "• Camera: Required to display the viewfinder and capture photos and videos.\n• Photos Library: Used only to save captured media and let you preview or edit images you select.\n• Microphone: Used only to record audio while shooting video."
                ),
                (
                    "4. Optional Cloud AI API Keys",
                    "If you choose to enable Cloud AI, your API key is stored locally inside Apple's encrypted Keychain on your device and is never transmitted to Align's developer. When you initiate an AI framing request in Cloud AI mode, a downscaled preview frame is sent directly from your iPhone to the third-party AI provider you selected."
                ),
                (
                    "5. Feedback Submissions",
                    "When you voluntarily send feedback through the Feedback screen, only the message, attachments, and basic device version details you review in your Mail app are transmitted."
                )
            ]
        case .thirdPartySDKs:
            return [
                (
                    "Apple System Frameworks (First-Party)",
                    "• AVFoundation & CoreMedia — Hardware camera capture, manual focus/exposure, and high-fidelity video recording.\n• CoreML & Accelerate — On-device Apple Neural Engine (ANE) model inference.\n• Vision — On-device face/subject detection, foreground instance lift, and barcode/QR decoding.\n• Metal & MetalKit — Single-pass 60 FPS live color grading, 3D LUTs, and real-time optical effects.\n• CoreImage & ImageIO — Non-destructive photo darkroom processing and EXIF/HEIF/DNG output.\n• CoreMotion — Gyroscope horizon leveling and 360° horizon lock.\n• Photos & PhotosUI — Library export and system photo picker.\n• Security (Keychain Services) — Encrypted local storage for optional user-supplied Cloud API keys."
                ),
                (
                    "Bundled On-Device Open-Source Models (CoreML)",
                    "All neural models below run 100% locally on your device with zero external network calls:\n\n• YOLOE-26M — Open-world subject and distractor detection.\n• Depth Anything V2 Small — Monocular depth estimation for spatial framing.\n• SigLIP Vision Encoder — Visual semantic representation.\n• SAMP-Net / GAIC & Charm-PARA — Photographic composition and crop quality scoring.\n• VietOCR — On-device Vietnamese and English text recognition for captured photos.\n• Adaptive 3D LUT — On-device color science and film look rendering."
                ),
                (
                    "Optional User-Configured Cloud Vision APIs",
                    "Align contains no bundled third-party Cloud SDK binaries. Standard HTTPS requests via Apple URLSession are sent only when you explicitly turn on Cloud AI and supply your own key for:\n\n• Google Gemini API (Default Cloud Provider)\n• Groq / OpenRouter / OpenAI / Anthropic / xAI / DeepSeek / Pollinations / Custom OpenAI-compatible Endpoint."
                )
            ]
        }
    }
}

public struct AlignLegalDocumentView: View {
    let kind: AlignLegalDocumentKind
    @Environment(\.dismiss) private var dismiss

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
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(kind.headline)
                            .font(.system(size: 24, weight: .bold))
                            .foregroundColor(Color(white: 0.08))
                            .fixedSize(horizontal: false, vertical: true)

                        Text(kind.updatedDate)
                            .font(.system(size: 13))
                            .foregroundColor(Color(white: 0.45))
                    }
                    .padding(.bottom, 4)

                    ForEach(Array(kind.sections.enumerated()), id: \.offset) { _, section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(section.heading)
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundColor(Color(white: 0.10))

                            Text(section.body)
                                .font(.system(size: 14.5))
                                .foregroundColor(Color(white: 0.24))
                                .lineSpacing(4.5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 40)
            }
            .background(Color.white)
        }
        .background(Color.white.ignoresSafeArea())
        .preferredColorScheme(.light)
        .toolbar(.hidden, for: .navigationBar)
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
        .background(StudioGlassCapsule(tintOpacity: 0.78, borderOpacity: 0.14))
        .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
    }
}
