import SwiftUI
import UIKit
import PhotosUI
import AVFoundation

// MARK: - Photobooth Top Bar (Tối giản chuẩn máy ảnh studio: Thoát · Bố cục/Khung & Chế độ chọn & Hẹn giờ · Thư viện)
public struct PhotoboothTopBar: View {
    @ObservedObject var viewModel: CameraViewModel
    let compact: Bool

    @State private var selectedPickerItems: [PhotosPickerItem] = []

    public init(viewModel: CameraViewModel, compact: Bool = false) {
        self.viewModel = viewModel
        self.compact = compact
    }

    private func poolModeShortTitle(for mode: PhotoboothCapturePoolMode, layout: PhotoboothLayout) -> String {
        let slots = layout.slotCount
        let target = mode.targetTakeCount(for: layout)
        switch mode {
        case .exact:
            return "Đúng \(slots)"
        case .plusTwo, .doublePool:
            return "Chụp \(target) chọn \(slots)"
        }
    }

    public var body: some View {
        let layout = viewModel.photoboothStripConfig.layout
        let frameOpen = viewModel.isPhotoboothLiveFramePickerOpen
        let poolMode = viewModel.photoboothCapturePoolMode
        let maxImportCount = max(layout.slotCount, poolMode.targetTakeCount(for: layout))

        HStack(spacing: 8) {
            // 1. Nút thoát (vùng chạm chuẩn >= 44×44pt)
            Button(action: {
                viewModel.exitPhotoboothMode()
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .frame(width: 36, height: 36)
                    .background(
                        Circle()
                            .fill(AlignTheme.studioSurface.opacity(0.88))
                            .overlay(Circle().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                    )
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Thoát Photobooth")

            Spacer(minLength: 2)

            // 2. Thanh điều khiển trung tâm gọn gàng: Khung & Bố cục | Chế độ chụp chọn | Hẹn giờ
            HStack(spacing: 0) {
                Button(action: {
                    HapticFeedbackService.shared.triggerSelectionChange()
                    viewModel.isPhotoboothLiveFramePickerOpen.toggle()
                }) {
                    HStack(spacing: 4) {
                        Text(layout.shortBadge)
                            .font(.system(size: compact ? 11.5 : 12, weight: .semibold, design: .rounded))
                            .foregroundColor(frameOpen ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(frameOpen ? AlignTheme.studioActivePillInk.opacity(0.7) : AlignTheme.studioInkSecondary)
                    }
                    .padding(.horizontal, compact ? 9 : 11)
                    .frame(minWidth: 44, minHeight: 34)
                    .background(
                        Capsule()
                            .fill(frameOpen ? AlignTheme.studioActivePillFill : Color.clear)
                    )
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isPhotoboothSequenceRunning)
                .accessibilityLabel("Chọn bố cục và khung in Photobooth")

                Rectangle()
                    .fill(AlignTheme.studioHairlineSubtle)
                    .frame(width: 0.5, height: 15)

                Menu {
                    Section("Số ảnh chụp mỗi lượt") {
                        ForEach(PhotoboothCapturePoolMode.allCases) { mode in
                            Button(action: {
                                viewModel.setPhotoboothCapturePoolMode(mode)
                            }) {
                                if poolMode == mode {
                                    Label(poolModeShortTitle(for: mode, layout: layout), systemImage: "checkmark")
                                } else {
                                    Text(poolModeShortTitle(for: mode, layout: layout))
                                }
                            }
                        }
                    }

                    Section {
                        Button(action: {
                            viewModel.togglePhotoboothPoseCue()
                        }) {
                            Label(
                                viewModel.isPhotoboothPoseCueEnabled ? "Tắt gợi ý tạo dáng" : "Bật gợi ý tạo dáng",
                                systemImage: viewModel.isPhotoboothPoseCueEnabled ? "checkmark.circle.fill" : "circle"
                            )
                        }
                    }
                } label: {
                    Text(poolMode == .exact ? "Đúng \(layout.slotCount)" : "\(poolMode.targetTakeCount(for: layout))→\(layout.slotCount)")
                        .font(.system(size: compact ? 11.5 : 12, weight: .medium, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .padding(.horizontal, compact ? 8 : 10)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(viewModel.isPhotoboothSequenceRunning)
                .accessibilityLabel("Chọn chế độ chụp nhiều ảnh để chọn")

                Rectangle()
                    .fill(AlignTheme.studioHairlineSubtle)
                    .frame(width: 0.5, height: 15)

                Button(action: {
                    viewModel.cyclePhotoboothTimer()
                }) {
                    HStack(spacing: 3.5) {
                        Image(systemName: "timer")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(viewModel.photoboothTimer == .manual ? AlignTheme.studioInkSecondary : AlignTheme.studioInkPrimary)
                        Text(viewModel.photoboothTimer.badgeTitle)
                            .font(.system(size: compact ? 11.5 : 12, weight: .semibold, design: .monospaced))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                    }
                    .padding(.horizontal, compact ? 9 : 11)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isPhotoboothSequenceRunning)
                .accessibilityLabel("Thay đổi thời gian đếm ngược Photobooth")
            }
            .padding(.horizontal, 3)
            .frame(height: 36)
            .background(
                Capsule()
                    .fill(AlignTheme.studioCanvas.opacity(0.66))
                    .overlay(Capsule().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
            )

            Spacer(minLength: 2)

            // 3. Nhập nhiều ảnh từ Thư viện (giảm kích thước <= 2048px ngoài MainActor)
            PhotosPicker(
                selection: $selectedPickerItems,
                maxSelectionCount: maxImportCount,
                matching: .images
            ) {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .frame(width: 36, height: 36)
                    .background(
                        Circle()
                            .fill(AlignTheme.studioSurface.opacity(0.88))
                            .overlay(Circle().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                    )
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Chọn ảnh từ Thư viện")
            .onChangeCompatible(of: selectedPickerItems) { items in
                guard !items.isEmpty else { return }
                let pickedItems = items
                selectedPickerItems = []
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
                            viewModel.importPhotoboothPhotos(loaded)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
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
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return drawn.cgImage
    }
}

// MARK: - Photobooth Live Viewfinder Overlay (Khung cắt chính tâm 0.5h chuẩn WYSIWYG · Không chồng panel · Vùng chạm >= 44pt)
public struct PhotoboothViewfinderOverlay: View {
    @ObservedObject var viewModel: CameraViewModel
    let topInset: CGFloat
    let bottomInset: CGFloat

    @State private var selectedLiveFrameCategory: PhotoboothFrameCategory = .all
    @State private var selectedLiveBackdropCategory: PhotoboothBackdropCategory = .all

    public init(viewModel: CameraViewModel, topInset: CGFloat, bottomInset: CGFloat) {
        self.viewModel = viewModel
        self.topInset = topInset
        self.bottomInset = bottomInset
    }

    public var body: some View {
        let layout = viewModel.photoboothStripConfig.layout
        let activeFrame = viewModel.photoboothStripConfig.frameStyle
        let targetTakes = viewModel.photoboothCapturePoolMode.targetTakeCount(for: layout)
        let capturedCount = viewModel.photoboothCapturedTakes.count
        let filledSlots = viewModel.photoboothFilledCount
        let retakeIdx = viewModel.photoboothRetakeTargetSlotIndex

        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let slotAspect: CGFloat = {
                let rects = layout.slotRects(in: layout.canvasSize, marginScale: viewModel.photoboothStripConfig.marginScale)
                if let retakeIdx, retakeIdx >= 0, retakeIdx < rects.count, rects[retakeIdx].height > 1 {
                    return rects[retakeIdx].width / rects[retakeIdx].height
                }
                return layout.slotAspectRatio
            }()
            let physOrientation = viewModel.photoboothPhysicalOrientation
            let isLandscape = physOrientation.isLandscape
            let uiRot = physOrientation.uiRotationDegrees
            let topClearance = topInset + 48
            let bottomClearance = bottomInset + 56
            let usableH = max(120, h - 2.0 * max(topClearance, bottomClearance))
            let guideW = min(w * 0.88, usableH * slotAspect)
            let guideH = guideW / max(0.3, slotAspect)
            let windowCenterY = h * 0.5

            ZStack {
                if !isLandscape {
                    boothCropMatteLayer(
                        canvasSize: CGSize(width: w, height: h),
                        windowSize: CGSize(width: guideW, height: guideH),
                        windowCenterY: windowCenterY,
                        frameStyle: activeFrame
                    )
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }

                VStack(spacing: 0) {
                    VStack(spacing: 6) {
                        HStack {
                            Spacer(minLength: 4)
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(viewModel.isPhotoboothSequenceRunning ? AlignTheme.studioRecordRed : AlignTheme.studioInkPrimary.opacity(0.78))
                                    .frame(width: 5.5, height: 5.5)

                                if let retakeIdx {
                                    Text("Chụp lại ô #\(retakeIdx + 1)")
                                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                                        .foregroundColor(AlignTheme.studioInkPrimary)
                                } else {
                                    let stepDisplay = min(targetTakes, capturedCount + 1)
                                    Text("\(stepDisplay) / \(targetTakes)")
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundColor(AlignTheme.studioInkPrimary)
                                }
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(AlignTheme.studioCanvas.opacity(0.60))
                                    .overlay(Capsule().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                            )
                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 12)

                        // Gợi ý tạo dáng tối giản (tùy chọn, mặc định tắt)
                        if viewModel.isPhotoboothPoseCueEnabled,
                           let cue = viewModel.photoboothCurrentPoseCue,
                           !cue.isEmpty {
                            Text(cue)
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule()
                                        .fill(AlignTheme.studioCanvas.opacity(0.62))
                                        .overlay(Capsule().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                                )
                                .transition(.opacity)
                        }
                    }
                    .padding(.top, max(4, topInset - 2))

                    Spacer()

                    // 3. Đáy khung ngắm: LUÔN chỉ 1 hàng/khay duy nhất (không bao giờ xếp chồng 2 panel)
                    if let pendingTake = viewModel.photoboothPendingReviewTake {
                        manualQuickReviewRow(take: pendingTake, currentCount: capturedCount, targetCount: targetTakes)
                            .padding(.horizontal, 12)
                            .padding(.bottom, max(6, bottomInset - 4))
                            .transition(.opacity)
                    } else if viewModel.isPhotoboothBackdropTrayOpen && !viewModel.isPhotoboothSequenceRunning {
                        liveStudioBackdropTray
                            .padding(.horizontal, 10)
                            .padding(.bottom, max(6, bottomInset - 4))
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if let retakeIdx {
                        retakeStatusBottomRow(slotIndex: retakeIdx)
                            .padding(.horizontal, 12)
                            .padding(.bottom, max(6, bottomInset - 4))
                    } else {
                        takeThumbnailBottomRow(
                            layout: layout,
                            targetTakes: targetTakes,
                            capturedCount: capturedCount,
                            availableWidth: max(120, w - 24)
                        )
                        .padding(.horizontal, 12)
                        .padding(.bottom, max(6, bottomInset - 4))
                    }
                }

                if viewModel.photoboothCountdownRemaining > 0 {
                    Text("\(viewModel.photoboothCountdownRemaining)")
                        .font(.system(size: 88, weight: .bold, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .shadow(color: Color.black.opacity(0.58), radius: 12, y: 3)
                        .rotationEffect(.degrees(uiRot))
                        .animation(.easeInOut(duration: 0.2), value: uiRot)
                        .position(x: w * 0.5, y: windowCenterY)
                        .id(viewModel.photoboothCountdownRemaining)
                        .transition(.scale(scale: 1.2).combined(with: .opacity))
                        .allowsHitTesting(false)
                }

                // 5. Chớp đèn Flash Studio lúc bấm màn trập
                if viewModel.photoboothFlashBlink {
                    Color.white.opacity(0.90)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: isLandscape)
        }
        .sheet(isPresented: $viewModel.isPhotoboothLiveFramePickerOpen) {
            liveFramePickerSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Live Studio Backdrop Tray

    private var liveStudioBackdropTray: some View {
        let activeBG = viewModel.photoboothLiveBackdrop
        let items: [PhotoboothStudioBackdrop] = {
            switch selectedLiveBackdropCategory {
            case .all:
                return PhotoboothStudioBackdrop.allCases
            case .studioScene:
                return [.original] + PhotoboothStudioBackdrop.allCases.filter { $0.category == .studioScene }
            case .seamlessTone:
                return [.original] + PhotoboothStudioBackdrop.allCases.filter { $0.category == .seamlessTone }
            }
        }()

        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(PhotoboothBackdropCategory.allCases) { cat in
                    let isSel = (selectedLiveBackdropCategory == cat)
                    Button(action: {
                        HapticFeedbackService.shared.triggerSelectionChange()
                        selectedLiveBackdropCategory = cat
                    }) {
                        Text(cat.rawValue)
                            .font(.system(size: 11.5, weight: isSel ? .semibold : .medium, design: .rounded))
                            .foregroundColor(isSel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 28)
                            .background(
                                Capsule().fill(isSel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated.opacity(0.75))
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                Button(action: {
                    viewModel.togglePhotoboothBackdropTray()
                }) {
                    Text("Xong")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .padding(.horizontal, 10)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(items) { bg in
                        let isSel = (activeBG == bg)
                        Button(action: {
                            viewModel.selectPhotoboothLiveBackdrop(bg)
                        }) {
                            VStack(spacing: 4) {
                                ZStack {
                                    if bg == .original {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(AlignTheme.studioElevated)
                                        Image(systemName: "slash.circle")
                                            .font(.system(size: 16, weight: .regular))
                                            .foregroundColor(AlignTheme.studioInkSecondary)
                                    } else if let thumb = PhotoboothAssetManager.shared.bundledBackdropThumbImage(for: bg) {
                                        Image(uiImage: thumb)
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                            .frame(width: 50, height: 62)
                                            .clipped()
                                    } else {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(
                                                RadialGradient(
                                                    colors: [bg.swatchColor, bg.swatchColor.opacity(0.74)],
                                                    center: .center,
                                                    startRadius: 2,
                                                    endRadius: 36
                                                )
                                            )
                                    }
                                }
                                .frame(width: 50, height: 62)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(
                                            isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioHairlineSubtle,
                                            lineWidth: isSel ? 1.8 : 0.5
                                        )
                                )

                                Text(bg.displayName)
                                    .font(.system(size: 10, weight: isSel ? .semibold : .regular, design: .rounded))
                                    .foregroundColor(isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                                    .lineLimit(1)
                                    .frame(width: 56)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
            }
            .padding(.bottom, 8)
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(AlignTheme.studioCanvas.opacity(0.86))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5)
                )
        )
    }

    // MARK: - Single Clean Bottom Rows

    private func retakeStatusBottomRow(slotIndex: Int) -> some View {
        HStack(spacing: 10) {
            Text("Bấm chụp để thay khung #\(slotIndex + 1)")
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .foregroundColor(AlignTheme.studioInkPrimary)
                .lineLimit(1)

            Spacer(minLength: 6)

            Button(action: {
                viewModel.cancelPhotoboothRetakeTarget()
                viewModel.openPhotoboothEditor()
            }) {
                Text("Quay lại")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .padding(.horizontal, 14)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(
                        Capsule()
                            .fill(AlignTheme.studioSurface.opacity(0.92))
                            .overlay(Capsule().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AlignTheme.studioCanvas.opacity(0.72))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5)
                )
        )
    }

    private func manualQuickReviewRow(take: PhotoboothCaptureTake, currentCount: Int, targetCount: Int) -> some View {
        HStack(spacing: 10) {
            let previewThumb = PhotoboothAssetManager.shared.cachedTakeThumbnail(
                takeID: take.id,
                cgImage: take.displayImage,
                variantKey: "\(take.studioBackdrop.rawValue)_\(take.isAIStyleActive)",
                maxSide: 140
            )
            Image(uiImage: previewThumb)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .scaleEffect(x: take.isMirrored ? -1 : 1, y: 1)
                .frame(width: 36, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("Đã chụp \(currentCount)/\(targetCount)")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                Text("Giữ ảnh này hay chụp lại?")
                    .font(.system(size: 11, weight: .regular, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkSecondary)
            }

            Spacer(minLength: 4)

            Button(action: {
                viewModel.retryPendingPhotoboothTake()
            }) {
                Text("Chụp lại")
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(
                        Capsule()
                            .fill(AlignTheme.studioElevated)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: {
                viewModel.keepPendingPhotoboothTake(autoOpenEditor: true)
            }) {
                Text("Giữ")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioActivePillInk)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(Capsule().fill(AlignTheme.studioActivePillFill))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AlignTheme.studioCanvas.opacity(0.84))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5)
                )
        )
    }

    private func takeThumbnailBottomRow(
        layout: PhotoboothLayout,
        targetTakes: Int,
        capturedCount: Int,
        availableWidth: CGFloat
    ) -> some View {
        let totalCells = max(targetTakes, capturedCount)
        let takes = viewModel.photoboothCapturedTakes
        let cellW: CGFloat = totalCells > 6 ? 34 : 38
        let cellH: CGFloat = totalCells > 6 ? 40 : 44

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: totalCells > 6 ? 5 : 6) {
                ForEach(0..<totalCells, id: \.self) { idx in
                    let take: PhotoboothCaptureTake? = idx < takes.count ? takes[idx] : nil
                    let fallbackSlot: PhotoboothSlotPhoto? = (take == nil && takes.isEmpty && idx < viewModel.photoboothSlots.count)
                        ? viewModel.photoboothSlots[idx]
                        : nil
                    let isCurrentNext = (idx == capturedCount)
                    let assignedSlotNum = take.flatMap { t in
                        viewModel.photoboothSelectedTakeIDs.firstIndex(of: t.id).map { $0 + 1 }
                    }

                    Button(action: {
                        if take != nil || fallbackSlot != nil {
                            viewModel.openPhotoboothEditor(startOnSelection: true)
                        }
                    }) {
                        ZStack(alignment: .topTrailing) {
                            Rectangle()
                                .fill(AlignTheme.studioCanvas.opacity(0.66))
                                .frame(width: cellW, height: cellH)

                            if let take {
                                let cellThumb = PhotoboothAssetManager.shared.cachedTakeThumbnail(
                                    takeID: take.id,
                                    cgImage: take.displayImage,
                                    variantKey: "\(take.studioBackdrop.rawValue)_\(take.isAIStyleActive)",
                                    maxSide: 120
                                )
                                Image(uiImage: cellThumb)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .scaleEffect(x: take.isMirrored ? -1 : 1, y: 1)
                                    .frame(width: cellW, height: cellH)
                                    .clipped()
                            } else if let fallbackSlot {
                                let slotThumb = PhotoboothAssetManager.shared.cachedTakeThumbnail(
                                    takeID: fallbackSlot.id,
                                    cgImage: fallbackSlot.displayImage,
                                    variantKey: "\(fallbackSlot.studioBackdrop.rawValue)_\(fallbackSlot.isAIStyleActive)",
                                    maxSide: 120
                                )
                                Image(uiImage: slotThumb)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .scaleEffect(x: fallbackSlot.isMirrored ? -1 : 1, y: 1)
                                    .frame(width: cellW, height: cellH)
                                    .clipped()
                            } else {
                                Text("\(idx + 1)")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundColor(isCurrentNext ? AlignTheme.studioInkPrimary : AlignTheme.studioInkTertiary)
                                    .frame(width: cellW, height: cellH)
                            }

                            if let num = assignedSlotNum, targetTakes > layout.slotCount {
                                Text("\(num)")
                                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(AlignTheme.studioActivePillInk)
                                    .frame(width: 14, height: 14)
                                    .background(Circle().fill(AlignTheme.studioActivePillFill))
                                    .padding(2)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(
                                    isCurrentNext ? AlignTheme.studioInkPrimary : AlignTheme.studioHairlineSubtle,
                                    lineWidth: isCurrentNext ? 1.4 : 0.5
                                )
                        )
                        .frame(minWidth: cellW, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ảnh số \(idx + 1)")
                }
            }
            .frame(minWidth: availableWidth, alignment: .center)
        }
    }

    // MARK: - Sharp 90-Degree WYSIWYG Studio Crop Matte (Centered Strictly at 0.5*h)
    @ViewBuilder
    private func boothCropMatteLayer(
        canvasSize: CGSize,
        windowSize: CGSize,
        windowCenterY: CGFloat,
        frameStyle: PhotoboothFrameStyle
    ) -> some View {
        let winRect = CGRect(
            x: (canvasSize.width - windowSize.width) * 0.5,
            y: windowCenterY - windowSize.height * 0.5,
            width: windowSize.width,
            height: windowSize.height
        )

        ZStack {
            Canvas { ctx, size in
                var outer = Path()
                outer.addRect(CGRect(origin: .zero, size: size))
                // Cửa sổ cắt vuông sắc cạnh 90° khớp 100% ảnh in Photobooth thật
                outer.addRect(winRect)
                ctx.fill(outer, with: .color(Color.black.opacity(0.54)), style: FillStyle(eoFill: true))

                if frameStyle == .kodak35mmSprocket || frameStyle == .studioFilmNegative || frameStyle == .cinemaAnamorphic {
                    let holeW: CGFloat = 6.0
                    let holeH: CGFloat = 9.0
                    var y = winRect.minY + 10
                    while y + holeH < winRect.maxY - 6 {
                        let leftR = CGRect(x: max(4, winRect.minX - 12), y: y, width: holeW, height: holeH)
                        let rightR = CGRect(x: min(size.width - holeW - 4, winRect.maxX + 6), y: y, width: holeW, height: holeH)
                        ctx.fill(Path(roundedRect: leftR, cornerRadius: 1.5), with: .color(Color.white.opacity(0.40)))
                        ctx.fill(Path(roundedRect: rightR, cornerRadius: 1.5), with: .color(Color.white.opacity(0.40)))
                        y += 22
                    }
                }
            }

            Rectangle()
                .stroke(Color.white.opacity(0.56), lineWidth: 0.75)
                .frame(width: windowSize.width, height: windowSize.height)
                .position(x: canvasSize.width * 0.5, y: windowCenterY)
        }
    }

    // MARK: - Pre-Capture Layout, Pool & Frame Setup Sheet (Chọn khung trước khi chụp để đủ ảnh, không dùng chung)
    private var liveFramePickerSheet: some View {
        let activeLayout = viewModel.photoboothStripConfig.layout
        let activeFrame = viewModel.photoboothStripConfig.frameStyle
        let targetTakes = viewModel.photoboothCapturePoolMode.targetTakeCount(for: activeLayout)
        let ctaLabel = targetTakes > activeLayout.slotCount
            ? "Bắt đầu chụp (\(targetTakes)→\(activeLayout.slotCount) ảnh)"
            : "Bắt đầu chụp (\(activeLayout.slotCount) ảnh)"

        return NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.vertical, showsIndicators: true) {
                    liveFrameSelectorStrip(activeLayout: activeLayout, activeFrame: activeFrame)
                        .padding(.vertical, 12)
                }

                // Nút xác nhận chính cố định dưới đáy: chọn xong bố cục & khung là vào chụp đủ ảnh ngay
                VStack(spacing: 0) {
                    Rectangle().fill(AlignTheme.studioHairlineSubtle).frame(height: 0.5)
                    Button(action: {
                        HapticFeedbackService.shared.triggerSelectionChange()
                        viewModel.isPhotoboothLiveFramePickerOpen = false
                    }) {
                        Text(ctaLabel)
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                            .foregroundColor(AlignTheme.studioActivePillInk)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(
                                Capsule().fill(AlignTheme.studioActivePillFill)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
                }
                .background(AlignTheme.studioSurface.ignoresSafeArea(edges: .bottom))
            }
            .background(AlignTheme.studioCanvas.ignoresSafeArea())
            .navigationTitle("Chọn khung trước khi chụp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatibleTopBarTrailing) {
                    Button("Xong") {
                        viewModel.isPhotoboothLiveFramePickerOpen = false
                    }
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                }
            }
            .preferredColorScheme(.dark)
        }
    }

    private func liveFrameSelectorStrip(activeLayout: PhotoboothLayout, activeFrame: PhotoboothFrameStyle) -> some View {
        let filteredLiveFrames = PhotoboothFrameStyle.allCases.filter { frame in
            frame != .customAITexture && (selectedLiveFrameCategory == .all || frame.category == selectedLiveFrameCategory)
        }
        let frameColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

        return VStack(alignment: .leading, spacing: 18) {
            // 1. Bố cục (đủ 10 bố cục kể cả Polaroid & Tạp chí 3 khung)
            VStack(alignment: .leading, spacing: 8) {
                Text("Bố cục")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .padding(.horizontal, 16)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(PhotoboothLayout.allCases) { item in
                            let isSel = (activeLayout == item)
                            Button(action: {
                                viewModel.selectPhotoboothLayout(item)
                            }) {
                                VStack(spacing: 3) {
                                    Text(item.shortBadge)
                                        .font(.system(size: 12.5, weight: isSel ? .semibold : .medium, design: .rounded))
                                        .foregroundColor(AlignTheme.studioInkPrimary)
                                    Text("\(item.slotCount) ảnh")
                                        .font(.system(size: 10, weight: .regular, design: .rounded))
                                        .foregroundColor(isSel ? AlignTheme.studioInkPrimary.opacity(0.75) : AlignTheme.studioInkSecondary)
                                }
                                .padding(.horizontal, 14)
                                .frame(minWidth: 56, minHeight: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(isSel ? AlignTheme.studioElevated : AlignTheme.studioSurface)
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
            }

            // 2. Chế độ chụp nhiều chọn ảnh đẹp + Gợi ý tạo dáng
            VStack(alignment: .leading, spacing: 8) {
                Text("Chụp chọn ảnh")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .padding(.horizontal, 16)

                HStack(spacing: 8) {
                    ForEach(PhotoboothCapturePoolMode.allCases) { mode in
                        let isSel = (viewModel.photoboothCapturePoolMode == mode)
                        let target = mode.targetTakeCount(for: activeLayout)
                        let label = mode == .exact
                            ? "Đúng \(activeLayout.slotCount)"
                            : "Chụp \(target) chọn \(activeLayout.slotCount)"
                        Button(action: {
                            viewModel.setPhotoboothCapturePoolMode(mode)
                        }) {
                            Text(label)
                                .font(.system(size: 12, weight: isSel ? .semibold : .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(isSel ? AlignTheme.studioElevated : AlignTheme.studioSurface)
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

                // Bật nhanh mã QR ngay khi chọn khung trước lúc chụp (dùng được trên mọi khung & bố cục)
                Toggle(isOn: $viewModel.photoboothStripConfig.showQRStamp) {
                    Text("Thêm mã QR vào khung")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                }
                .tint(AlignTheme.studioPositive)
                .padding(.horizontal, 14)
                .frame(minHeight: 46)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AlignTheme.studioSurface)
                )
                .padding(.horizontal, 16)
            }

            // 3. Lọc nhóm & 71 khung in thật với thumbnail đúng bố cục đang chọn
            VStack(alignment: .leading, spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(PhotoboothFrameCategory.allCases) { cat in
                            let isSel = selectedLiveFrameCategory == cat
                            Button(action: {
                                HapticFeedbackService.shared.triggerSelectionChange()
                                selectedLiveFrameCategory = cat
                            }) {
                                VStack(spacing: 4) {
                                    Text(cat.rawValue)
                                        .font(.system(size: 12.5, weight: isSel ? .semibold : .regular, design: .rounded))
                                        .foregroundColor(isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                                    Rectangle()
                                        .fill(isSel ? AlignTheme.studioInkPrimary : Color.clear)
                                        .frame(height: 1.5)
                                }
                                .frame(minHeight: 44)
                                .fixedSize(horizontal: true, vertical: false)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }

                LazyVGrid(columns: frameColumns, spacing: 12) {
                    ForEach(filteredLiveFrames) { frame in
                        let isSel = (activeFrame == frame)
                        Button(action: {
                            viewModel.selectPhotoboothFrameStyle(frame)
                        }) {
                            VStack(spacing: 5) {
                                PhotoboothFrameThumbPreview(
                                    frame: frame,
                                    layout: activeLayout,
                                    width: 64,
                                    height: 84,
                                    isSelected: isSel
                                )

                                Text(frame.displayName)
                                    .font(.system(size: 10.5, weight: isSel ? .semibold : .regular, design: .rounded))
                                    .foregroundColor(isSel ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

// MARK: - Accurate Layout-Aware Frame Thumbnail (Shared Between Camera Sheet & Editor)
struct PhotoboothFrameThumbPreview: View {
    let frame: PhotoboothFrameStyle
    let layout: PhotoboothLayout
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool

    var body: some View {
        let thumbAspect = layout.aspectRatio
        let fittedW = min(width, height * thumbAspect)
        let fittedH = fittedW / max(0.25, thumbAspect)
        let thumbSize = CGSize(width: fittedW, height: fittedH)
        let slotRects = layout.slotRects(in: thumbSize, marginScale: 1.0)

        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AlignTheme.studioSurface)
                .frame(width: width, height: height)

            ZStack {
                if let texName = frame.bundledTextureFilename,
                   let uiImg = PhotoboothAssetManager.shared.bundledFrameTextureImage(filename: texName) {
                    Image(uiImage: uiImg)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: fittedW, height: fittedH)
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
                        .frame(width: fittedW, height: fittedH)
                }

                if frame == .customAITexture {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                } else {
                    Canvas { ctx, size in
                        let cellFill = frame.usesLightInk
                            ? Color.white.opacity(0.22)
                            : Color.black.opacity(0.22)
                        for rect in slotRects {
                            ctx.fill(Path(rect), with: .color(cellFill))
                        }
                        if frame == .christmasCrimsonDoodle, let first = slotRects.first {
                            ctx.stroke(Path(first), with: .color(Color.white.opacity(0.88)), lineWidth: 1.2)
                        } else if frame == .vietnamSeptember2 {
                            let r = min(size.width, size.height) * 0.11
                            let dot = CGRect(x: size.width * 0.08, y: size.height * 0.04, width: r * 2, height: r * 2)
                            ctx.fill(Path(ellipseIn: dot), with: .color(Color(red: 0.80, green: 0.13, blue: 0.16)))
                        }
                    }
                    .frame(width: fittedW, height: fittedH)
                }
            }
            .frame(width: fittedW, height: fittedH)
            .clipShape(Rectangle())
            .overlay(
                Rectangle()
                    .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5)
            )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(
                    isSelected ? AlignTheme.studioInkPrimary : AlignTheme.studioHairlineSubtle,
                    lineWidth: isSelected ? 1.5 : 0.5
                )
        )
    }
}

public struct PhotoboothBottomControlDeck: View {
    @ObservedObject var viewModel: CameraViewModel
    let compact: Bool

    public init(viewModel: CameraViewModel, compact: Bool = false) {
        self.viewModel = viewModel
        self.compact = compact
    }

    private var deckHeight: CGFloat { compact ? 148 : 156 }

    public var body: some View {
        let isRunning = viewModel.isPhotoboothSequenceRunning
        let activeFrame = viewModel.photoboothStripConfig.frameStyle
        let flashMode = viewModel.activeFlashMode

        VStack(spacing: compact ? 6 : 8) {
            HStack(alignment: .center, spacing: 0) {
                HStack {
                    sessionPreviewTriggerButton
                        .frame(width: 50, height: 50)
                    Spacer()
                }
                .frame(maxWidth: .infinity)

                MainCaptureButton(viewModel: viewModel)
                    .frame(width: 80, height: 80)

                HStack {
                    Spacer()
                    CameraFlipButton(viewModel: viewModel)
                        .frame(width: 50, height: 50)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, compact ? 16 : 20)

            HStack(spacing: 8) {
                Button(action: {
                    HapticFeedbackService.shared.triggerSelectionChange()
                    viewModel.isPhotoboothLiveFramePickerOpen = true
                }) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(activeFrame.swatchColors.first ?? AlignTheme.studioInkPrimary)
                            .frame(width: 12, height: 12)
                            .overlay(Circle().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                        Text("Khung")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 36)
                    .background(
                        Capsule()
                            .fill(AlignTheme.studioSurface)
                            .overlay(Capsule().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.5))
                    )
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isRunning)
                .accessibilityLabel("Chọn bố cục và khung Photobooth")

                liveBackdropTriggerButton
                    .frame(maxWidth: .infinity)

                Button(action: {
                    viewModel.toggleFlash()
                }) {
                    let flashIcon: String = {
                        switch flashMode {
                        case .on: return "bolt.fill"
                        case .auto: return "bolt.badge.a.fill"
                        case .off: return "bolt.slash"
                        @unknown default: return "bolt.badge.a.fill"
                        }
                    }()
                    let flashLabel: String = {
                        switch flashMode {
                        case .on: return "Đèn: Bật"
                        case .auto: return "Đèn: Auto"
                        case .off: return "Đèn: Tắt"
                        @unknown default: return "Đèn"
                        }
                    }()
                    let flashActive = (flashMode == .on)

                    HStack(spacing: 5) {
                        Image(systemName: flashIcon)
                            .font(.system(size: 12, weight: .medium))
                        Text(flashLabel)
                            .font(.system(size: 12, weight: flashActive ? .semibold : .medium, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundColor(flashMode == .off ? AlignTheme.studioInkSecondary : AlignTheme.studioInkPrimary)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 36)
                    .background(
                        Capsule()
                            .fill(flashActive ? AlignTheme.studioElevated : AlignTheme.studioSurface)
                            .overlay(
                                Capsule().stroke(
                                    flashActive ? AlignTheme.studioInkPrimary.opacity(0.65) : AlignTheme.studioHairlineSubtle,
                                    lineWidth: flashActive ? 1.0 : 0.5
                                )
                            )
                    )
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isRunning)
                .accessibilityLabel("Chuyển chế độ đèn Flash")
            }
            .padding(.horizontal, compact ? 16 : 20)
            .padding(.bottom, 4)
            .opacity(isRunning ? 0.45 : 1.0)
        }
        .padding(.top, compact ? 2 : 4)
        .padding(.bottom, compact ? 4 : 6)
        .frame(height: deckHeight)
        .frame(maxWidth: .infinity)
        .background(AlignTheme.studioCanvas.ignoresSafeArea(edges: .bottom))
    }

    private var sessionPreviewTriggerButton: some View {
        let takes = viewModel.photoboothCapturedTakes
        let filled = viewModel.photoboothFilledCount
        let count = max(takes.count, filled)
        let latestTake = takes.last
        let fallbackSlot = viewModel.photoboothSlots.compactMap { $0 }.last
        let hasPhotos = (count > 0)

        return Button(action: {
            guard hasPhotos else { return }
            HapticFeedbackService.shared.triggerSelectionChange()
            viewModel.openPhotoboothEditor()
        }) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let latestTake {
                        let thumb = PhotoboothAssetManager.shared.cachedTakeThumbnail(
                            takeID: latestTake.id,
                            cgImage: latestTake.displayImage,
                            variantKey: "\(latestTake.studioBackdrop.rawValue)_\(latestTake.isAIStyleActive)",
                            maxSide: 140
                        )
                        Image(uiImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .scaleEffect(x: latestTake.isMirrored ? -1 : 1, y: 1)
                    } else if let fallbackSlot {
                        let thumb = PhotoboothAssetManager.shared.cachedTakeThumbnail(
                            takeID: fallbackSlot.id,
                            cgImage: fallbackSlot.displayImage,
                            variantKey: "\(fallbackSlot.studioBackdrop.rawValue)_\(fallbackSlot.isAIStyleActive)",
                            maxSide: 140
                        )
                        Image(uiImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .scaleEffect(x: fallbackSlot.isMirrored ? -1 : 1, y: 1)
                    } else {
                        AlignTheme.studioSurface
                            .overlay {
                                Image(systemName: "photo.stack")
                                    .font(.system(size: 16, weight: .regular))
                                    .foregroundColor(AlignTheme.studioInkTertiary)
                            }
                    }
                }
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(
                            hasPhotos ? AlignTheme.studioInkPrimary.opacity(0.60) : AlignTheme.studioHairlineSubtle,
                            lineWidth: hasPhotos ? 1.0 : 0.5
                        )
                )

                if hasPhotos {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(AlignTheme.studioActivePillInk)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(Capsule().fill(AlignTheme.studioActivePillFill))
                        .offset(x: 4, y: -4)
                }
            }
            .frame(width: 50, height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!hasPhotos || viewModel.isPhotoboothSequenceRunning)
        .accessibilityLabel(hasPhotos ? "Mở trình chỉnh sửa Photobooth (\(count) ảnh)" : "Chưa có ảnh Photobooth")
    }

    private var liveBackdropTriggerButton: some View {
        let activeBG = viewModel.photoboothLiveBackdrop
        let isTrayOpen = viewModel.isPhotoboothBackdropTrayOpen
        let isOn = activeBG != .original

        return Button(action: {
            viewModel.togglePhotoboothBackdropTray()
        }) {
            HStack(spacing: 5) {
                if isOn {
                    if let thumb = PhotoboothAssetManager.shared.bundledBackdropThumbImage(for: activeBG) {
                        Image(uiImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 15, height: 15)
                            .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(activeBG.swatchColor)
                            .frame(width: 13, height: 13)
                    }
                } else {
                    Image(systemName: "person.crop.rectangle")
                        .font(.system(size: 12, weight: .medium))
                }
                Text(isOn ? activeBG.displayName : "Phông nền")
                    .font(.system(size: 11.5, weight: (isTrayOpen || isOn) ? .semibold : .medium, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundColor(isTrayOpen ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 36)
            .background(
                Capsule()
                    .fill(isTrayOpen ? AlignTheme.studioActivePillFill : (isOn ? AlignTheme.studioElevated : AlignTheme.studioSurface))
                    .overlay(
                        Capsule().stroke(
                            isOn && !isTrayOpen ? AlignTheme.studioInkPrimary.opacity(0.65) : AlignTheme.studioHairlineSubtle,
                            lineWidth: isOn && !isTrayOpen ? 1.0 : 0.5
                        )
                    )
            )
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isPhotoboothSequenceRunning)
        .accessibilityLabel("Chọn phông nền studio giả lập trực tiếp")
    }
}
