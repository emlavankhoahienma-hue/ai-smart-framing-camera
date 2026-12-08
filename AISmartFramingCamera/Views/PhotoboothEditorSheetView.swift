import SwiftUI
import UIKit
import PhotosUI
import AVKit
import AVFoundation

private enum PhotoboothFocusedDrawer: String, CaseIterable, Identifiable, Equatable {
    case select = "Chọn ảnh"
    case frames = "Khung"
    case colorBackdrop = "Màu & Nền"
    case stickers = "Sticker"

    var id: String { rawValue }
}

private enum PhotoboothColorSubTab: String, CaseIterable, Identifiable {
    case colorLook = "Màu ảnh"
    case backdrop = "Phông nền"
    case outfitHarmony = "Khớp màu"

    var id: String { rawValue }
}

/// Màn hình Chọn ảnh & Chỉnh sửa Photobooth (Thiết kế gọn chuẩn native Studio):
/// - Giai đoạn Chọn ảnh sau chụp (Take Pool Contact Sheet + AI Chọn tự động + Chụp lại từng khung + Nhập Thư viện + Căn khung/Lật gương)
/// - 5 mục gọn gàng: Chọn ảnh · Khung · Màu & Nền · Sticker · Video
/// - Kết xuất xem trước và xuất 300 DPI bất đồng bộ có hủy tác vụ, tuyệt đối không chặn giao diện
public struct PhotoboothEditorSheetView: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject private var assetManager = PhotoboothAssetManager.shared
    @Environment(\.dismiss) private var dismiss

    // Focused Drawer & Secondary Sheet
    @State private var activeDrawer: PhotoboothFocusedDrawer? = nil
    @State private var colorSubTab: PhotoboothColorSubTab = .colorLook
    @State private var showMoreOptionsSheet: Bool = false

    // Post-Capture Selection & Slot Micro-Adjustment State
    @State private var focusedSlotIndex: Int = 0
    @State private var showSlotCropAdjuster: Bool = false
    @State private var isRankingTakes: Bool = false
    @State private var hasUserEditedSelection: Bool = false
    @State private var qualityRankTask: Task<Void, Never>? = nil
    @State private var poolPickerItems: [PhotosPickerItem] = []

    // Backdrop Application State (Vision On-Device)
    @State private var applyBackdropToAllSlots: Bool = false
    @State private var selectedEditorBackdropCategory: PhotoboothBackdropCategory = .all
    @State private var isApplyingBackdrop: Bool = false
    @State private var backdropTask: Task<Void, Never>? = nil
    @State private var inlineFeedbackMessage: String? = nil

    // Zoom & Pan Inspection State (1.0x -> 4.5x Smooth Gallery Viewer)
    @State private var stripZoomScale: CGFloat = 1.0
    @State private var stripLastZoomScale: CGFloat = 1.0
    @State private var stripPanOffset: CGSize = .zero
    @State private var stripLastPanOffset: CGSize = .zero

    // Sticker & Slot Actions (+ Undo Stack)
    @State private var selectedStickerID: UUID? = nil
    @State private var stickerUndoStack: [[PlacedPhotoboothSticker]] = []
    @State private var selectedSlotForAction: Int? = nil
    @State private var showSlotActionDialog: Bool = false
    @State private var showReplacePhotoPicker: Bool = false
    @State private var replacePhotoItem: PhotosPickerItem? = nil

    // Frame & Sticker Browser State
    @State private var selectedFrameCategory: PhotoboothFrameCategory = .all
    @State private var showInlineQRControls: Bool = false
    @State private var stickerCategory: PhotoboothAssetCategory = .coquette
    @State private var selectedOnlinePack: PhotoboothOnlinePackCategory = .bowsPastel

    // Clean AI Resource Generation State (Housed Inside Options Sheet)
    @State private var aiStickerPrompt: String = ""
    @State private var aiFramePrompt: String = ""
    @State private var selectedAIStickerPreset: PhotoboothAIStickerPreset = .catRibbon
    @State private var selectedAIFramePreset: PhotoboothAIFramePreset = .seoulMinimalLinen
    @State private var selectedAIPortraitStyle: PhotoboothAIStylePreset = .koreanStudio
    @State private var aiFeedbackMessage: String? = nil
    @State private var isStylizingSlots: Bool = false
    @State private var stylizeTask: Task<Void, Never>? = nil

    // Save / Print / Share / Timelapse
    @State private var isSavingStrip: Bool = false
    @State private var justSavedStrip: Bool = false
    @State private var showSaveChoiceDialog: Bool = false
    @State private var showColorPrintSheet: Bool = false
    @State private var selectedPrintPaper: PhotoboothPrintPaperSize = .photo4x6
    @State private var printSafeMargin: Bool = true
    @State private var printCutGuides: Bool = true
    @State private var printPreviewImage: UIImage? = nil
    @State private var printPreviewTask: Task<Void, Never>? = nil
    @State private var isLaunchingAirPrint: Bool = false
    @State private var shareImage: UIImage? = nil
    @State private var showShareSheet: Bool = false
    @State private var showTimelapseSheet: Bool = false

    // Async Cached Base Strip Preview (960px Crisp for Deep Zoom) + Vision Anchors
    @State private var cachedBaseStripImage: UIImage? = nil
    @State private var baseStripRevision: Int = 0
    @State private var slotSemanticMaps: [PhotoboothSlotSemanticMap] = []
    @State private var isSmartAnchorEnabled: Bool = true
    @State private var isAnalyzingFaces: Bool = false
    @State private var visionAnchorTask: Task<Void, Never>? = nil
    @State private var stripPreviewRenderTask: Task<Void, Never>? = nil
    @State private var lastVisionAnchorKey: String = ""
    @State private var lastRenderedCaption: String = ""
    @State private var lastRenderedQRPayload: String = ""
    @State private var lastRenderedFooterSubtitle: String = ""
    @State private var lastRenderedIntensity: Double = 0.85

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AlignTheme.studioCanvas.ignoresSafeArea()

                VStack(spacing: 0) {
                    if activeDrawer == .select {
                        // Giai đoạn Chọn ảnh độc lập 120 FPS (không render lại bản in 960px hay chạy Vision mặt mỗi lần chạm!)
                        dedicatedPostCaptureSelectionWorkspace
                            .transition(.opacity)
                    } else {
                        calmTopHeaderBar

                        if let feedback = inlineFeedbackMessage {
                            Text(feedback)
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(
                                    Capsule()
                                        .fill(AlignTheme.studioSurface)
                                        .overlay(Capsule().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                                )
                                .padding(.bottom, 6)
                                .transition(.opacity)
                        }

                        zoomableStripStage
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if let drawer = activeDrawer {
                            focusedDrawerContainer(drawer)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        } else {
                            calmBottomActionBar
                                .transition(.opacity)
                        }
                    }
                }

                // Lớp thông báo tiến trình gọn nhẹ khi lưu 300 DPI hoặc xử lý nền/AI
                if isSavingStrip || assetManager.isGeneratingAI || isStylizingSlots || isApplyingBackdrop {
                    ZStack {
                        Color.black.opacity(0.52).ignoresSafeArea()
                        VStack(spacing: 10) {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: AlignTheme.studioInkPrimary))
                                .scaleEffect(1.05)
                            Text(busyOverlayText)
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(AlignTheme.studioSurface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5)
                                )
                        )
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .preferredColorScheme(.dark)
            .confirmationDialog(
                "Khung ảnh #\(selectedSlotForAction.map { $0 + 1 } ?? 1)",
                isPresented: $showSlotActionDialog,
                titleVisibility: .visible
            ) {
                if let idx = selectedSlotForAction {
                    Button("Chụp lại khung này") {
                        viewModel.retakePhotoboothSlot(idx)
                        dismiss()
                    }
                    Button("Chọn ảnh khác từ Thư viện") {
                        showReplacePhotoPicker = true
                    }
                    Button("Lật gương ngang") {
                        viewModel.toggleMirrorPhotoboothSlot(at: idx)
                        baseStripRevision &+= 1
                    }
                    Button("Đổi phông nền khung này") {
                        focusedSlotIndex = idx
                        applyBackdropToAllSlots = false
                        colorSubTab = .backdrop
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            resetStripZoom()
                            activeDrawer = .colorBackdrop
                        }
                    }
                    if idx < viewModel.photoboothSlots.count, let slot = viewModel.photoboothSlots[idx] {
                        Button("Tách chủ thể làm Sticker") {
                            Task {
                                if let created = await assetManager.createCutoutStickerFromPhoto(slot.displayImage, title: "Tự tách #\(idx + 1)") {
                                    placeSticker(created)
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                        resetStripZoom()
                                        activeDrawer = .stickers
                                        stickerCategory = .myStickers
                                    }
                                }
                            }
                        }
                        if slot.aiStyledImage != nil {
                            Button(slot.isAIStyleActive ? "Dùng lại ảnh gốc" : "Bật ảnh chân dung AI") {
                                toggleSlotAIStyle(idx)
                            }
                        }
                    }
                    Button("Hủy", role: .cancel) {}
                }
            }
            .compatibleSingleImagePicker(
                isPresented: $showReplacePhotoPicker,
                selection: $replacePhotoItem
            ) { pickedUI in
                guard let idx = selectedSlotForAction else { return }
                if let cg = Self.normalizedUprightCGImage(pickedUI, maxSide: 2048) {
                    viewModel.replacePhotoboothSlot(idx, cgImage: cg)
                    baseStripRevision &+= 1
                }
            }
            .onChangeCompatible(of: replacePhotoItem) { item in
                guard let item, let idx = selectedSlotForAction else { return }
                replacePhotoItem = nil
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self) else { return }
                    let normalized: CGImage? = await Task.detached(priority: .userInitiated) {
                        autoreleasepool {
                            guard let ui = UIImage(data: data) else { return nil }
                            return Self.normalizedUprightCGImage(ui, maxSide: 2048)
                        }
                    }.value
                    if let cg = normalized {
                        await MainActor.run {
                            viewModel.replacePhotoboothSlot(idx, cgImage: cg)
                            baseStripRevision &+= 1
                        }
                    }
                }
            }
            .onChangeCompatible(of: poolPickerItems) { items in
                guard !items.isEmpty else { return }
                let pickedItems = items
                poolPickerItems = []
                Task {
                    var rawDatas: [Data] = []
                    rawDatas.reserveCapacity(pickedItems.count)
                    for it in pickedItems {
                        if let data = try? await it.loadTransferable(type: Data.self) {
                            rawDatas.append(data)
                        }
                    }
                    let loaded: [CGImage] = await Task.detached(priority: .userInitiated) {
                        var out: [CGImage] = []
                        out.reserveCapacity(rawDatas.count)
                        for data in rawDatas {
                            autoreleasepool {
                                if let ui = UIImage(data: data),
                                   let normalized = Self.normalizedUprightCGImage(ui, maxSide: 2048) {
                                    out.append(normalized)
                                }
                            }
                        }
                        return out
                    }.value
                    if !loaded.isEmpty {
                        await MainActor.run {
                            viewModel.importPhotoboothPhotos(loaded, openEditorIfReady: false)
                            baseStripRevision &+= 1
                            runVisionQualityEvaluation(autoAssignBest: false)
                        }
                    }
                }
            }
            .sheet(isPresented: $showMoreOptionsSheet) {
                moreOptionsSheet
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showSlotCropAdjuster) {
                slotCropEditorSheet
                    .presentationDetents([.height(225)])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showShareSheet, onDismiss: {
                shareImage = nil
            }) {
                if let shareImage {
                    PhotoboothShareSheet(items: [shareImage])
                }
            }
            .sheet(isPresented: $showColorPrintSheet, onDismiss: {
                printPreviewTask?.cancel()
                printPreviewTask = nil
                printPreviewImage = nil
            }) {
                colorPrintExportSheet
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .fullScreenCover(isPresented: $showTimelapseSheet) {
                PhotoboothTimelapsePreviewSheet(
                    viewModel: viewModel,
                    assetManager: assetManager
                )
            }
            .onAppear {
                lastRenderedCaption = viewModel.photoboothStripConfig.customCaption
                lastRenderedIntensity = viewModel.photoboothStripConfig.colorLookIntensity
                focusedSlotIndex = viewModel.photoboothSelectedTakeIDs.firstIndex(where: { $0 == nil })
                    ?? min(focusedSlotIndex, max(0, viewModel.photoboothStripConfig.layout.slotCount - 1))
                if viewModel.photoboothEditorShouldStartOnSelection {
                    activeDrawer = .select
                } else {
                    scheduleBaseStripPreviewRender(debounced: false)
                    refreshVisionSlotAnchors(force: true)
                }
                let shouldAutoPick = viewModel.photoboothCapturedTakes.count > viewModel.photoboothStripConfig.layout.slotCount
                    && !viewModel.photoboothHasAutoRankedCurrentPool
                if viewModel.photoboothCapturedTakes.count > 1 {
                    runVisionQualityEvaluation(autoAssignBest: shouldAutoPick)
                }
            }
            .onChangeCompatible(of: activeDrawer) { newDrawer in
                if newDrawer != .select {
                    // Chỉ kết xuất bản xem trước chất lượng cao & phân tích Vision neo sticker KHI rời màn hình Chọn ảnh
                    scheduleBaseStripPreviewRender(debounced: false)
                    refreshVisionSlotAnchors(force: true)
                } else {
                    stripPreviewRenderTask?.cancel()
                    visionAnchorTask?.cancel()
                }
            }
            .onDisappear {
                visionAnchorTask?.cancel()
                visionAnchorTask = nil
                stripPreviewRenderTask?.cancel()
                stripPreviewRenderTask = nil
                stylizeTask?.cancel()
                stylizeTask = nil
                qualityRankTask?.cancel()
                qualityRankTask = nil
                backdropTask?.cancel()
                backdropTask = nil
                printPreviewTask?.cancel()
                printPreviewTask = nil
            }
            .onChangeCompatible(of: viewModel.photoboothStripConfig) { newConfig in
                justSavedStrip = false
                focusedSlotIndex = min(focusedSlotIndex, max(0, newConfig.layout.slotCount - 1))
                let captionChanged = (newConfig.customCaption != lastRenderedCaption)
                let qrTextChanged = (newConfig.qrPayload != lastRenderedQRPayload)
                let subtitleChanged = (newConfig.footerSubtitle != lastRenderedFooterSubtitle)
                let intensityChanged = abs(newConfig.colorLookIntensity - lastRenderedIntensity) > 0.001
                lastRenderedCaption = newConfig.customCaption
                lastRenderedQRPayload = newConfig.qrPayload
                lastRenderedFooterSubtitle = newConfig.footerSubtitle
                lastRenderedIntensity = newConfig.colorLookIntensity
                if activeDrawer != .select {
                    scheduleBaseStripPreviewRender(debounced: captionChanged || qrTextChanged || subtitleChanged || intensityChanged)
                    refreshVisionSlotAnchors(force: false)
                }
            }
            .onChangeCompatible(of: viewModel.photoboothSlotsRevision) { _ in
                justSavedStrip = false
                guard activeDrawer != .select else { return }
                scheduleBaseStripPreviewRender(debounced: false)
                refreshVisionSlotAnchors(force: true)
            }
            .onChangeCompatible(of: baseStripRevision) { _ in
                justSavedStrip = false
                guard activeDrawer != .select else { return }
                scheduleBaseStripPreviewRender(debounced: false)
                refreshVisionSlotAnchors(force: true)
            }
        }
    }

    private var busyOverlayText: String {
        if isSavingStrip { return "Đang lưu ảnh 300 DPI..." }
        if isApplyingBackdrop { return "Đang tách nền studio..." }
        if isStylizingSlots { return "Đang áp dụng phong cách..." }
        return "Đang xử lý tài nguyên..."
    }

    // MARK: - 1. Calm 3-Zone Top Header Bar

    private var calmTopHeaderBar: some View {
        let layout = viewModel.photoboothStripConfig.layout
        let frame = viewModel.photoboothStripConfig.frameStyle
        let headerTitle: String = {
            if activeDrawer == .select {
                return "Chọn ảnh (\(viewModel.photoboothFilledCount)/\(layout.slotCount))"
            }
            if viewModel.photoboothStripConfig.customBackgroundHex != nil {
                return "\(layout.shortBadge) · Khớp màu ảnh"
            }
            return "\(layout.shortBadge) · \(frame.displayName)"
        }()

        return HStack(spacing: 8) {
            Button(action: {
                viewModel.isShowingPhotoboothEditor = false
                dismiss()
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .frame(width: 36, height: 36)
                    .background(
                        Circle()
                            .fill(AlignTheme.studioSurface)
                            .overlay(Circle().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                    )
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Đóng màn hình Photobooth")

            Spacer(minLength: 4)

            Text(headerTitle)
                .font(.system(size: 13.5, weight: .medium, design: .rounded))
                .foregroundColor(AlignTheme.studioInkPrimary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button(action: {
                HapticFeedbackService.shared.triggerSelectionChange()
                showMoreOptionsSheet = true
            }) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .frame(width: 36, height: 36)
                    .background(
                        Circle()
                            .fill(AlignTheme.studioSurface)
                            .overlay(Circle().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                    )
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tùy chọn bản in")

            Button(action: {
                HapticFeedbackService.shared.triggerSelectionChange()
                showSaveChoiceDialog = true
            }) {
                HStack(spacing: 4.5) {
                    if justSavedStrip {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11.5, weight: .bold))
                    }
                    Text(justSavedStrip ? "Đã lưu" : "Lưu")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                }
                .foregroundColor(justSavedStrip ? AlignTheme.studioInkPrimary : AlignTheme.studioActivePillInk)
                .padding(.horizontal, 15)
                .frame(minWidth: 44, minHeight: 36)
                .background(
                    Capsule()
                        .fill(justSavedStrip ? AlignTheme.studioPositive : AlignTheme.studioActivePillFill)
                )
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isSavingStrip || viewModel.photoboothFilledCount == 0)
            .confirmationDialog(
                "Chọn kiểu lưu",
                isPresented: $showSaveChoiceDialog,
                titleVisibility: .visible
            ) {
                Button("Lưu ảnh") {
                    saveStrip()
                }
                Button("Lưu để in máy in màu") {
                    openColorPrintSheet()
                }
                Button("Hủy", role: .cancel) {}
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 4)
    }

    // MARK: - 2. Spacious Zoomable Strip Stage (Slot Focus + Badges + Interactive Stickers)

    private var zoomableStripStage: some View {
        let layout = viewModel.photoboothStripConfig.layout
        let stripAspect = layout.aspectRatio
        let isEditingStickers = (activeDrawer == .stickers)
        let isSlotFocusMode = (activeDrawer == .select || (activeDrawer == .colorBackdrop && colorSubTab == .backdrop))
        let isZoomedIn = stripZoomScale > 1.02

        return GeometryReader { geo in
            let padX: CGFloat = activeDrawer == nil ? 16 : 20
            let padY: CGFloat = activeDrawer == nil ? 10 : 6
            let availW = max(1, geo.size.width - padX * 2)
            let availH = max(1, geo.size.height - padY * 2)
            let stripW = min(availW, availH * stripAspect)
            let stripH = stripW / max(0.2, stripAspect)
            let stripSize = CGSize(width: stripW, height: stripH)
            let slotRects = layout.slotRects(
                in: stripSize,
                marginScale: viewModel.photoboothStripConfig.marginScale
            )

            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        guard !isEditingStickers && activeDrawer != .select else { return }
                        toggleSimpleCenterZoom()
                    }
                    .onTapGesture(count: 1) {
                        selectedStickerID = nil
                    }

                ZStack {
                    if let cachedBaseStripImage {
                        Image(uiImage: cachedBaseStripImage)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: stripSize.width, height: stripSize.height)
                    } else {
                        Rectangle()
                            .fill(AlignTheme.studioSurface)
                            .frame(width: stripSize.width, height: stripSize.height)
                    }

                    // Vùng tương tác từng khung ảnh (hỗ trợ cả 2×4 & 2×4 Đôi)
                    ForEach(Array(slotRects.enumerated()), id: \.offset) { rectIdx, r in
                        let photoIdx = layout.photoIndex(forRenderedRectIndex: rectIdx)
                        let isFocused = isSlotFocusMode && photoIdx == focusedSlotIndex

                        ZStack(alignment: .topLeading) {
                            Color.clear
                                .contentShape(Rectangle())

                            if isSlotFocusMode && rectIdx < layout.slotCount {
                                Text("\(photoIdx + 1)")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(isFocused ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                                    .frame(width: 20, height: 20)
                                    .background(
                                        Circle()
                                            .fill(isFocused ? AlignTheme.studioActivePillFill : AlignTheme.studioCanvas.opacity(0.68))
                                    )
                                    .padding(4)
                            }
                        }
                        .frame(width: r.width, height: r.height)
                        .overlay {
                            if isFocused {
                                Rectangle()
                                    .stroke(AlignTheme.studioInkPrimary, lineWidth: 1.5)
                            }
                        }
                        .position(x: r.midX, y: r.midY)
                        .onTapGesture(count: 2) {
                            guard !isEditingStickers && activeDrawer != .select else { return }
                            toggleZoomFocusedOn(pointInStrip: CGPoint(x: r.midX, y: r.midY), stripSize: stripSize, viewportSize: geo.size)
                        }
                        .onTapGesture(count: 1) {
                            if selectedStickerID != nil {
                                selectedStickerID = nil
                            } else if isSlotFocusMode {
                                HapticFeedbackService.shared.triggerSelectionChange()
                                focusedSlotIndex = photoIdx
                            } else if !isEditingStickers && stripZoomScale <= 1.04 {
                                focusedSlotIndex = photoIdx
                                selectedSlotForAction = photoIdx
                                showSlotActionDialog = true
                            }
                        }
                    }

                    // Lớp Sticker tương tác kéo / phóng / xoay
                    ForEach($viewModel.photoboothPlacedStickers) { $sticker in
                        InteractiveStickerView(
                            sticker: $sticker,
                            stripSize: stripSize,
                            assetManager: assetManager,
                            isSelected: selectedStickerID == sticker.id,
                            interactionEnabled: (stripZoomScale <= 1.04 && activeDrawer != .select),
                            onSelect: { selectedStickerID = sticker.id },
                            onDelete: {
                                pushStickerUndoSnapshot()
                                viewModel.photoboothPlacedStickers.removeAll { $0.id == sticker.id }
                                selectedStickerID = nil
                            },
                            onDuplicate: { duplicateSticker(sticker) }
                        )
                    }
                }
                .frame(width: stripSize.width, height: stripSize.height)
                .clipShape(Rectangle())
                .shadow(color: Color.black.opacity(0.60), radius: 20, y: 8)
                .scaleEffect(stripZoomScale)
                .offset(stripPanOffset)

                if isZoomedIn {
                    VStack {
                        Button(action: {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                resetStripZoom()
                            }
                        }) {
                            HStack(spacing: 6) {
                                Text(String(format: "%.1fx", stripZoomScale))
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                Text("Thu gọn")
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                            }
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(
                                Capsule()
                                    .fill(AlignTheme.studioSurface.opacity(0.92))
                                    .overlay(Capsule().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                        Spacer()
                    }
                    .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .coordinateSpace(name: "photoboothStripCanvasSpace")
            .contentShape(Rectangle())
            .gesture(
                MagnificationGesture()
                    .onChanged { val in
                        guard !isEditingStickers && selectedStickerID == nil && activeDrawer != .select else { return }
                        let nextScale = min(max(stripLastZoomScale * val, 1.0), 4.5)
                        stripZoomScale = nextScale
                        if nextScale <= 1.02 {
                            stripPanOffset = .zero
                        } else {
                            let ratio = nextScale / max(1.0, stripLastZoomScale)
                            let scaled = CGSize(
                                width: stripLastPanOffset.width * ratio,
                                height: stripLastPanOffset.height * ratio
                            )
                            stripPanOffset = clampStripPan(scaled, stripSize: stripSize, viewportSize: geo.size, scale: nextScale)
                        }
                    }
                    .onEnded { _ in
                        guard !isEditingStickers && selectedStickerID == nil && activeDrawer != .select else { return }
                        if stripZoomScale < 1.05 {
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                                resetStripZoom()
                            }
                        } else {
                            stripLastZoomScale = stripZoomScale
                            stripPanOffset = clampStripPan(stripPanOffset, stripSize: stripSize, viewportSize: geo.size, scale: stripZoomScale)
                            stripLastPanOffset = stripPanOffset
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named("photoboothStripCanvasSpace"))
                    .onChanged { val in
                        guard !isEditingStickers && selectedStickerID == nil && stripZoomScale > 1.02 else { return }
                        let raw = CGSize(
                            width: stripLastPanOffset.width + val.translation.width,
                            height: stripLastPanOffset.height + val.translation.height
                        )
                        stripPanOffset = clampStripPan(raw, stripSize: stripSize, viewportSize: geo.size, scale: stripZoomScale)
                    }
                    .onEnded { _ in
                        guard !isEditingStickers && selectedStickerID == nil && stripZoomScale > 1.02 else { return }
                        stripLastPanOffset = stripPanOffset
                    }
            )
        }
    }

    // MARK: - 3. Clean 5-Tab Bottom Action Bar (Chọn ảnh · Khung · Màu & Nền · Sticker · Video)

    private var calmBottomActionBar: some View {
        HStack(spacing: 0) {
            bottomBarItem(icon: "photo.stack", title: "Chọn ảnh") {
                HapticFeedbackService.shared.triggerSelectionChange()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    resetStripZoom()
                    activeDrawer = .select
                }
            }

            bottomBarItem(icon: "rectangle.portrait.on.rectangle.portrait", title: "Khung") {
                HapticFeedbackService.shared.triggerSelectionChange()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    activeDrawer = .frames
                }
            }

            bottomBarItem(icon: "circle.lefthalf.filled", title: "Màu & Nền") {
                HapticFeedbackService.shared.triggerSelectionChange()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    resetStripZoom()
                    activeDrawer = .colorBackdrop
                }
            }

            bottomBarItem(icon: "face.smiling", title: "Sticker") {
                HapticFeedbackService.shared.triggerSelectionChange()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    resetStripZoom()
                    activeDrawer = .stickers
                }
            }

            bottomBarItem(icon: "play.rectangle", title: "Video", disabled: viewModel.photoboothFilledCount == 0) {
                HapticFeedbackService.shared.triggerLight()
                showTimelapseSheet = true
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(
            AlignTheme.studioSurface
                .overlay(alignment: .top) {
                    Rectangle().fill(AlignTheme.studioHairlineSubtle).frame(height: 0.5)
                }
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func bottomBarItem(icon: String, title: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .regular))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .lineLimit(1)
            }
            .foregroundColor(disabled ? AlignTheme.studioInkTertiary : AlignTheme.studioInkPrimary)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    // MARK: - 3B. Dedicated Zero-Lag 120 FPS Post-Capture Selection Workspace (Kiosk 2-Zone)

    private var dedicatedPostCaptureSelectionWorkspace: some View {
        let layout = viewModel.photoboothStripConfig.layout
        let takes = viewModel.photoboothCapturedTakes
        let filled = viewModel.photoboothFilledCount
        let totalSlots = layout.slotCount
        let safeFocusedIdx = min(max(0, focusedSlotIndex), max(0, totalSlots - 1))
        let focusedSlot: PhotoboothSlotPhoto? = (safeFocusedIdx < viewModel.photoboothSlots.count) ? viewModel.photoboothSlots[safeFocusedIdx] : nil
        let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: takes.count >= 10 ? 4 : 3)

        return GeometryReader { outerGeo in
            let stageHeight = min(max(190, outerGeo.size.height * 0.36), 310)

            VStack(spacing: 0) {
                // 1. Thanh đỉnh gọn gàng: Đóng · Chọn ảnh (4/6) · Tiếp tục →
                HStack(spacing: 8) {
                    Button(action: {
                        viewModel.isShowingPhotoboothEditor = false
                        dismiss()
                    }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .frame(width: 36, height: 36)
                            .background(
                                Circle()
                                    .fill(AlignTheme.studioSurface)
                                    .overlay(Circle().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                            )
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Quay lại camera Photobooth")

                    Spacer(minLength: 4)

                    VStack(spacing: 1) {
                        Text("Chọn ảnh (\(filled)/\(totalSlots))")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                        Text(layout.displayName)
                            .font(.system(size: 11, weight: .regular, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkSecondary)
                    }

                    Spacer(minLength: 4)

                    Button(action: {
                        HapticFeedbackService.shared.triggerSelectionChange()
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            activeDrawer = nil
                        }
                    }) {
                        Text("Tiếp tục")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(filled > 0 ? AlignTheme.studioActivePillInk : AlignTheme.studioInkTertiary)
                            .padding(.horizontal, 16)
                            .frame(minWidth: 44, minHeight: 36)
                            .background(
                                Capsule().fill(filled > 0 ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated)
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(filled == 0)
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 6)

                // 2. Khu vực xem trước bố cục 120 FPS (SwiftUI thuần + thumbnail cache 280px — 0ms lag!)
                fastSelectionStripStage(layout: layout, focusedIdx: safeFocusedIdx)
                    .frame(height: stageHeight)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)

                // 3. Thanh công cụ ô đang chọn (1 hàng duy nhất, gọn & dễ bấm)
                HStack(spacing: 6) {
                    Text("Ô #\(safeFocusedIdx + 1)")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(Capsule().fill(AlignTheme.studioElevated))

                    Spacer(minLength: 4)

                    if let focusedSlot {
                        Button(action: {
                            viewModel.toggleMirrorPhotoboothSlot(at: safeFocusedIdx)
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                                    .font(.system(size: 11, weight: .medium))
                                Text(focusedSlot.isMirrored ? "Đã lật" : "Lật")
                                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            }
                            .foregroundColor(focusedSlot.isMirrored ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 32)
                            .background(
                                Capsule().fill(focusedSlot.isMirrored ? AlignTheme.studioActivePillFill : AlignTheme.studioSurface)
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            HapticFeedbackService.shared.triggerSelectionChange()
                            showSlotCropAdjuster = true
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "crop")
                                    .font(.system(size: 11, weight: .medium))
                                Text("Căn khung")
                                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            }
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 32)
                            .background(Capsule().fill(AlignTheme.studioSurface))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            viewModel.retakePhotoboothSlot(safeFocusedIdx)
                            dismiss()
                        }) {
                            Text("Chụp lại")
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 32)
                                .background(Capsule().fill(AlignTheme.studioSurface))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button(action: {
                            viewModel.retakePhotoboothSlot(safeFocusedIdx)
                            dismiss()
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "camera")
                                    .font(.system(size: 11, weight: .medium))
                                Text("Chụp thêm ô #\(safeFocusedIdx + 1)")
                                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            }
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 32)
                            .background(Capsule().fill(AlignTheme.studioSurface))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)

                // 4. Khay lưới ảnh vừa chụp rộng rãi, chạm 1 lần để gán / bỏ chọn cực mượt
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Button(action: {
                            runVisionQualityEvaluation(autoAssignBest: true, userInitiated: true)
                        }) {
                            HStack(spacing: 4) {
                                if isRankingTakes {
                                    ProgressView()
                                        .progressViewStyle(CircularProgressViewStyle(tint: AlignTheme.studioInkPrimary))
                                        .scaleEffect(0.72)
                                } else {
                                    Image(systemName: "wand.and.stars")
                                        .font(.system(size: 11.5, weight: .medium))
                                }
                                Text("Tự chọn")
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                            }
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 34)
                            .background(Capsule().fill(AlignTheme.studioElevated))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(takes.isEmpty || isRankingTakes)

                        PhotosPicker(
                            selection: $poolPickerItems,
                            maxSelectionCount: max(10, layout.slotCount * 2),
                            matching: .images
                        ) {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Thư viện")
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                            }
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 34)
                            .background(Capsule().fill(AlignTheme.studioElevated))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }

                        Menu {
                            ForEach(PhotoboothLayout.allCases) { lay in
                                Button(action: {
                                    viewModel.selectPhotoboothLayout(lay)
                                    focusedSlotIndex = viewModel.photoboothSelectedTakeIDs.firstIndex(where: { $0 == nil }) ?? 0
                                }) {
                                    if lay == layout {
                                        Label("\(lay.shortBadge) (\(lay.slotCount) ảnh)", systemImage: "checkmark")
                                    } else {
                                        Text("\(lay.shortBadge) (\(lay.slotCount) ảnh)")
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(layout.shortBadge)
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 34)
                            .background(Capsule().fill(AlignTheme.studioElevated))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }

                        Spacer(minLength: 2)

                        if filled > 0 {
                            Button(action: {
                                hasUserEditedSelection = true
                                viewModel.clearPhotoboothSelection()
                                focusedSlotIndex = 0
                            }) {
                                Text("Bỏ chọn")
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                    .foregroundColor(AlignTheme.studioInkSecondary)
                                    .padding(.horizontal, 8)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 6)

                    if takes.isEmpty {
                        VStack(spacing: 8) {
                            Text("Chưa có ảnh nào trong phiên chụp.")
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkSecondary)
                            Text("Bấm Chụp thêm hoặc chọn ảnh từ Thư viện.")
                                .font(.system(size: 12, weight: .regular, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkTertiary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVGrid(columns: gridColumns, spacing: 8) {
                                ForEach(takes) { take in
                                    let assignedIdx = viewModel.photoboothSelectedTakeIDs.firstIndex(of: take.id)
                                    takeContactSheetCell(take: take, assignedSlotIndex: assignedIdx)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.bottom, 16)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .background(
                    AlignTheme.studioSurface
                        .overlay(alignment: .top) {
                            Rectangle().fill(AlignTheme.studioHairlineSubtle).frame(height: 0.5)
                        }
                        .ignoresSafeArea(edges: .bottom)
                )
            }
        }
    }

    /// Bản xem trước bố cục siêu nhẹ (120 FPS) dùng thuần SwiftUI + thumbnail cache 280px cho màn hình Chọn ảnh.
    private func fastSelectionStripStage(layout: PhotoboothLayout, focusedIdx: Int) -> some View {
        let frame = viewModel.photoboothStripConfig.frameStyle
        let aspect = layout.aspectRatio

        return GeometryReader { geo in
            let availW = max(1, geo.size.width)
            let availH = max(1, geo.size.height)
            let stripW = min(availW, availH * aspect)
            let stripH = stripW / max(0.2, aspect)
            let stripSize = CGSize(width: stripW, height: stripH)
            let slotRects = layout.slotRects(
                in: stripSize,
                marginScale: viewModel.photoboothStripConfig.marginScale
            )

            ZStack {
                ZStack {
                    if let texName = frame.bundledTextureFilename,
                       let texImg = PhotoboothAssetManager.shared.bundledFrameTextureImage(filename: texName) {
                        Image(uiImage: texImg)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: stripSize.width, height: stripSize.height)
                            .clipped()
                    } else {
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: frame.swatchColors,
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: stripSize.width, height: stripSize.height)
                    }

                    ForEach(Array(slotRects.enumerated()), id: \.offset) { rectIdx, r in
                        let photoIdx = layout.photoIndex(forRenderedRectIndex: rectIdx)
                        let slot: PhotoboothSlotPhoto? = photoIdx < viewModel.photoboothSlots.count ? viewModel.photoboothSlots[photoIdx] : nil
                        let isFocused = (photoIdx == focusedIdx)
                        let isPrimaryOccurrence = (rectIdx < layout.slotCount)

                        ZStack {
                            if let slot {
                                let thumb = PhotoboothAssetManager.shared.cachedTakeThumbnail(
                                    takeID: slot.takeID ?? slot.id,
                                    cgImage: slot.displayImage,
                                    variantKey: "\(slot.studioBackdrop.rawValue)_\(slot.isAIStyleActive)",
                                    maxSide: 320
                                )
                                Image(uiImage: thumb)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .scaleEffect(x: (slot.isMirrored ? -1 : 1) * slot.zoomScale, y: slot.zoomScale)
                                    .offset(
                                        x: slot.cropOffsetX * r.width * 0.28,
                                        y: slot.cropOffsetY * r.height * 0.28
                                    )
                                    .frame(width: r.width, height: r.height)
                                    .clipped()
                            } else {
                                Rectangle()
                                    .fill(frame.usesLightInk ? Color.white.opacity(0.12) : Color.black.opacity(0.10))
                                    .overlay {
                                        if isPrimaryOccurrence {
                                            VStack(spacing: 2) {
                                                Image(systemName: "plus")
                                                    .font(.system(size: 11, weight: .semibold))
                                                Text("\(photoIdx + 1)")
                                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                            }
                                            .foregroundColor(frame.usesLightInk ? .white.opacity(0.75) : .black.opacity(0.60))
                                        }
                                    }
                            }

                            if isPrimaryOccurrence && slot != nil {
                                VStack {
                                    HStack {
                                        Text("\(photoIdx + 1)")
                                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                            .foregroundColor(isFocused ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                                            .frame(width: 18, height: 18)
                                            .background(
                                                Circle().fill(isFocused ? AlignTheme.studioActivePillFill : AlignTheme.studioCanvas.opacity(0.72))
                                            )
                                        Spacer()
                                        if isFocused {
                                            Button(action: {
                                                hasUserEditedSelection = true
                                                if photoIdx < viewModel.photoboothSelectedTakeIDs.count,
                                                   let tid = viewModel.photoboothSelectedTakeIDs[photoIdx] {
                                                    viewModel.toggleTakeInPhotoboothSelection(takeID: tid, focusedSlotIndex: photoIdx)
                                                }
                                            }) {
                                                Image(systemName: "xmark")
                                                    .font(.system(size: 8.5, weight: .bold))
                                                    .foregroundColor(AlignTheme.studioInkPrimary)
                                                    .frame(width: 18, height: 18)
                                                    .background(Circle().fill(AlignTheme.studioCanvas.opacity(0.78)))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(3)
                                    Spacer()
                                }
                            }
                        }
                        .frame(width: r.width, height: r.height)
                        .overlay {
                            if isFocused && isPrimaryOccurrence {
                                Rectangle()
                                    .stroke(AlignTheme.studioInkPrimary, lineWidth: 2.0)
                            }
                        }
                        .contentShape(Rectangle())
                        .position(x: r.midX, y: r.midY)
                        .onTapGesture {
                            HapticFeedbackService.shared.triggerSelectionChange()
                            focusedSlotIndex = photoIdx
                        }
                    }
                }
                .frame(width: stripSize.width, height: stripSize.height)
                .clipShape(Rectangle())
                .shadow(color: Color.black.opacity(0.50), radius: 14, y: 5)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private var slotCropEditorSheet: some View {
        let totalSlots = viewModel.photoboothStripConfig.layout.slotCount
        let safeIdx = min(max(0, focusedSlotIndex), max(0, totalSlots - 1))
        let slot: PhotoboothSlotPhoto? = safeIdx < viewModel.photoboothSlots.count ? viewModel.photoboothSlots[safeIdx] : nil

        return NavigationStack {
            VStack(spacing: 12) {
                if let slot {
                    slotCropSlidersRow(slot: slot, slotIndex: safeIdx)
                } else {
                    Text("Chưa có ảnh trong ô #\(safeIdx + 1).")
                        .font(.system(size: 13, weight: .regular, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(AlignTheme.studioCanvas.ignoresSafeArea())
            .navigationTitle("Căn khung ô #\(safeIdx + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatibleTopBarTrailing) {
                    Button("Xong") {
                        showSlotCropAdjuster = false
                    }
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                }
            }
            .preferredColorScheme(.dark)
        }
    }

    // MARK: - 4. Focused On-Demand Drawers (Single-Level Surface, Zero Stacked Panels)

    @ViewBuilder
    private func focusedDrawerContainer(_ drawer: PhotoboothFocusedDrawer) -> some View {
        VStack(spacing: 0) {
            switch drawer {
            case .select:
                EmptyView()
            case .frames:
                framesFocusedDrawer
            case .colorBackdrop:
                colorBackdropFocusedDrawer
            case .stickers:
                stickersFocusedDrawer
            }
        }
        .background(
            AlignTheme.studioSurface
                .overlay(alignment: .top) {
                    Rectangle().fill(AlignTheme.studioHairlineSubtle).frame(height: 0.5)
                }
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func slotCropSlidersRow(slot: PhotoboothSlotPhoto, slotIndex: Int) -> some View {
        let zoomBinding = Binding<Double>(
            get: { Double(slot.zoomScale) },
            set: { newZoom in
                viewModel.updatePhotoboothSlotCrop(
                    at: slotIndex,
                    offsetX: slot.cropOffsetX,
                    offsetY: slot.cropOffsetY,
                    zoomScale: CGFloat(newZoom)
                )
            }
        )
        let offsetXBinding = Binding<Double>(
            get: { Double(slot.cropOffsetX) },
            set: { newX in
                viewModel.updatePhotoboothSlotCrop(
                    at: slotIndex,
                    offsetX: CGFloat(newX),
                    offsetY: slot.cropOffsetY,
                    zoomScale: slot.zoomScale
                )
            }
        )
        let offsetYBinding = Binding<Double>(
            get: { Double(slot.cropOffsetY) },
            set: { newY in
                viewModel.updatePhotoboothSlotCrop(
                    at: slotIndex,
                    offsetX: slot.cropOffsetX,
                    offsetY: CGFloat(newY),
                    zoomScale: slot.zoomScale
                )
            }
        )

        return VStack(spacing: 6) {
            HStack(spacing: 10) {
                Text("Thu phóng")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .frame(width: 58, alignment: .leading)
                Slider(value: zoomBinding, in: 1.0...2.0)
                    .tint(AlignTheme.studioInkPrimary)
                Text(String(format: "%.1fx", slot.zoomScale))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .frame(width: 34, alignment: .trailing)
            }

            HStack(spacing: 10) {
                Text("Ngang")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .frame(width: 40, alignment: .leading)
                Slider(value: offsetXBinding, in: -1.0...1.0)
                    .tint(AlignTheme.studioInkPrimary)

                Text("Dọc")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .frame(width: 28, alignment: .leading)
                Slider(value: offsetYBinding, in: -1.0...1.0)
                    .tint(AlignTheme.studioInkPrimary)

                Button("Đặt lại") {
                    viewModel.updatePhotoboothSlotCrop(at: slotIndex, offsetX: 0, offsetY: 0, zoomScale: 1.0)
                }
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundColor(AlignTheme.studioInkPrimary)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AlignTheme.studioCanvas.opacity(0.65))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5)
                )
        )
    }

    private func takeContactSheetCell(take: PhotoboothCaptureTake, assignedSlotIndex: Int?) -> some View {
        let isSelected = (assignedSlotIndex != nil)
        let isInFocusedSlot = (assignedSlotIndex == focusedSlotIndex)
        let isBackdropBusy = viewModel.photoboothProcessingBackdropTakeIDs.contains(take.id)
        let thumbImage = PhotoboothAssetManager.shared.cachedTakeThumbnail(
            takeID: take.id,
            cgImage: take.displayImage,
            variantKey: "\(take.studioBackdrop.rawValue)_\(take.isAIStyleActive)",
            maxSide: 280
        )

        return Button(action: {
            hasUserEditedSelection = true
            let wasAssignedAt = assignedSlotIndex
            viewModel.toggleTakeInPhotoboothSelection(takeID: take.id, focusedSlotIndex: focusedSlotIndex)
            if let freedSlot = wasAssignedAt {
                focusedSlotIndex = freedSlot
            } else if let nextEmpty = viewModel.photoboothSelectedTakeIDs.firstIndex(where: { $0 == nil }) {
                focusedSlotIndex = nextEmpty
            }
        }) {
            ZStack {
                Color.clear
                    .aspectRatio(3.0 / 4.0, contentMode: .fit)
                    .overlay {
                        Image(uiImage: thumbImage)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .scaleEffect(x: take.isMirrored ? -1 : 1, y: 1)
                    }
                    .clipped()

                if isSelected {
                    Color.black.opacity(isInFocusedSlot ? 0.08 : 0.22)
                }

                // Chỉ số thứ tự khung trắng sắc nét góc phải + tiến trình tách nền nếu đang xử lý
                VStack {
                    HStack {
                        if isBackdropBusy {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: AlignTheme.studioInkPrimary))
                                .scaleEffect(0.65)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(AlignTheme.studioCanvas.opacity(0.72)))
                                .padding(5)
                        }
                        Spacer()
                        if let slotIdx = assignedSlotIndex {
                            Text("\(slotIdx + 1)")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundColor(AlignTheme.studioActivePillInk)
                                .frame(width: 24, height: 24)
                                .background(Circle().fill(AlignTheme.studioActivePillFill))
                                .padding(6)
                        } else {
                            Circle()
                                .stroke(Color.white.opacity(0.62), lineWidth: 1.2)
                                .background(Circle().fill(Color.black.opacity(0.28)))
                                .frame(width: 22, height: 22)
                                .padding(6)
                        }
                    }

                    Spacer()

                    // Nhãn chất lượng trung tính từ Vision (Rõ nét · Nhắm mắt · Hơi mờ)
                    if let hint = take.quality?.hintLabel, !hint.isEmpty {
                        HStack {
                            Text(hint)
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundColor(
                                    (take.quality?.isBlinkSuspected == true || take.quality?.isBlurrySuspected == true)
                                        ? AlignTheme.studioInkSecondary
                                        : AlignTheme.studioInkPrimary
                                )
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(AlignTheme.studioCanvas.opacity(0.76)))
                            Spacer()
                        }
                        .padding(5)
                    }
                }
            }
            .background(AlignTheme.studioCanvas)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        isInFocusedSlot
                            ? AlignTheme.studioInkPrimary
                            : (isSelected ? AlignTheme.studioInkPrimary.opacity(0.65) : AlignTheme.studioHairlineSubtle),
                        lineWidth: isInFocusedSlot ? 2.0 : (isSelected ? 1.2 : 0.5)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            ForEach(0..<viewModel.photoboothStripConfig.layout.slotCount, id: \.self) { idx in
                Button("Đặt vào ô #\(idx + 1)") {
                    hasUserEditedSelection = true
                    viewModel.assignTakeToPhotoboothSlot(takeID: take.id, slotIndex: idx)
                    focusedSlotIndex = idx
                }
            }
            Button("Lật gương ngang") {
                viewModel.updatePhotoboothTake(take.id) { $0.isMirrored.toggle() }
            }
            Button("Xóa ảnh này khỏi kho", role: .destructive) {
                viewModel.removePhotoboothTake(take.id)
            }
        }
    }

    // MARK: Drawer 2 — Khung & Bố cục (10 Layouts + 72 Curated Frames + Print Details Shortcut)
    private var framesFocusedDrawer: some View {
        let activeLayout = viewModel.photoboothStripConfig.layout
        let visibleFrames: [PhotoboothFrameStyle] = selectedFrameCategory == .all
            ? PhotoboothFrameStyle.allCases
            : PhotoboothFrameStyle.allCases.filter { $0.category == selectedFrameCategory }

        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text("Khung & Bố cục")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)

                Spacer()

                let qrActive = viewModel.photoboothStripConfig.showQRStamp
                Button(action: {
                    HapticFeedbackService.shared.triggerSelectionChange()
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                        if !qrActive {
                            viewModel.photoboothStripConfig.showQRStamp = true
                            showInlineQRControls = true
                        } else {
                            showInlineQRControls.toggle()
                        }
                    }
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "qrcode")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("QR")
                            .font(.system(size: 12, weight: (qrActive || showInlineQRControls) ? .semibold : .medium, design: .rounded))
                    }
                    .foregroundColor((qrActive || showInlineQRControls) ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                    .padding(.horizontal, 11)
                    .frame(minHeight: 34)
                    .background(Capsule().fill((qrActive || showInlineQRControls) ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(qrActive ? "Tùy chỉnh mã QR trên khung" : "Thêm mã QR vào khung")

                Button(action: {
                    showMoreOptionsSheet = true
                }) {
                    Text("Chữ & QR")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(AlignTheme.studioElevated))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(action: {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        showInlineQRControls = false
                        activeDrawer = nil
                    }
                }) {
                    Text("Xong")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioActivePillInk)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(AlignTheme.studioActivePillFill))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)

            if showInlineQRControls {
                smoothInlineQRPickerContent
                    .transition(.opacity)
            } else {
            // Layouts Row
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(PhotoboothLayout.allCases) { lay in
                        let isSel = activeLayout == lay
                        Button(action: {
                            viewModel.selectPhotoboothLayout(lay)
                        }) {
                            Text(lay.shortBadge)
                                .font(.system(size: 12, weight: isSel ? .semibold : .medium, design: .rounded))
                                .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                                .padding(.horizontal, 13)
                                .frame(minWidth: 44, minHeight: 34)
                                .background(Capsule().fill(isSel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            // 6 Category Tabs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(PhotoboothFrameCategory.allCases) { cat in
                        let isSel = selectedFrameCategory == cat
                        Button(action: {
                            HapticFeedbackService.shared.triggerSelectionChange()
                            selectedFrameCategory = cat
                        }) {
                            VStack(spacing: 4) {
                                Text(cat.rawValue)
                                    .font(.system(size: 12, weight: isSel ? .semibold : .regular, design: .rounded))
                                    .foregroundColor(isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                                Rectangle()
                                    .fill(isSel ? AlignTheme.studioInkPrimary : Color.clear)
                                    .frame(height: 1.5)
                            }
                            .frame(minHeight: 40)
                            .fixedSize(horizontal: true, vertical: false)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            // 72 Curated Frames Strip (Layout-Accurate Previews)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(visibleFrames) { frame in
                        let isSel = viewModel.photoboothStripConfig.frameStyle == frame
                            && viewModel.photoboothStripConfig.customBackgroundHex == nil
                        Button(action: {
                            HapticFeedbackService.shared.triggerSelectionChange()
                            viewModel.photoboothStripConfig.customBackgroundHex = nil
                            viewModel.photoboothStripConfig.frameStyle = frame
                            if frame == .customAITexture && viewModel.photoboothStripConfig.customAITextureFilename == nil {
                                if let firstSaved = assetManager.customAIFrameFilenames.first {
                                    viewModel.photoboothStripConfig.customAITextureFilename = firstSaved
                                } else {
                                    activeDrawer = nil
                                    showMoreOptionsSheet = true
                                }
                            }
                        }) {
                            VStack(spacing: 5) {
                                PhotoboothFrameThumbPreview(
                                    frame: frame,
                                    layout: activeLayout,
                                    width: 58,
                                    height: 76,
                                    isSelected: isSel
                                )

                                Text(frame.displayName)
                                    .font(.system(size: 10.5, weight: isSel ? .semibold : .regular, design: .rounded))
                                    .foregroundColor(isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                                    .lineLimit(1)
                                    .frame(width: 62)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 12)
            }
        }
    }

    private var smoothInlineQRPickerContent: some View {
        let previewPayload: String = {
            let raw = viewModel.photoboothStripConfig.qrPayload.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty { return raw }
            let cap = viewModel.photoboothStripConfig.customCaption.trimmingCharacters(in: .whitespacesAndNewlines)
            return cap.isEmpty ? "ALIGN STUDIO" : cap
        }()

        return VStack(spacing: 12) {
            HStack(spacing: 8) {
                Button(action: {
                    HapticFeedbackService.shared.triggerSelectionChange()
                    withAnimation(.easeInOut(duration: 0.18)) {
                        viewModel.photoboothStripConfig.showQRStamp.toggle()
                    }
                }) {
                    Text(viewModel.photoboothStripConfig.showQRStamp ? "Đang bật QR" : "Đã tắt QR")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(viewModel.photoboothStripConfig.showQRStamp ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .background(
                            Capsule().fill(viewModel.photoboothStripConfig.showQRStamp ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated)
                        )
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                ForEach(PhotoboothQRPosition.allCases) { pos in
                    let isSel = viewModel.photoboothStripConfig.qrPosition == pos
                    Button(action: {
                        HapticFeedbackService.shared.triggerSelectionChange()
                        if !viewModel.photoboothStripConfig.showQRStamp {
                            viewModel.photoboothStripConfig.showQRStamp = true
                        }
                        viewModel.photoboothStripConfig.qrPosition = pos
                    }) {
                        Text(pos.displayName)
                            .font(.system(size: 12, weight: isSel ? .semibold : .regular, design: .rounded))
                            .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated)
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(PhotoboothQRStyle.allCases) { qrStyle in
                        let isSel = viewModel.photoboothStripConfig.qrStyle == qrStyle && viewModel.photoboothStripConfig.showQRStamp
                        Button(action: {
                            HapticFeedbackService.shared.triggerSelectionChange()
                            if !viewModel.photoboothStripConfig.showQRStamp {
                                viewModel.photoboothStripConfig.showQRStamp = true
                            }
                            viewModel.photoboothStripConfig.qrStyle = qrStyle
                        }) {
                            VStack(spacing: 5) {
                                if let qrCG = PhotoboothQRCodeEngine.renderStudioQRCard(
                                    payload: previewPayload,
                                    style: qrStyle,
                                    frameStyle: viewModel.photoboothStripConfig.frameStyle,
                                    pixelSize: 144
                                ) {
                                    Image(uiImage: UIImage(cgImage: qrCG))
                                        .resizable()
                                        .interpolation(.high)
                                        .aspectRatio(1, contentMode: .fit)
                                        .frame(width: 56, height: 56)
                                }
                                Text(qrStyle.displayName)
                                    .font(.system(size: 11, weight: isSel ? .semibold : .regular, design: .rounded))
                                    .foregroundColor(isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(AlignTheme.studioElevated)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioHairlineSubtle, lineWidth: isSel ? 1.4 : 0.5)
                                    )
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            HStack(spacing: 8) {
                Button(action: {
                    if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !pasted.isEmpty {
                        HapticFeedbackService.shared.triggerSelectionChange()
                        viewModel.photoboothStripConfig.showQRStamp = true
                        viewModel.photoboothStripConfig.qrPayload = pasted
                    }
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 12, weight: .medium))
                        Text("Dán link QR")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                    }
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 40)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(AlignTheme.studioElevated))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(action: {
                    showMoreOptionsSheet = true
                }) {
                    Text("Nhập nội dung & Chữ")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 40)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(AlignTheme.studioElevated))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    // MARK: Drawer 3 — Màu & Nền (8 Studio Color Looks + 8 Vision Korean Studio Backdrops + Auto Outfit Color)
    private var colorBackdropFocusedDrawer: some View {
        let activeLook = viewModel.photoboothStripConfig.colorLook
        let focusedBackdrop: PhotoboothStudioBackdrop = {
            if focusedSlotIndex >= 0,
               focusedSlotIndex < viewModel.photoboothSlots.count,
               let slot = viewModel.photoboothSlots[focusedSlotIndex] {
                return slot.studioBackdrop
            }
            return .original
        }()

        return VStack(spacing: 12) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(PhotoboothColorSubTab.allCases) { tab in
                        let isSel = colorSubTab == tab
                        Button(action: {
                            HapticFeedbackService.shared.triggerSelectionChange()
                            colorSubTab = tab
                        }) {
                            Text(tab.rawValue)
                                .font(.system(size: 12, weight: isSel ? .semibold : .medium, design: .rounded))
                                .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                                .padding(.horizontal, 11)
                                .frame(minHeight: 34)
                                .background(
                                    Capsule().fill(isSel ? AlignTheme.studioActivePillFill : Color.clear)
                                )
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer()

                Button(action: {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        activeDrawer = nil
                    }
                }) {
                    Text("Xong")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioActivePillInk)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(AlignTheme.studioActivePillFill))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)

            switch colorSubTab {
            case .colorLook:
                VStack(spacing: 12) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(PhotoboothColorLook.allCases) { look in
                                let isSel = activeLook == look
                                Button(action: {
                                    HapticFeedbackService.shared.triggerSelectionChange()
                                    viewModel.photoboothStripConfig.colorLook = look
                                }) {
                                    VStack(spacing: 6) {
                                        Circle()
                                            .fill(look.swatchColor)
                                            .frame(width: 40, height: 40)
                                            .overlay(
                                                Circle()
                                                    .stroke(
                                                        isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioHairlineSubtle,
                                                        lineWidth: isSel ? 2.0 : 0.5
                                                    )
                                                    .padding(isSel ? -3 : 0)
                                            )
                                            .frame(width: 48, height: 48)

                                        Text(look.displayName)
                                            .font(.system(size: 11, weight: isSel ? .semibold : .regular, design: .rounded))
                                            .foregroundColor(isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                                            .lineLimit(1)
                                    }
                                    .frame(minWidth: 54)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    if activeLook != .original {
                        HStack(spacing: 10) {
                            Text("Cường độ")
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkSecondary)
                            Slider(value: $viewModel.photoboothStripConfig.colorLookIntensity, in: 0.0...1.0)
                                .tint(AlignTheme.studioInkPrimary)
                            Text("\(Int(round(viewModel.photoboothStripConfig.colorLookIntensity * 100)))%")
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .frame(width: 40, alignment: .trailing)
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 14)

            case .backdrop:
                let filteredBackdrops: [PhotoboothStudioBackdrop] = {
                    switch selectedEditorBackdropCategory {
                    case .all:
                        return PhotoboothStudioBackdrop.allCases
                    case .studioScene:
                        return [.original] + PhotoboothStudioBackdrop.allCases.filter { $0.category == .studioScene }
                    case .seamlessTone:
                        return [.original] + PhotoboothStudioBackdrop.allCases.filter { $0.category == .seamlessTone }
                    }
                }()
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Button(action: {
                            HapticFeedbackService.shared.triggerSelectionChange()
                            applyBackdropToAllSlots = false
                        }) {
                            Text("Ô #\(focusedSlotIndex + 1)")
                                .font(.system(size: 11.5, weight: !applyBackdropToAllSlots ? .semibold : .regular, design: .rounded))
                                .foregroundColor(!applyBackdropToAllSlots ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 30)
                                .background(Capsule().fill(!applyBackdropToAllSlots ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            HapticFeedbackService.shared.triggerSelectionChange()
                            applyBackdropToAllSlots = true
                        }) {
                            Text("Tất cả")
                                .font(.system(size: 11.5, weight: applyBackdropToAllSlots ? .semibold : .regular, design: .rounded))
                                .foregroundColor(applyBackdropToAllSlots ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 30)
                                .background(Capsule().fill(applyBackdropToAllSlots ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 4)

                        ForEach(PhotoboothBackdropCategory.allCases) { cat in
                            let isCatSel = (selectedEditorBackdropCategory == cat)
                            Button(action: {
                                HapticFeedbackService.shared.triggerSelectionChange()
                                selectedEditorBackdropCategory = cat
                            }) {
                                Text(cat.rawValue)
                                    .font(.system(size: 11, weight: isCatSel ? .semibold : .regular, design: .rounded))
                                    .foregroundColor(isCatSel ? AlignTheme.studioInkPrimary : AlignTheme.studioInkTertiary)
                                    .padding(.horizontal, 6)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 10) {
                            ForEach(filteredBackdrops) { backdrop in
                                let isSel = !applyBackdropToAllSlots && focusedBackdrop == backdrop
                                Button(action: {
                                    applyStudioBackdropSelection(backdrop)
                                }) {
                                    VStack(spacing: 5) {
                                        ZStack {
                                            if backdrop == .original {
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(AlignTheme.studioElevated)
                                                Image(systemName: "slash.circle")
                                                    .font(.system(size: 16, weight: .regular))
                                                    .foregroundColor(AlignTheme.studioInkSecondary)
                                            } else if let thumb = PhotoboothAssetManager.shared.bundledBackdropThumbImage(for: backdrop) {
                                                Image(uiImage: thumb)
                                                    .resizable()
                                                    .aspectRatio(contentMode: .fill)
                                                    .frame(width: 48, height: 60)
                                                    .clipped()
                                            } else {
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(
                                                        RadialGradient(
                                                            colors: [backdrop.swatchColor, backdrop.swatchColor.opacity(0.75)],
                                                            center: .center,
                                                            startRadius: 2,
                                                            endRadius: 34
                                                        )
                                                    )
                                            }
                                        }
                                        .frame(width: 48, height: 60)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(
                                                    isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioHairlineSubtle,
                                                    lineWidth: isSel ? 1.8 : 0.5
                                                )
                                        )

                                        Text(backdrop.displayName)
                                            .font(.system(size: 10.5, weight: isSel ? .semibold : .regular, design: .rounded))
                                            .foregroundColor(isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                                            .lineLimit(1)
                                            .frame(width: 56)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(isApplyingBackdrop || viewModel.photoboothFilledCount == 0)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 14)

            case .outfitHarmony:
                VStack(alignment: .leading, spacing: 10) {
                    Text("Tự động trích sắc độ hài hòa từ trang phục của toàn bộ khung ảnh để phối nền khung in.")
                        .font(.system(size: 12.5, weight: .regular, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                        .padding(.horizontal, 16)

                    HStack(spacing: 10) {
                        Button(action: applyAutoOutfitColor) {
                            Text("Khớp màu theo ảnh")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundColor(AlignTheme.studioActivePillInk)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(AlignTheme.studioActivePillFill)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.photoboothFilledCount == 0)

                        if viewModel.photoboothStripConfig.customBackgroundHex != nil {
                            Button(action: {
                                HapticFeedbackService.shared.triggerSelectionChange()
                                viewModel.photoboothStripConfig.customBackgroundHex = nil
                            }) {
                                Text("Khung gốc")
                                    .font(.system(size: 13, weight: .medium, design: .rounded))
                                    .foregroundColor(AlignTheme.studioInkPrimary)
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 44)
                                    .background(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .fill(AlignTheme.studioElevated)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 16)
            }
        }
    }

    // MARK: Drawer 4 — Sticker (70 Offline PNGs + Online Packs + Cutout + Undo/Clear + Smart Auto-Decorate)
    private var stickersFocusedDrawer: some View {
        let detectedFaceTotal = slotSemanticMaps.reduce(0) { $0 + $1.faces.count }

        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                Text("Sticker")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)

                Menu {
                    Section("Tự động trang trí theo khuôn mặt") {
                        ForEach(PhotoboothAutoDecorateStyle.allCases) { autoStyle in
                            Button(autoStyle.rawValue) {
                                applySmartAutoDecorate(style: autoStyle)
                            }
                        }
                    }

                    Section {
                        Button(action: {
                            isSmartAnchorEnabled.toggle()
                            HapticFeedbackService.shared.triggerSelectionChange()
                        }) {
                            Label(
                                isSmartAnchorEnabled
                                    ? (detectedFaceTotal > 0 ? "Neo khuôn mặt: Bật (\(detectedFaceTotal) mặt)" : "Neo góc trống: Bật")
                                    : "Neo khuôn mặt: Tắt",
                                systemImage: isSmartAnchorEnabled ? "checkmark.circle.fill" : "circle"
                            )
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Tự dán")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                    }
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .padding(.horizontal, 11)
                    .frame(minHeight: 34)
                    .background(Capsule().fill(AlignTheme.studioElevated))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .disabled(isAnalyzingFaces)

                Spacer()

                if !stickerUndoStack.isEmpty {
                    Button(action: undoLastStickerAction) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hoàn tác sticker")
                }

                if !viewModel.photoboothPlacedStickers.isEmpty {
                    Button(action: {
                        pushStickerUndoSnapshot()
                        viewModel.photoboothPlacedStickers.removeAll()
                        selectedStickerID = nil
                        HapticFeedbackService.shared.triggerLight()
                    }) {
                        Image(systemName: "trash")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundColor(AlignTheme.studioInkSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Xóa toàn bộ sticker")
                }

                Button(action: {
                    selectedStickerID = nil
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        activeDrawer = nil
                    }
                }) {
                    Text("Xong")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioActivePillInk)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(AlignTheme.studioActivePillFill))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)

            // Underlined Monochrome Category Tabs
            HStack(spacing: 16) {
                ForEach(PhotoboothAssetCategory.allCases) { cat in
                    let isSel = stickerCategory == cat
                    Button(action: {
                        HapticFeedbackService.shared.triggerSelectionChange()
                        stickerCategory = cat
                    }) {
                        VStack(spacing: 4) {
                            Text(cat.rawValue)
                                .font(.system(size: 12, weight: isSel ? .semibold : .regular, design: .rounded))
                                .foregroundColor(isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                            Rectangle()
                                .fill(isSel ? AlignTheme.studioInkPrimary : Color.clear)
                                .frame(height: 1.5)
                        }
                        .frame(minHeight: 40)
                        .fixedSize(horizontal: true, vertical: false)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)

            // 4-Column Sticker Grid
            Group {
                if stickerCategory == .onlinePacks {
                    onlinePacksBrowser
                } else if stickerCategory == .myStickers {
                    customStickersBrowser
                } else {
                    let items: [PhotoboothStickerAsset] = assetManager.bundledStickers.filter { $0.category == stickerCategory }
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                            ForEach(items) { asset in
                                stickerGridTile(asset)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                    }
                }
            }
            .frame(height: 196)
        }
    }

    private var customStickersBrowser: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button(action: {
                    guard focusedSlotIndex >= 0,
                          focusedSlotIndex < viewModel.photoboothSlots.count,
                          let slot = viewModel.photoboothSlots[focusedSlotIndex] else {
                        showTransientFeedback("Chưa có ảnh ở khung #\(focusedSlotIndex + 1) để tách chủ thể.")
                        return
                    }
                    let idx = focusedSlotIndex
                    Task { @MainActor in
                        if let created = await assetManager.createCutoutStickerFromPhoto(slot.displayImage, title: "Tự tách #\(idx + 1)") {
                            placeSticker(created)
                        } else {
                            showTransientFeedback("Không tách được chủ thể từ khung này.")
                        }
                    }
                }) {
                    Text("Tách từ khung #\(focusedSlotIndex + 1)")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 40)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AlignTheme.studioElevated))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.photoboothFilledCount == 0)

                Button(action: {
                    activeDrawer = nil
                    showMoreOptionsSheet = true
                }) {
                    Text("Tạo Sticker AI")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioActivePillInk)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 40)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AlignTheme.studioActivePillFill))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)

            if assetManager.customStickers.isEmpty {
                Text("Chưa có sticker tự tách hoặc tạo bằng AI.")
                    .font(.system(size: 12, weight: .regular, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                        ForEach(assetManager.customStickers) { asset in
                            stickerGridTile(asset)
                                .contextMenu {
                                    Button("Xóa sticker này", role: .destructive) {
                                        assetManager.deleteCustomSticker(id: asset.id)
                                    }
                                }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            }
        }
    }

    private var onlinePacksBrowser: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(PhotoboothOnlinePackCategory.allCases) { pack in
                        let isSel = selectedOnlinePack == pack
                        Button(action: {
                            selectedOnlinePack = pack
                        }) {
                            Text(pack.rawValue)
                                .font(.system(size: 11.5, weight: isSel ? .semibold : .regular, design: .rounded))
                                .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 32)
                                .background(Capsule().fill(isSel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Button(action: {
                        Task { _ = await assetManager.downloadOnlinePack(selectedOnlinePack) }
                    }) {
                        Image(systemName: assetManager.isDownloadingPack == selectedOnlinePack ? "arrow.triangle.2.circlepath" : "arrow.down.circle")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(assetManager.isDownloadingPack != nil)
                    .accessibilityLabel("Tải cả gói sticker online")
                }
                .padding(.horizontal, 16)
            }

            let packItems = assetManager.onlineStickers.filter { $0.onlinePack == selectedOnlinePack }
            ScrollView(.vertical, showsIndicators: true) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    ForEach(packItems) { asset in
                        stickerGridTile(asset)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder
    private func stickerGridTile(_ asset: PhotoboothStickerAsset) -> some View {
        let img = assetManager.cachedImage(for: asset.source, id: asset.id)
        Button(action: {
            if img != nil {
                placeSticker(asset)
            } else if asset.category == .onlinePacks {
                Task {
                    if await assetManager.downloadOnlineSticker(asset) != nil {
                        placeSticker(asset)
                    }
                }
            }
        }) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AlignTheme.studioElevated.opacity(0.75))
                    .frame(height: 62)

                if let img {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: 62)
                } else if case .online(let urlStr) = asset.source, let url = URL(string: urlStr) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fit).padding(8)
                        default:
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 15))
                                .foregroundColor(AlignTheme.studioInkTertiary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: 62)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 5. Clean Native Grouped "Tùy chọn bản in" Sheet (Zero AI-Slop, Clean Guarded AI Controls)

    private var moreOptionsSheet: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 22) {
                    // Quick Actions: Share & New Session
                    HStack(spacing: 10) {
                        Button(action: {
                            showMoreOptionsSheet = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                prepareShareStrip()
                            }
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text("Chia sẻ ảnh")
                                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            }
                            .foregroundColor(AlignTheme.studioActivePillInk)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 46)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AlignTheme.studioActivePillFill))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.photoboothFilledCount == 0)

                        Button(action: {
                            showMoreOptionsSheet = false
                            viewModel.resetPhotoboothSession()
                            viewModel.isShowingPhotoboothEditor = false
                            dismiss()
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text("Chụp lượt mới")
                                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            }
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 46)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(AlignTheme.studioSurface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5)
                                    )
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    if let msg = aiFeedbackMessage ?? assetManager.lastStatusMessage {
                        Text(msg)
                            .font(.system(size: 12.5, weight: .regular, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(AlignTheme.studioSurface)
                            )
                    }

                    // Section 1: Bản in, Chân trang & Mã QR thật
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Bản in & Chân trang")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkSecondary)

                        VStack(spacing: 0) {
                            TextField("Chữ ký chân trang (vd: ALIGN STUDIO)", text: $viewModel.photoboothStripConfig.customCaption)
                                .font(.system(size: 14, weight: .regular, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 46)

                            Rectangle().fill(AlignTheme.studioHairlineSubtle).frame(height: 0.5).padding(.leading, 14)

                            TextField("Phụ đề ngắn (tùy chọn)", text: $viewModel.photoboothStripConfig.footerSubtitle)
                                .font(.system(size: 14, weight: .regular, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 46)

                            Rectangle().fill(AlignTheme.studioHairlineSubtle).frame(height: 0.5).padding(.leading, 14)

                            Toggle(isOn: $viewModel.photoboothStripConfig.showDateStamp) {
                                Text("In dấu ngày ở chân dải ảnh")
                                    .font(.system(size: 14, weight: .regular, design: .rounded))
                                    .foregroundColor(AlignTheme.studioInkPrimary)
                            }
                            .tint(AlignTheme.studioPositive)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 48)

                            Rectangle().fill(AlignTheme.studioHairlineSubtle).frame(height: 0.5).padding(.leading, 14)

                            Toggle(isOn: $viewModel.photoboothStripConfig.showQRStamp) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Thêm mã QR vào khung")
                                        .font(.system(size: 14, weight: .regular, design: .rounded))
                                        .foregroundColor(AlignTheme.studioInkPrimary)
                                    Text("Hỗ trợ mọi khung in & bố cục")
                                        .font(.system(size: 11.5, weight: .regular, design: .rounded))
                                        .foregroundColor(AlignTheme.studioInkSecondary)
                                }
                            }
                            .tint(AlignTheme.studioPositive)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .frame(minHeight: 50)

                            if viewModel.photoboothStripConfig.showQRStamp {
                                Rectangle().fill(AlignTheme.studioHairlineSubtle).frame(height: 0.5).padding(.leading, 14)

                                HStack(alignment: .center, spacing: 12) {
                                    // Xem trước đúng thẻ QR vector thật sẽ in ra ở 300 DPI
                                    let previewPayload: String = {
                                        let raw = viewModel.photoboothStripConfig.qrPayload.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if !raw.isEmpty { return raw }
                                        let cap = viewModel.photoboothStripConfig.customCaption.trimmingCharacters(in: .whitespacesAndNewlines)
                                        return cap.isEmpty ? "ALIGN STUDIO" : cap
                                    }()
                                    if let qrCG = PhotoboothQRCodeEngine.renderStudioQRCard(
                                        payload: previewPayload,
                                        style: viewModel.photoboothStripConfig.qrStyle,
                                        frameStyle: viewModel.photoboothStripConfig.frameStyle,
                                        pixelSize: 220
                                    ) {
                                        Image(uiImage: UIImage(cgImage: qrCG))
                                            .resizable()
                                            .interpolation(.high)
                                            .aspectRatio(1, contentMode: .fit)
                                            .frame(width: 72, height: 72)
                                            .overlay(
                                                Rectangle()
                                                    .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5)
                                            )
                                    }

                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            TextField("Nhập link hoặc lời nhắn QR", text: $viewModel.photoboothStripConfig.qrPayload)
                                                .font(.system(size: 13.5, weight: .regular, design: .rounded))
                                                .foregroundColor(AlignTheme.studioInkPrimary)
                                                .textInputAutocapitalization(.never)
                                                .autocorrectionDisabled(true)

                                            if !viewModel.photoboothStripConfig.qrPayload.isEmpty {
                                                Button(action: {
                                                    viewModel.photoboothStripConfig.qrPayload = ""
                                                }) {
                                                    Image(systemName: "xmark.circle.fill")
                                                        .font(.system(size: 15))
                                                        .foregroundColor(AlignTheme.studioInkTertiary)
                                                        .frame(width: 28, height: 28)
                                                        .contentShape(Rectangle())
                                                }
                                                .buttonStyle(.plain)
                                            } else {
                                                Button(action: {
                                                    if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !pasted.isEmpty {
                                                        HapticFeedbackService.shared.triggerSelectionChange()
                                                        viewModel.photoboothStripConfig.qrPayload = pasted
                                                    }
                                                }) {
                                                    Text("Dán")
                                                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                                        .foregroundColor(AlignTheme.studioInkPrimary)
                                                        .padding(.horizontal, 8)
                                                        .frame(minHeight: 28)
                                                        .background(Capsule().fill(AlignTheme.studioSurface))
                                                }
                                                .buttonStyle(.plain)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .frame(minHeight: 40)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(AlignTheme.studioElevated)
                                        )

                                        Text("Để trống sẽ tự tạo mã theo tên khung & ngày chụp.")
                                            .font(.system(size: 11, weight: .regular, design: .rounded))
                                            .foregroundColor(AlignTheme.studioInkSecondary)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)

                                Rectangle().fill(AlignTheme.studioHairlineSubtle).frame(height: 0.5).padding(.leading, 14)

                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Kiểu mã QR")
                                        .font(.system(size: 12, weight: .medium, design: .rounded))
                                        .foregroundColor(AlignTheme.studioInkSecondary)

                                    let stylePreviewText: String = {
                                        let raw = viewModel.photoboothStripConfig.qrPayload.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if !raw.isEmpty { return raw }
                                        let cap = viewModel.photoboothStripConfig.customCaption.trimmingCharacters(in: .whitespacesAndNewlines)
                                        return cap.isEmpty ? "ALIGN STUDIO" : cap
                                    }()
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 8) {
                                            ForEach(PhotoboothQRStyle.allCases) { qrStyle in
                                                let isSel = (viewModel.photoboothStripConfig.qrStyle == qrStyle)
                                                Button(action: {
                                                    HapticFeedbackService.shared.triggerSelectionChange()
                                                    viewModel.photoboothStripConfig.qrStyle = qrStyle
                                                }) {
                                                    VStack(spacing: 5) {
                                                        if let qrCG = PhotoboothQRCodeEngine.renderStudioQRCard(
                                                            payload: stylePreviewText,
                                                            style: qrStyle,
                                                            frameStyle: viewModel.photoboothStripConfig.frameStyle,
                                                            pixelSize: 144
                                                        ) {
                                                            Image(uiImage: UIImage(cgImage: qrCG))
                                                                .resizable()
                                                                .interpolation(.high)
                                                                .aspectRatio(1, contentMode: .fit)
                                                                .frame(width: 48, height: 48)
                                                        }
                                                        Text(qrStyle.displayName)
                                                            .font(.system(size: 11, weight: isSel ? .semibold : .regular, design: .rounded))
                                                            .foregroundColor(isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                                                            .lineLimit(1)
                                                    }
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 6)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                            .fill(AlignTheme.studioElevated)
                                                            .overlay(
                                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                                    .stroke(isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioHairlineSubtle, lineWidth: isSel ? 1.4 : 0.5)
                                                            )
                                                    )
                                                    .contentShape(Rectangle())
                                                }
                                                .buttonStyle(.plain)
                                            }
                                        }
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)

                                Rectangle().fill(AlignTheme.studioHairlineSubtle).frame(height: 0.5).padding(.leading, 14)

                                // Vị trí đặt mã QR trên khung
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Vị trí mã QR")
                                        .font(.system(size: 12, weight: .medium, design: .rounded))
                                        .foregroundColor(AlignTheme.studioInkSecondary)

                                    HStack(spacing: 6) {
                                        ForEach(PhotoboothQRPosition.allCases) { pos in
                                            let isSel = (viewModel.photoboothStripConfig.qrPosition == pos)
                                            Button(action: {
                                                HapticFeedbackService.shared.triggerSelectionChange()
                                                viewModel.photoboothStripConfig.qrPosition = pos
                                            }) {
                                                Text(pos.displayName)
                                                    .font(.system(size: 12, weight: isSel ? .semibold : .regular, design: .rounded))
                                                    .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                                                    .lineLimit(1)
                                                    .frame(maxWidth: .infinity)
                                                    .frame(minHeight: 40)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                            .fill(isSel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated)
                                                    )
                                                    .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(AlignTheme.studioSurface)
                        )

                        // Chất liệu giấy
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Chất liệu giấy")
                                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkSecondary)

                            HStack(spacing: 8) {
                                ForEach(PhotoboothPaperFinish.allCases) { finish in
                                    let isSel = viewModel.photoboothStripConfig.paperFinish == finish
                                    Button(action: {
                                        HapticFeedbackService.shared.triggerSelectionChange()
                                        viewModel.photoboothStripConfig.paperFinish = finish
                                    }) {
                                        Text(finish.displayName)
                                            .font(.system(size: 13, weight: isSel ? .semibold : .regular, design: .rounded))
                                            .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                                            .frame(maxWidth: .infinity)
                                            .frame(minHeight: 44)
                                            .background(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(isSel ? AlignTheme.studioActivePillFill : AlignTheme.studioSurface)
                                            )
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    // Section 2: Tạo tài nguyên AI (Sạch, chọn mẫu trước rồi mới bấm Tạo — chống bấm nhầm gọi mạng liên tiếp)
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Tạo Sticker & Khung bằng AI")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkSecondary)

                        // 1. Tạo Sticker tách nền
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Sticker tách nền")
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(PhotoboothAIStickerPreset.allCases) { preset in
                                        let isSel = selectedAIStickerPreset == preset && aiStickerPrompt.isEmpty
                                        Button(action: {
                                            HapticFeedbackService.shared.triggerSelectionChange()
                                            selectedAIStickerPreset = preset
                                            aiStickerPrompt = ""
                                        }) {
                                            Text(preset.displayTitle)
                                                .font(.system(size: 12, weight: isSel ? .semibold : .regular, design: .rounded))
                                                .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                                                .padding(.horizontal, 12)
                                                .frame(minHeight: 36)
                                                .background(Capsule().fill(isSel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                                                .frame(minHeight: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            HStack(spacing: 8) {
                                TextField("Mô tả sticker (vd: mèo trắng nơ hồng)", text: $aiStickerPrompt)
                                    .font(.system(size: 13.5, weight: .regular, design: .rounded))
                                    .foregroundColor(AlignTheme.studioInkPrimary)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AlignTheme.studioElevated))

                                Button(action: runGenerateAISticker) {
                                    Text("Tạo")
                                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                                        .foregroundColor(AlignTheme.studioActivePillInk)
                                        .padding(.horizontal, 18)
                                        .frame(minHeight: 44)
                                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AlignTheme.studioActivePillFill))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(assetManager.isGeneratingAI)
                            }
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AlignTheme.studioSurface))

                        // 2. Tạo nền khung in
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Nền khung in")
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(PhotoboothAIFramePreset.allCases) { preset in
                                        let isSel = selectedAIFramePreset == preset && aiFramePrompt.isEmpty
                                        Button(action: {
                                            HapticFeedbackService.shared.triggerSelectionChange()
                                            selectedAIFramePreset = preset
                                            aiFramePrompt = ""
                                        }) {
                                            Text(preset.displayTitle)
                                                .font(.system(size: 12, weight: isSel ? .semibold : .regular, design: .rounded))
                                                .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                                                .padding(.horizontal, 12)
                                                .frame(minHeight: 36)
                                                .background(Capsule().fill(isSel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                                                .frame(minHeight: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            HStack(spacing: 8) {
                                TextField("Mô tả chất liệu (vd: vải lanh kem)", text: $aiFramePrompt)
                                    .font(.system(size: 13.5, weight: .regular, design: .rounded))
                                    .foregroundColor(AlignTheme.studioInkPrimary)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AlignTheme.studioElevated))

                                Button(action: runGenerateAIFrame) {
                                    Text("Áp khung")
                                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                                        .foregroundColor(AlignTheme.studioActivePillInk)
                                        .padding(.horizontal, 14)
                                        .frame(minHeight: 44)
                                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AlignTheme.studioActivePillFill))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(assetManager.isGeneratingAI)
                            }
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AlignTheme.studioSurface))

                        // 3. Phong cách chân dung AI
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Phong cách chân dung")
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(PhotoboothAIStylePreset.allCases) { st in
                                        let isSel = selectedAIPortraitStyle == st
                                        Button(action: {
                                            HapticFeedbackService.shared.triggerSelectionChange()
                                            selectedAIPortraitStyle = st
                                        }) {
                                            Text(st.displayName)
                                                .font(.system(size: 12, weight: isSel ? .semibold : .regular, design: .rounded))
                                                .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                                                .padding(.horizontal, 12)
                                                .frame(minHeight: 36)
                                                .background(Capsule().fill(isSel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                                                .frame(minHeight: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            Button(action: {
                                showMoreOptionsSheet = false
                                runStylizeBoothSlots()
                            }) {
                                Text("Áp dụng \(selectedAIPortraitStyle.displayName)")
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundColor(AlignTheme.studioInkPrimary)
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: 44)
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AlignTheme.studioElevated))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(viewModel.photoboothFilledCount == 0 || isStylizingSlots || assetManager.isGeneratingAI)
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AlignTheme.studioSurface))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .background(AlignTheme.studioCanvas.ignoresSafeArea())
            .navigationTitle("Tùy chọn bản in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatibleTopBarTrailing) {
                    Button("Xong") {
                        showMoreOptionsSheet = false
                    }
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                }
            }
            .preferredColorScheme(.dark)
        }
    }

    // MARK: - Zoom & Pan Geometry Helpers

    private func resetStripZoom() {
        stripZoomScale = 1.0
        stripLastZoomScale = 1.0
        stripPanOffset = .zero
        stripLastPanOffset = .zero
    }

    private func clampStripPan(_ offset: CGSize, stripSize: CGSize, viewportSize: CGSize, scale: CGFloat) -> CGSize {
        let scaledW = stripSize.width * scale
        let scaledH = stripSize.height * scale
        let maxX = max(0, (scaledW - viewportSize.width) * 0.5 + 24)
        let maxY = max(0, (scaledH - viewportSize.height) * 0.5 + 24)
        return CGSize(
            width: max(-maxX, min(maxX, offset.width)),
            height: max(-maxY, min(maxY, offset.height))
        )
    }

    private func toggleSimpleCenterZoom() {
        withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
            if stripZoomScale > 1.05 {
                resetStripZoom()
            } else {
                stripZoomScale = 2.4
                stripLastZoomScale = 2.4
                stripPanOffset = .zero
                stripLastPanOffset = .zero
            }
        }
    }

    private func toggleZoomFocusedOn(pointInStrip: CGPoint, stripSize: CGSize, viewportSize: CGSize) {
        withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
            if stripZoomScale > 1.05 {
                resetStripZoom()
            } else {
                let targetScale: CGFloat = 2.6
                let dx = (stripSize.width * 0.5 - pointInStrip.x) * targetScale
                let dy = (stripSize.height * 0.5 - pointInStrip.y) * targetScale
                stripZoomScale = targetScale
                stripLastZoomScale = targetScale
                let clamped = clampStripPan(CGSize(width: dx, height: dy), stripSize: stripSize, viewportSize: viewportSize, scale: targetScale)
                stripPanOffset = clamped
                stripLastPanOffset = clamped
            }
        }
    }

    // MARK: - Async Preview, Vision Quality Ranking, Studio Backdrops & Sticker Undo Logic

    private func showTransientFeedback(_ text: String) {
        withAnimation(.easeInOut(duration: 0.18)) {
            inlineFeedbackMessage = text
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if inlineFeedbackMessage == text {
                withAnimation(.easeOut(duration: 0.22)) {
                    inlineFeedbackMessage = nil
                }
            }
        }
    }

    @MainActor
    private func scheduleBaseStripPreviewRender(debounced: Bool) {
        stripPreviewRenderTask?.cancel()
        let slotsSnapshot = viewModel.photoboothSlots
        let configSnapshot = viewModel.photoboothStripConfig
        let mgr = assetManager

        stripPreviewRenderTask = Task { @MainActor in
            if debounced {
                try? await Task.sleep(nanoseconds: 90_000_000)
                guard !Task.isCancelled else { return }
            }
            let renderedCG = await CameraViewModel.renderPhotoboothStripAsync(
                slots: slotsSnapshot,
                config: configSnapshot,
                stickers: [],
                assetManager: mgr,
                targetWidth: 960
            )
            guard !Task.isCancelled, let renderedCG else { return }
            self.cachedBaseStripImage = UIImage(cgImage: renderedCG)
        }
    }

    @MainActor
    private func runVisionQualityEvaluation(autoAssignBest: Bool, userInitiated: Bool = false) {
        let takes = viewModel.photoboothCapturedTakes
        let slotCount = viewModel.photoboothStripConfig.layout.slotCount
        guard !takes.isEmpty else { return }

        qualityRankTask?.cancel()
        isRankingTakes = true
        if userInitiated {
            HapticFeedbackService.shared.triggerMedium()
        }

        qualityRankTask = Task { @MainActor in
            let ranked = await PhotoboothSmartPlacementEngine.rankAndSelectBestTakes(takes, count: slotCount)
            guard !Task.isCancelled else { return }
            self.isRankingTakes = false
            self.viewModel.updatePhotoboothTakeQualityScores(ranked.scoresByTakeID)
            if autoAssignBest && (userInitiated || !self.hasUserEditedSelection) && !ranked.recommendedIDs.isEmpty {
                self.viewModel.applyPhotoboothSelectedTakeIDs(ranked.recommendedIDs)
                self.viewModel.photoboothHasAutoRankedCurrentPool = true
                if userInitiated {
                    self.showTransientFeedback("Đã chọn \(ranked.recommendedIDs.count) ảnh rõ nét nhất.")
                }
            }
        }
    }

    @MainActor
    private func applyStudioBackdropSelection(_ backdrop: PhotoboothStudioBackdrop) {
        backdropTask?.cancel()
        HapticFeedbackService.shared.triggerSelectionChange()

        let slotCount = viewModel.photoboothStripConfig.layout.slotCount
        let targetSlotIndices: [Int] = applyBackdropToAllSlots
            ? Array(0..<slotCount)
            : [min(focusedSlotIndex, max(0, slotCount - 1))]

        if backdrop == .original {
            for idx in targetSlotIndices {
                if idx < viewModel.photoboothSelectedTakeIDs.count,
                   let tid = viewModel.photoboothSelectedTakeIDs[idx] {
                    viewModel.updatePhotoboothTake(tid) { take in
                        take.studioBackdrop = .original
                        take.backdropImage = nil
                    }
                } else if idx < viewModel.photoboothSlots.count, var slot = viewModel.photoboothSlots[idx] {
                    slot.studioBackdrop = .original
                    slot.backdropImage = nil
                    viewModel.photoboothSlots[idx] = slot
                }
            }
            baseStripRevision &+= 1
            return
        }

        var targets: [(slotIndex: Int, takeID: UUID, sourceCG: CGImage)] = []
        for idx in targetSlotIndices {
            if idx < viewModel.photoboothSelectedTakeIDs.count,
               let tid = viewModel.photoboothSelectedTakeIDs[idx],
               let take = viewModel.photoboothCapturedTakes.first(where: { $0.id == tid }) {
                targets.append((idx, tid, take.originalImage))
            } else if idx < viewModel.photoboothSlots.count, let slot = viewModel.photoboothSlots[idx] {
                targets.append((idx, slot.takeID ?? slot.id, slot.originalImage))
            }
        }
        guard !targets.isEmpty else { return }

        isApplyingBackdrop = true
        backdropTask = Task {
            var appliedCount = 0
            for item in targets {
                guard !Task.isCancelled else { break }
                if let composited = await PhotoboothSmartPlacementEngine.applyStudioBackdrop(
                    to: item.sourceCG,
                    takeID: item.takeID,
                    backdrop: backdrop
                ) {
                    guard !Task.isCancelled else { break }
                    await MainActor.run {
                        if self.viewModel.photoboothCapturedTakes.contains(where: { $0.id == item.takeID }) {
                            self.viewModel.updatePhotoboothTake(item.takeID) { take in
                                take.studioBackdrop = backdrop
                                take.backdropImage = composited
                            }
                        } else if item.slotIndex < self.viewModel.photoboothSlots.count,
                                  var slot = self.viewModel.photoboothSlots[item.slotIndex] {
                            slot.studioBackdrop = backdrop
                            slot.backdropImage = composited
                            self.viewModel.photoboothSlots[item.slotIndex] = slot
                        }
                    }
                    appliedCount += 1
                }
            }
            guard !Task.isCancelled else {
                await MainActor.run { self.isApplyingBackdrop = false }
                return
            }
            await MainActor.run {
                self.isApplyingBackdrop = false
                if appliedCount > 0 {
                    self.baseStripRevision &+= 1
                } else {
                    self.showTransientFeedback("Không tách được chủ thể trên ảnh này.")
                }
            }
        }
    }

    private func refreshVisionSlotAnchors(force: Bool = true) {
        let currentConfig = viewModel.photoboothStripConfig
        let anchorKey = "\(baseStripRevision)|\(viewModel.photoboothSlotsRevision)|\(currentConfig.layout.rawValue)|\(Int((currentConfig.marginScale * 1000).rounded()))"
        if !force && anchorKey == lastVisionAnchorKey {
            return
        }
        lastVisionAnchorKey = anchorKey
        let currentSlots = viewModel.photoboothSlots
        visionAnchorTask?.cancel()
        isAnalyzingFaces = true
        visionAnchorTask = Task {
            let maps = await PhotoboothSmartPlacementEngine.analyzeSlots(
                slots: currentSlots,
                config: currentConfig
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.slotSemanticMaps = maps
                self.isAnalyzingFaces = false
            }
        }
    }

    private func pushStickerUndoSnapshot() {
        stickerUndoStack.append(viewModel.photoboothPlacedStickers)
        if stickerUndoStack.count > 20 {
            stickerUndoStack.removeFirst(stickerUndoStack.count - 20)
        }
    }

    private func undoLastStickerAction() {
        guard let previous = stickerUndoStack.popLast() else { return }
        HapticFeedbackService.shared.triggerLight()
        viewModel.photoboothPlacedStickers = previous
        selectedStickerID = nil
    }

    @MainActor
    private func applySmartAutoDecorate(style: PhotoboothAutoDecorateStyle) {
        HapticFeedbackService.shared.triggerMedium()
        let slotsSnapshot = viewModel.photoboothSlots
        let configSnapshot = viewModel.photoboothStripConfig
        let available = assetManager.bundledStickers
            + assetManager.onlineStickers.filter { assetManager.downloadedOnlineIDs.contains($0.id) }
        isAnalyzingFaces = true
        Task {
            let maps = await PhotoboothSmartPlacementEngine.analyzeSlots(
                slots: slotsSnapshot,
                config: configSnapshot
            )
            let generated = PhotoboothSmartPlacementEngine.generateAutoDecoratedStickers(
                style: style,
                maps: maps,
                availableAssets: available,
                config: configSnapshot
            )
            await MainActor.run {
                self.slotSemanticMaps = maps
                self.isAnalyzingFaces = false
                self.pushStickerUndoSnapshot()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
                    self.viewModel.photoboothPlacedStickers = generated
                    self.selectedStickerID = generated.last?.id
                }
            }
        }
    }

    private func placeSticker(_ asset: PhotoboothStickerAsset) {
        HapticFeedbackService.shared.triggerLight()
        pushStickerUndoSnapshot()
        if isSmartAnchorEnabled && !slotSemanticMaps.isEmpty {
            let placed = PhotoboothSmartPlacementEngine.suggestPlacement(
                for: asset,
                maps: slotSemanticMaps,
                existingStickers: viewModel.photoboothPlacedStickers,
                config: viewModel.photoboothStripConfig
            )
            viewModel.photoboothPlacedStickers.append(placed)
            selectedStickerID = placed.id
            return
        }
        let jitterX = CGFloat.random(in: -0.06...0.06)
        let jitterY = CGFloat.random(in: -0.06...0.06)
        let newSticker = PlacedPhotoboothSticker(
            assetID: asset.id,
            assetSource: asset.source,
            normalizedX: 0.5 + jitterX,
            normalizedY: 0.5 + jitterY,
            scale: 0.22,
            rotationDegrees: Double.random(in: -8...8),
            opacity: 1.0
        )
        viewModel.photoboothPlacedStickers.append(newSticker)
        selectedStickerID = newSticker.id
    }

    private func duplicateSticker(_ st: PlacedPhotoboothSticker) {
        HapticFeedbackService.shared.triggerLight()
        pushStickerUndoSnapshot()
        let copy = PlacedPhotoboothSticker(
            assetID: st.assetID,
            assetSource: st.assetSource,
            normalizedX: min(0.92, st.normalizedX + 0.06),
            normalizedY: min(0.92, st.normalizedY + 0.04),
            scale: st.scale,
            rotationDegrees: st.rotationDegrees,
            opacity: st.opacity
        )
        viewModel.photoboothPlacedStickers.append(copy)
        selectedStickerID = copy.id
    }

    private func toggleSlotAIStyle(_ index: Int) {
        if index < viewModel.photoboothSelectedTakeIDs.count,
           let tid = viewModel.photoboothSelectedTakeIDs[index] {
            viewModel.updatePhotoboothTake(tid) { $0.isAIStyleActive.toggle() }
            baseStripRevision &+= 1
            return
        }
        guard index >= 0 && index < viewModel.photoboothSlots.count,
              var slot = viewModel.photoboothSlots[index] else { return }
        slot.isAIStyleActive.toggle()
        viewModel.photoboothSlots[index] = slot
        baseStripRevision &+= 1
    }

    private func applyAutoOutfitColor() {
        let images = viewModel.photoboothSlots.compactMap { $0?.displayImage }
        guard !images.isEmpty else { return }
        let harmony = PhotoboothAssetManager.extractHarmoniousColors(from: images)
        var r: CGFloat = 0.96, g: CGFloat = 0.94, b: CGFloat = 0.90, a: CGFloat = 1.0
        harmony.uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let hex = String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
        viewModel.photoboothStripConfig.customBackgroundHex = hex
        HapticFeedbackService.shared.triggerLight()
    }

    @MainActor
    private func runGenerateAISticker() {
        guard !assetManager.isGeneratingAI else { return }
        let prompt = aiStickerPrompt
        let preset = selectedAIStickerPreset
        aiFeedbackMessage = nil
        Task { @MainActor in
            let result = await assetManager.generateAISticker(prompt: prompt, preset: preset)
            if let created = result.asset {
                placeSticker(created)
                aiStickerPrompt = ""
                aiFeedbackMessage = "Đã tạo sticker '\(created.title)' và đặt lên khung."
            } else {
                aiFeedbackMessage = assetManager.lastStatusMessage
            }
        }
    }

    @MainActor
    private func runGenerateAIFrame() {
        guard !assetManager.isGeneratingAI else { return }
        let prompt = aiFramePrompt
        let preset = selectedAIFramePreset
        aiFeedbackMessage = nil
        let slotImgs = viewModel.photoboothSlots.compactMap { $0?.displayImage }
        Task { @MainActor in
            let result = await assetManager.generateAIFrameTexture(prompt: prompt, preset: preset, slotImages: slotImgs)
            if let fname = result.filename {
                viewModel.photoboothStripConfig.customBackgroundHex = nil
                viewModel.photoboothStripConfig.customAITextureFilename = fname
                viewModel.photoboothStripConfig.frameStyle = .customAITexture
                aiFramePrompt = ""
                aiFeedbackMessage = "Đã áp dụng nền khung AI mới."
            } else {
                aiFeedbackMessage = assetManager.lastStatusMessage
            }
        }
    }

    @MainActor
    private func runStylizeBoothSlots() {
        stylizeTask?.cancel()
        aiFeedbackMessage = nil
        isStylizingSlots = true
        let targetStyle = selectedAIPortraitStyle
        let snapshots: [(Int, PhotoboothSlotPhoto)] = viewModel.photoboothSlots.enumerated().compactMap { idx, slot in
            guard let slot else { return nil }
            return (idx, slot)
        }
        stylizeTask = Task {
            var updatedCount = 0
            var firstError: String? = nil
            for (i, slot) in snapshots {
                guard !Task.isCancelled else { break }
                let res = await assetManager.stylizeBoothPhotoWithAI(slot.originalImage, style: targetStyle)
                guard !Task.isCancelled else { break }
                if let outCG = res.image {
                    if let tid = slot.takeID,
                       viewModel.photoboothCapturedTakes.contains(where: { $0.id == tid }) {
                        viewModel.updatePhotoboothTake(tid) { take in
                            take.aiStyledImage = outCG
                            take.isAIStyleActive = true
                        }
                        updatedCount += 1
                    } else if i < viewModel.photoboothSlots.count,
                              var liveSlot = viewModel.photoboothSlots[i],
                              liveSlot.id == slot.id {
                        liveSlot.aiStyledImage = outCG
                        liveSlot.isAIStyleActive = true
                        viewModel.photoboothSlots[i] = liveSlot
                        updatedCount += 1
                    }
                } else if firstError == nil {
                    firstError = res.errorMessage
                    break
                }
            }
            guard !Task.isCancelled else {
                isStylizingSlots = false
                return
            }
            isStylizingSlots = false
            if updatedCount > 0 {
                baseStripRevision &+= 1
                aiFeedbackMessage = "Đã chuyển đổi \(updatedCount) khung sang \(targetStyle.displayName)."
            } else {
                aiFeedbackMessage = firstError ?? "Không thể chuyển đổi phong cách lúc này."
            }
        }
    }

    @MainActor
    private func saveStrip() {
        isSavingStrip = true
        viewModel.savePhotoboothStripToLibrary { success in
            isSavingStrip = false
            if success {
                withAnimation(.easeInOut(duration: 0.2)) {
                    justSavedStrip = true
                }
            } else {
                showTransientFeedback("Chưa có quyền lưu ảnh hoặc bộ nhớ bận.")
            }
        }
    }

    @MainActor
    private func openColorPrintSheet() {
        let plan = PhotoboothPrintSheetPlan.make(
            stripAspectRatio: viewModel.photoboothStripConfig.layout.aspectRatio,
            layout: viewModel.photoboothStripConfig.layout,
            paper: selectedPrintPaper,
            includeSafeMargin: printSafeMargin
        )
        printCutGuides = plan.copyCount > 1
        showColorPrintSheet = true
        refreshColorPrintPreview()
    }

    @MainActor
    private func refreshColorPrintPreview() {
        printPreviewTask?.cancel()
        let slotsSnapshot = viewModel.photoboothSlots
        let configSnapshot = viewModel.photoboothStripConfig
        let stickersSnapshot = viewModel.photoboothPlacedStickers
        let paper = selectedPrintPaper
        let safeMargin = printSafeMargin
        let cutGuides = printCutGuides
        let mgr = assetManager

        printPreviewTask = Task {
            let stripCG = await CameraViewModel.renderPhotoboothStripAsync(
                slots: slotsSnapshot,
                config: configSnapshot,
                stickers: stickersSnapshot,
                assetManager: mgr,
                targetWidth: 960
            )
            guard !Task.isCancelled, let stripCG else { return }
            let previewCG = await Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    PhotoboothPrintSheetComposer.composeColorPrintSheet(
                        stripCG: stripCG,
                        layout: configSnapshot.layout,
                        paper: paper,
                        includeSafeMargin: safeMargin,
                        includeCutGuides: cutGuides,
                        maxPreviewDimension: 960
                    )
                }
            }.value
            guard !Task.isCancelled, let previewCG else { return }
            await MainActor.run {
                self.printPreviewImage = UIImage(cgImage: previewCG)
            }
        }
    }

    @MainActor
    private func saveColorPrintSheet() {
        isSavingStrip = true
        let paper = selectedPrintPaper
        let safeMargin = printSafeMargin
        let cutGuides = printCutGuides
        viewModel.savePhotoboothColorPrintToLibrary(
            paper: paper,
            includeSafeMargin: safeMargin,
            includeCutGuides: cutGuides
        ) { success in
            isSavingStrip = false
            if success {
                showColorPrintSheet = false
                withAnimation(.easeInOut(duration: 0.2)) {
                    justSavedStrip = true
                }
            } else {
                showTransientFeedback("Chưa có quyền lưu ảnh hoặc bộ nhớ bận.")
            }
        }
    }

    @MainActor
    private func launchAirPrintSheet() {
        guard !isLaunchingAirPrint else { return }
        isLaunchingAirPrint = true
        let paper = selectedPrintPaper
        let safeMargin = printSafeMargin
        let cutGuides = printCutGuides
        Task { @MainActor in
            let rendered = await viewModel.renderPhotoboothColorPrintDataAsync(
                paper: paper,
                includeSafeMargin: safeMargin,
                includeCutGuides: cutGuides
            )
            isLaunchingAirPrint = false
            guard let jpegData = rendered?.jpegData else {
                showTransientFeedback("Không thể tạo bản in lúc này.")
                return
            }
            let controller = UIPrintInteractionController.shared
            let info = UIPrintInfo(dictionary: nil)
            info.outputType = .photo
            info.jobName = "Align Studio \(paper.shortBadge)"
            controller.printInfo = info
            controller.printingItem = jpegData
            controller.present(animated: true, completionHandler: nil)
        }
    }

    private var colorPrintExportSheet: some View {
        let layout = viewModel.photoboothStripConfig.layout
        let plan = PhotoboothPrintSheetPlan.make(
            stripAspectRatio: layout.aspectRatio,
            layout: layout,
            paper: selectedPrintPaper,
            includeSafeMargin: printSafeMargin
        )
        let sheetAspect = plan.sheetSizePx.width / max(1.0, plan.sheetSizePx.height)

        return NavigationStack {
            ZStack {
                AlignTheme.studioCanvas.ignoresSafeArea()

                VStack(spacing: 16) {
                    VStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white)
                                .aspectRatio(sheetAspect, contentMode: .fit)
                                .overlay {
                                    if let printPreviewImage {
                                        Image(uiImage: printPreviewImage)
                                            .resizable()
                                            .interpolation(.high)
                                            .scaledToFit()
                                    } else {
                                        ProgressView()
                                            .tint(Color.black.opacity(0.6))
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 24)
                        .padding(.top, 8)

                        Text("\(selectedPrintPaper.displayName) · \(plan.copyCount) bản ghép · 300 DPI sRGB")
                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkSecondary)
                    }
                    .frame(maxHeight: .infinity)

                    VStack(spacing: 12) {
                        HStack(spacing: 8) {
                            ForEach(PhotoboothPrintPaperSize.allCases) { paper in
                                let isSel = (selectedPrintPaper == paper)
                                Button(action: {
                                    HapticFeedbackService.shared.triggerSelectionChange()
                                    selectedPrintPaper = paper
                                    let updatedPlan = PhotoboothPrintSheetPlan.make(
                                        stripAspectRatio: layout.aspectRatio,
                                        layout: layout,
                                        paper: paper,
                                        includeSafeMargin: printSafeMargin
                                    )
                                    printCutGuides = updatedPlan.copyCount > 1
                                    refreshColorPrintPreview()
                                }) {
                                    Text(paper.displayName)
                                        .font(.system(size: 13, weight: isSel ? .semibold : .medium, design: .rounded))
                                        .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .background(
                                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                .fill(isSel ? AlignTheme.studioActivePillFill : AlignTheme.studioSurface)
                                        )
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        VStack(spacing: 0) {
                            Toggle(isOn: $printSafeMargin) {
                                Text("Viền trắng an toàn (chống cắt lẹm)")
                                    .font(.system(size: 14, weight: .regular, design: .rounded))
                                    .foregroundColor(AlignTheme.studioInkPrimary)
                            }
                            .tint(AlignTheme.studioPositive)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 46)

                            Rectangle()
                                .fill(AlignTheme.studioHairlineSubtle)
                                .frame(height: 0.5)
                                .padding(.leading, 14)

                            Toggle(isOn: $printCutGuides) {
                                Text("Vạch cắt mờ")
                                    .font(.system(size: 14, weight: .regular, design: .rounded))
                                    .foregroundColor(AlignTheme.studioInkPrimary)
                            }
                            .tint(AlignTheme.studioPositive)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 46)
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(AlignTheme.studioSurface)
                        )
                        .onChangeCompatible(of: printSafeMargin) { _ in
                            refreshColorPrintPreview()
                        }
                        .onChangeCompatible(of: printCutGuides) { _ in
                            refreshColorPrintPreview()
                        }

                        HStack(spacing: 10) {
                            Button(action: launchAirPrintSheet) {
                                HStack(spacing: 6) {
                                    if isLaunchingAirPrint {
                                        ProgressView()
                                            .tint(AlignTheme.studioInkPrimary)
                                            .scaleEffect(0.85)
                                    } else {
                                        Image(systemName: "printer")
                                            .font(.system(size: 14, weight: .medium))
                                    }
                                    Text("In ngay")
                                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                                }
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(AlignTheme.studioElevated)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isSavingStrip || isLaunchingAirPrint)

                            Button(action: saveColorPrintSheet) {
                                HStack(spacing: 6) {
                                    if isSavingStrip {
                                        ProgressView()
                                            .tint(AlignTheme.studioActivePillInk)
                                            .scaleEffect(0.85)
                                    }
                                    Text("Lưu bản in")
                                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                                }
                                .foregroundColor(AlignTheme.studioActivePillInk)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(AlignTheme.studioActivePillFill)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isSavingStrip || isLaunchingAirPrint)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                }
            }
            .navigationTitle("Lưu để in máy in màu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Đóng") {
                        showColorPrintSheet = false
                    }
                    .foregroundColor(AlignTheme.studioInkPrimary)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    @MainActor
    private func prepareShareStrip() {
        let slotsSnapshot = viewModel.photoboothSlots
        let configSnapshot = viewModel.photoboothStripConfig
        let stickersSnapshot = viewModel.photoboothPlacedStickers
        let mgr = assetManager
        isSavingStrip = true
        Task { @MainActor in
            let rendered = await CameraViewModel.renderPhotoboothStripAsync(
                slots: slotsSnapshot,
                config: configSnapshot,
                stickers: stickersSnapshot,
                assetManager: mgr,
                targetWidth: nil
            )
            isSavingStrip = false
            if let cg = rendered {
                shareImage = UIImage(cgImage: cg)
                showShareSheet = true
            }
        }
    }

    private nonisolated static func normalizedUprightCGImage(_ image: UIImage, maxSide: CGFloat = 2048) -> CGImage? {
        if image.imageOrientation == .up,
           let cg = image.cgImage,
           CGFloat(max(cg.width, cg.height)) <= maxSide {
            return cg
        }
        let w = max(1.0, image.size.width)
        let h = max(1.0, image.size.height)
        let scale = min(1.0, maxSide / max(w, h))
        let size = CGSize(width: max(1, round(w * scale)), height: max(1, round(h * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }
}

// MARK: - Interactive Sticker Gesture Overlay (Drag, Pinch Scale, Rotate, 44×44pt Delete/Duplicate Controls)

private struct InteractiveStickerView: View {
    @Binding var sticker: PlacedPhotoboothSticker
    let stripSize: CGSize
    @ObservedObject var assetManager: PhotoboothAssetManager
    let isSelected: Bool
    let interactionEnabled: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void
    let onDuplicate: () -> Void

    @State private var dragStartNorm: CGPoint? = nil
    @State private var scaleStart: CGFloat? = nil
    @State private var rotStart: Double? = nil

    var body: some View {
        let widthPx = max(24.0, stripSize.width * sticker.scale)
        let img = assetManager.cachedImage(for: sticker.assetSource, id: sticker.assetID)

        ZStack {
            if let img {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: widthPx)
                    .shadow(color: Color.black.opacity(0.24), radius: 3, y: 1.5)
            } else {
                ProgressView()
                    .frame(width: widthPx, height: widthPx)
            }
        }
        .padding(8)
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(AlignTheme.studioInkPrimary.opacity(0.88), style: StrokeStyle(lineWidth: 1.1, dash: [4, 3]))
                    .overlay(alignment: .topTrailing) {
                        Button(action: onDelete) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(AlignTheme.studioCanvas))
                                .overlay(Circle().stroke(AlignTheme.studioInkPrimary.opacity(0.7), lineWidth: 0.7))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .offset(x: 16, y: -16)
                        .accessibilityLabel("Xóa sticker")
                    }
                    .overlay(alignment: .topLeading) {
                        Button(action: onDuplicate) {
                            Image(systemName: "plus.square.on.square")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(AlignTheme.studioCanvas))
                                .overlay(Circle().stroke(AlignTheme.studioInkPrimary.opacity(0.7), lineWidth: 0.7))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .offset(x: -16, y: -16)
                        .accessibilityLabel("Nhân đôi sticker")
                    }
            }
        }
        .rotationEffect(.degrees(sticker.rotationDegrees))
        .position(x: sticker.normalizedX * stripSize.width, y: sticker.normalizedY * stripSize.height)
        .allowsHitTesting(interactionEnabled)
        .highPriorityGesture(
            DragGesture(minimumDistance: 1)
                .onChanged { val in
                    onSelect()
                    if dragStartNorm == nil {
                        dragStartNorm = CGPoint(x: sticker.normalizedX, y: sticker.normalizedY)
                    }
                    guard let base = dragStartNorm else { return }
                    let nx = base.x + val.translation.width / max(1.0, stripSize.width)
                    let ny = base.y + val.translation.height / max(1.0, stripSize.height)
                    sticker.normalizedX = max(0.03, min(0.97, nx))
                    sticker.normalizedY = max(0.03, min(0.97, ny))
                }
                .onEnded { _ in
                    dragStartNorm = nil
                }
        )
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { val in
                    onSelect()
                    if scaleStart == nil { scaleStart = sticker.scale }
                    if let base = scaleStart {
                        sticker.scale = max(0.08, min(0.65, base * val))
                    }
                }
                .onEnded { _ in scaleStart = nil }
        )
        .compatibleSimultaneousRotateGesture(
            onChanged: { degrees in
                onSelect()
                if rotStart == nil { rotStart = sticker.rotationDegrees }
                if let base = rotStart {
                    sticker.rotationDegrees = base + degrees
                }
            },
            onEnded: { rotStart = nil }
        )
        .onTapGesture {
            onSelect()
        }
    }
}

private struct PhotoboothShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Clean Photobooth 9:16 Video Preview & Export Sheet (Timelapse / Boomerang · Cancellable · 1.25x / 1.5x / 2x)
private struct PhotoboothTimelapsePreviewSheet: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject var assetManager: PhotoboothAssetManager
    @Environment(\.dismiss) private var dismiss

    @State private var selectedStyle: PhotoboothTimelapseStyle = .movingStrip
    @State private var selectedSpeed: PhotoboothTimelapseSpeed = .x1_5
    @State private var isRendering: Bool = true
    @State private var renderProgress: Double = 0.0
    @State private var exportedVideoURL: URL? = nil
    @State private var cachedVideoURLs: [String: URL] = [:]
    @State private var renderTask: Task<Void, Never>? = nil
    @State private var player: AVPlayer? = nil
    @State private var errorMessage: String? = nil
    @State private var isSavingVideo: Bool = false
    @State private var hasSavedVideo: Bool = false
    @State private var showShareSheet: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                AlignTheme.studioCanvas.ignoresSafeArea()

                VStack(spacing: 12) {
                    // Header
                    HStack {
                        Button(action: {
                            renderTask?.cancel()
                            player?.pause()
                            dismiss()
                        }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .frame(width: 36, height: 36)
                                .background(
                                    Circle()
                                        .fill(AlignTheme.studioSurface)
                                        .overlay(Circle().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                                )
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        VStack(spacing: 2) {
                            Text("Video Photobooth")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                            Text("9:16 HD · 30 fps · \(selectedSpeed.label)")
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundColor(AlignTheme.studioInkSecondary)
                        }

                        Spacer()

                        Color.clear.frame(width: 44, height: 44)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 6)

                    // 9:16 Video Player Viewport
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(AlignTheme.studioSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5)
                            )

                        if let player, !isRendering {
                            VideoPlayer(player: player)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        } else if isRendering {
                            VStack(spacing: 10) {
                                ProgressView(value: renderProgress, total: 1.0)
                                    .progressViewStyle(.linear)
                                    .tint(AlignTheme.studioInkPrimary)
                                    .frame(width: 170)
                                Text("Đang dựng video \(Int(round(renderProgress * 100)))%...")
                                    .font(.system(size: 13, weight: .medium, design: .rounded))
                                    .foregroundColor(AlignTheme.studioInkPrimary)
                            }
                            .padding(24)
                        } else if let errorMessage {
                            VStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.system(size: 24))
                                    .foregroundColor(AlignTheme.studioInkSecondary)
                                Text(errorMessage)
                                    .font(.system(size: 12.5, weight: .regular, design: .rounded))
                                    .foregroundColor(AlignTheme.studioInkPrimary)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 24)
                            }
                        }
                    }
                    .aspectRatio(9.0 / 16.0, contentMode: .fit)
                    .frame(maxHeight: .infinity)
                    .padding(.horizontal, 22)

                    // Clean Monochrome Style, Speed & Export Controls
                    VStack(spacing: 10) {
                        HStack(spacing: 6) {
                            ForEach(PhotoboothTimelapseStyle.allCases) { st in
                                let isSel = selectedStyle == st
                                let compactTitle: String = {
                                    switch st {
                                    case .movingStrip: return "Khung động"
                                    case .btsReelsReveal: return "Hậu trường"
                                    case .boomerang: return "Boomerang"
                                    }
                                }()
                                Button(action: {
                                    guard selectedStyle != st else { return }
                                    HapticFeedbackService.shared.triggerSelectionChange()
                                    selectedStyle = st
                                    regenerateVideo()
                                }) {
                                    Text(compactTitle)
                                        .font(.system(size: 12.5, weight: isSel ? .semibold : .regular, design: .rounded))
                                        .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)
                                        .frame(minHeight: 44)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(isSel ? AlignTheme.studioActivePillFill : AlignTheme.studioSurface)
                                        )
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        HStack(spacing: 8) {
                            Text("Tốc độ")
                                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkSecondary)

                            Spacer()

                            ForEach(PhotoboothTimelapseSpeed.allCases) { spd in
                                let isSel = selectedSpeed == spd
                                Button(action: {
                                    guard selectedSpeed != spd else { return }
                                    HapticFeedbackService.shared.triggerSelectionChange()
                                    selectedSpeed = spd
                                    regenerateVideo()
                                }) {
                                    Text(spd.label)
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                                        .padding(.horizontal, 14)
                                        .frame(minWidth: 44, minHeight: 36)
                                        .background(Capsule().fill(isSel ? AlignTheme.studioActivePillFill : AlignTheme.studioSurface))
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        HStack(spacing: 10) {
                            Button(action: saveVideoToPhotos) {
                                HStack(spacing: 6) {
                                    if isSavingVideo {
                                        ProgressView()
                                            .progressViewStyle(CircularProgressViewStyle(tint: AlignTheme.studioActivePillInk))
                                            .scaleEffect(0.8)
                                    } else {
                                        Image(systemName: hasSavedVideo ? "checkmark" : "square.and.arrow.down")
                                            .font(.system(size: 13, weight: .semibold))
                                    }
                                    Text(hasSavedVideo ? "Đã lưu Video" : "Lưu Video")
                                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                }
                                .foregroundColor(hasSavedVideo ? AlignTheme.studioInkPrimary : AlignTheme.studioActivePillInk)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 46)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(hasSavedVideo ? AlignTheme.studioPositive : AlignTheme.studioActivePillFill)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isRendering || exportedVideoURL == nil || isSavingVideo)

                            Button(action: { showShareSheet = true }) {
                                HStack(spacing: 5) {
                                    Image(systemName: "square.and.arrow.up")
                                        .font(.system(size: 13.5, weight: .semibold))
                                    Text("Chia sẻ")
                                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                }
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .padding(.horizontal, 20)
                                .frame(minHeight: 46)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(AlignTheme.studioSurface)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isRendering || exportedVideoURL == nil)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .preferredColorScheme(.dark)
            .onAppear {
                regenerateVideo()
            }
            .onDisappear {
                renderTask?.cancel()
                renderTask = nil
                player?.pause()
                player = nil
                let urlsToDelete = Set(cachedVideoURLs.values).union(exportedVideoURL.map { [$0] } ?? [])
                for url in urlsToDelete {
                    try? FileManager.default.removeItem(at: url)
                }
                cachedVideoURLs.removeAll()
                exportedVideoURL = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
                guard let finishedItem = notification.object as? AVPlayerItem,
                      finishedItem == player?.currentItem else { return }
                player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                player?.play()
            }
            .sheet(isPresented: $showShareSheet) {
                if let url = exportedVideoURL {
                    PhotoboothShareSheet(items: [url])
                }
            }
        }
    }

    private func activateCachedPlayer(with url: URL) {
        self.exportedVideoURL = url
        let item = AVPlayerItem(url: url)
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.automaticallyWaitsToMinimizeStalling = false
        avPlayer.actionAtItemEnd = .none
        self.player = avPlayer
        self.isRendering = false
        avPlayer.playImmediately(atRate: 1.0)
    }

    @MainActor
    private func regenerateVideo() {
        renderTask?.cancel()
        player?.pause()
        player = nil
        hasSavedVideo = false
        errorMessage = nil

        let cacheKey = "\(selectedStyle.rawValue)_\(selectedSpeed.rawValue)"
        if let cachedURL = cachedVideoURLs[cacheKey],
           FileManager.default.fileExists(atPath: cachedURL.path) {
            activateCachedPlayer(with: cachedURL)
            return
        }

        isRendering = true
        renderProgress = 0.04

        let slots = viewModel.photoboothSlots
        let config = viewModel.photoboothStripConfig
        let stickers = viewModel.photoboothPlacedStickers
        let takeIDs = slots.prefix(config.layout.slotCount).map { $0?.takeID }
        let recorded = PhotoboothTimelapseRecorder.shared.snapshotFrames(for: takeIDs)
        let style = selectedStyle
        let speed = selectedSpeed

        renderTask = Task {
            do {
                let url = try await PhotoboothTimelapseExporter.exportTimelapseVideo(
                    slots: slots,
                    config: config,
                    stickers: stickers,
                    assetManager: assetManager,
                    recordedFramesBySlot: recorded,
                    style: style,
                    speed: speed
                ) { pct in
                    self.renderProgress = pct
                }
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                await MainActor.run {
                    self.cachedVideoURLs[cacheKey] = url
                    self.activateCachedPlayer(with: url)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.isRendering = false
                }
            }
        }
    }

    private func saveVideoToPhotos() {
        guard let url = exportedVideoURL else { return }
        isSavingVideo = true
        viewModel.savePhotoboothTimelapseVideoToLibrary(url: url) { ok in
            isSavingVideo = false
            hasSavedVideo = ok
        }
    }
}
