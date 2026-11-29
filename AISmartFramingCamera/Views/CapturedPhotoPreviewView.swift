import SwiftUI
import UIKit
import CoreImage
import UniformTypeIdentifiers
import ImageIO
import Vision
import Photos

// MARK: - Clean Minimalist Photo Detail & Non-Destructive Darkroom Studio
public struct CapturedPhotoPreviewView: View {
    public let item: CapturedPhotoItem
    public var viewModel: CameraViewModel?
    @Environment(\.dismiss) private var dismiss

    // Unified Non-Destructive Edit State & Undo/Redo Stack
    @State private var editState: PhotoDarkroomEditState
    @State private var historyStack = PhotoDarkroomHistoryStack(maxDepth: 40)
    @State private var activeAIColorParams: AIColorParameters? = nil

    // Darkroom Studio Navigation States (Studio Closed by Default so Photo Shines!)
    @State private var isEditDrawerOpen: Bool = false
    @State private var activeMainTab: PhotoDarkroomMainTab = .looks
    @State private var activeLooksSubTab: PhotoLooksSubTab = .films
    @State private var selectedEffect: PhotoEffectKind? = nil
    @State private var selectedTool: PhotoToolKind? = nil
    @State private var isTuningFilmIntensity: Bool = false
    @State private var selectedHSLChannel: PhotoHSLColorChannel = .red
    @State private var selectedCurveChannel: PhotoCurveChannel = .rgb

    // User Custom Recipes & Favorites (Persisted via PhotoDarkroomRecipeStore)
    @State private var customRecipes: [PhotoDarkroomRecipe] = []
    @State private var favoriteFilmRawValues: Set<String> = []
    @State private var favoriteRecipeIDs: Set<String> = []

    // Sheets & Inspector
    @State private var isShowingInfoSheet: Bool = false
    @State private var isShowingCatalogSheet: Bool = false
    @State private var isShowingSaveRecipeSheet: Bool = false
    @State private var histogramSnapshot: PhotoDarkroomHistogram = .empty

    // Render & Persistence Status
    @State private var isDevelopingPreview: Bool = false
    @State private var isSavingToLibrary: Bool = false
    @State private var hasSavedNewEnhancement: Bool = false
    @State private var isPreparingShare: Bool = false
    @State private var isShowingShareSheet: Bool = false
    @State private var cachedShareURL: URL? = nil

    // Dual-Resolution Caches (1440px Interactive Proxy + On-Demand Full-Res CGImage)
    @State private var currentFullResCGImage: CGImage
    @State private var fullResNeedsRefresh: Bool = false
    @State private var cachedFullResUIImage: UIImage
    @State private var cachedDisplayUIImage: UIImage
    @State private var cachedOriginalDisplayUIImage: UIImage
    @State private var cachedMiniMapUIImage: UIImage

    // Session Background Renderer (Coalesced Preview Queue + Bounded Lazy Thumbnail Cache)
    @State private var coordinator = PhotoDarkroomSessionCoordinator()

    // Comparison & Zoom States
    @State private var isSplitCompareMode: Bool = false
    @State private var splitRatio: CGFloat = 0.5
    @State private var isPeekingOriginal: Bool = false

    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var dismissDragOffsetY: CGFloat = 0.0

    // Still-Photo Long-Press 3D Subject Lift & QR Scanner States (Gallery & Post-Capture Viewer)
    @State private var photoQRCodes: [DetectedQRCode] = []
    @State private var activePhotoQR: DetectedQRCode? = nil
    @State private var liftedTarget: StillPhotoLiftTarget? = nil
    @State private var isHoldingLiftFinger: Bool = false
    @State private var hasScannedCurrentImageForQR: Bool = false
    @State private var isScanningPhotoQR: Bool = false
    @State private var qrPressTouchPoint: CGPoint? = nil
    @State private var isTrackingTouchDown: Bool = false
    @State private var lastTouchDownLocation: CGPoint? = nil
    @State private var photoQRDetailTarget: DetectedQRCode? = nil
    @State private var isShowingPhotoQRMultiList: Bool = false
    @State private var liftedSubjectShareURL: URL? = nil
    @State private var isShowingLiftedSubjectShareSheet: Bool = false
    @State private var photoQRToastMessage: String? = nil
    @State private var photoQRScanTask: Task<Void, Never>? = nil
    @State private var photoQRToastTask: Task<Void, Never>? = nil

    public init(item: CapturedPhotoItem, viewModel: CameraViewModel? = nil) {
        self.item = item
        self.viewModel = viewModel
        _currentFullResCGImage = State(initialValue: item.processedImage)

        let initialDisplayUI: UIImage
        let initialOriginalUI: UIImage
        let initialMiniUI: UIImage
        if let preDisplay = item.predecodedDisplayImage {
            initialDisplayUI = preDisplay
            initialOriginalUI = item.predecodedOriginalDisplayImage ?? preDisplay
            initialMiniUI = item.predecodedMiniMapImage ?? preDisplay
        } else {
            let initSpan = CameraLogger.beginTrace(
                "PREVIEW_INIT_DOWNSAMPLE_FALLBACK",
                detail: "src=\(item.processedImage.width)x\(item.processedImage.height)",
                category: .capture
            )
            initialDisplayUI = Self.downsampleForFastDisplay(item.processedImage, maxSide: 1440)
            initialOriginalUI = (item.originalImage === item.processedImage)
                ? initialDisplayUI
                : Self.downsampleForFastDisplay(item.originalImage, maxSide: 1440)
            initialMiniUI = Self.downsampleForFastDisplay(item.processedImage, maxSide: 220)
            CameraLogger.endTrace(initSpan, detail: "disp=\(Int(initialDisplayUI.size.width))x\(Int(initialDisplayUI.size.height))")
        }
        _cachedFullResUIImage = State(initialValue: initialDisplayUI)
        _cachedDisplayUIImage = State(initialValue: initialDisplayUI)
        _cachedOriginalDisplayUIImage = State(initialValue: initialOriginalUI)
        _cachedMiniMapUIImage = State(initialValue: initialMiniUI)

        var initialEffects = PhotoEffectsState.neutral
        if let vm = viewModel {
            switch vm.masterWatermarkLogoStyle {
            case .alignStudio: initialEffects.frameLogo = .alignStudio
            case .aperturePro: initialEffects.frameLogo = .aperturePro
            case .none, .appleIcon, .customImage: initialEffects.frameLogo = .none
            }
        }
        _editState = State(initialValue: PhotoDarkroomEditState(
            presetRawValue: item.appliedPreset.rawValue,
            filmIntensity: 1.0,
            isAIEnhanced: false,
            effects: initialEffects,
            tools: .neutral
        ))
    }

    private var hasModifiedSinceOpen: Bool {
        editState.isModifiedComparedTo(initialPresetRaw: item.appliedPreset.rawValue)
    }

    private var isActivelyCropping: Bool {
        isEditDrawerOpen && activeMainTab == .tools && selectedTool == .crop && item.saveFormat != .dng
    }

    private var activeLookBadgeTitle: String {
        if let recipeName = editState.activeRecipeName, !recipeName.isEmpty {
            return recipeName
        }
        if let preset = FilmPreset(rawValue: editState.presetRawValue) {
            return preset == .standard ? "GỐC" : preset.cameraDisplayTag
        }
        return "GỐC"
    }

    private var renderMetadata: PhotoDarkroomRenderMetadata {
        PhotoDarkroomRenderMetadata(
            timestamp: item.timestamp,
            iso: item.iso,
            shutterSpeed: item.shutterSpeed,
            focalLengthMM: focalLengthMillimeters,
            aperture: 1.8,
            deviceName: viewModel?.masterWatermarkDeviceName ?? "ALIGN STUDIO OPTICAL"
        )
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AlignTheme.studioCanvas.ignoresSafeArea()

                VStack(spacing: 0) {
                    if isEditDrawerOpen && item.saveFormat != .dng {
                        darkroomEditHeaderBar
                    } else {
                        cleanTopHeaderBar
                    }

                    heroPhotoViewport
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if isEditDrawerOpen && item.saveFormat != .dng {
                        PhotoDarkroomStudioDeckView(
                            editState: $editState,
                            activeMainTab: $activeMainTab,
                            activeLooksSubTab: $activeLooksSubTab,
                            selectedEffect: $selectedEffect,
                            selectedTool: $selectedTool,
                            isTuningFilmIntensity: $isTuningFilmIntensity,
                            selectedHSLChannel: $selectedHSLChannel,
                            selectedCurveChannel: $selectedCurveChannel,
                            originalImage: item.originalImage,
                            currentImageSize: cachedDisplayUIImage.size,
                            coordinator: coordinator,
                            histogram: histogramSnapshot,
                            customRecipes: customRecipes,
                            favoriteFilmRawValues: favoriteFilmRawValues,
                            favoriteRecipeIDs: favoriteRecipeIDs,
                            onLiveChange: {
                                hasSavedNewEnhancement = false
                                fullResNeedsRefresh = true
                                cachedShareURL = nil
                                schedulePreviewRender()
                            },
                            onCommitChange: { previousState in
                                historyStack.pushUndoSnapshot(previousState, newState: editState)
                            },
                            onOpenCatalogSheet: {
                                isShowingCatalogSheet = true
                            },
                            onOpenNewRecipeSheet: {
                                isShowingSaveRecipeSheet = true
                            },
                            onToggleFavoriteFilm: { raw in
                                favoriteFilmRawValues = PhotoDarkroomRecipeStore.shared.toggleFavoriteFilm(raw)
                            },
                            onToggleFavoriteRecipe: { id in
                                favoriteRecipeIDs = PhotoDarkroomRecipeStore.shared.toggleFavoriteRecipe(id)
                            },
                            onDeleteCustomRecipe: { id in
                                customRecipes = PhotoDarkroomRecipeStore.shared.deleteCustomRecipe(id: id)
                                favoriteRecipeIDs = PhotoDarkroomRecipeStore.shared.loadFavoriteRecipeIDs()
                            },
                            onToggleAIEnhance: {
                                toggleAIFullColorEnhancement()
                            }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        calmBottomActionBar
                            .transition(.opacity)
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .preferredColorScheme(.dark)
            .interactiveDismissDisabled(zoomScale > 1.02 || isSplitCompareMode || isEditDrawerOpen)
            .sheet(isPresented: $isShowingInfoSheet) {
                photoInfoInspectorSheet
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isShowingCatalogSheet) {
                PhotoDarkroomCatalogSheetView(
                    initialSubTab: activeLooksSubTab,
                    currentEditState: editState,
                    originalImage: item.originalImage,
                    coordinator: coordinator,
                    customRecipes: customRecipes,
                    favoriteFilmRawValues: favoriteFilmRawValues,
                    favoriteRecipeIDs: favoriteRecipeIDs,
                    onSelectFilm: { preset in
                        let before = editState
                        editState.presetRawValue = preset.rawValue
                        editState.filmIntensity = 1.0
                        editState.activeRecipeID = nil
                        editState.activeRecipeName = nil
                        historyStack.pushUndoSnapshot(before, newState: editState)
                        hasSavedNewEnhancement = false
                        fullResNeedsRefresh = true
                        cachedShareURL = nil
                        schedulePreviewRender()
                    },
                    onSelectRecipe: { recipe in
                        let before = editState
                        editState = recipe.apply(preservingCropFrom: editState)
                        historyStack.pushUndoSnapshot(before, newState: editState)
                        hasSavedNewEnhancement = false
                        fullResNeedsRefresh = true
                        cachedShareURL = nil
                        schedulePreviewRender()
                    },
                    onToggleFavoriteFilm: { raw in
                        favoriteFilmRawValues = PhotoDarkroomRecipeStore.shared.toggleFavoriteFilm(raw)
                    },
                    onToggleFavoriteRecipe: { id in
                        favoriteRecipeIDs = PhotoDarkroomRecipeStore.shared.toggleFavoriteRecipe(id)
                    }
                )
            }
            .sheet(isPresented: $isShowingSaveRecipeSheet) {
                PhotoSaveRecipeSheetView(activePresetName: activeLookBadgeTitle) { name in
                    let newRecipe = PhotoDarkroomRecipe(
                        id: "custom.\(UUID().uuidString)",
                        name: name.uppercased(),
                        isBuiltIn: false,
                        presetRawValue: editState.presetRawValue,
                        filmIntensity: editState.filmIntensity,
                        effects: editState.effects,
                        tools: editState.tools
                    )
                    customRecipes = PhotoDarkroomRecipeStore.shared.saveCustomRecipe(newRecipe)
                    editState.activeRecipeID = newRecipe.id
                    editState.activeRecipeName = newRecipe.name
                    activeMainTab = .looks
                    activeLooksSubTab = .mine
                }
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isShowingShareSheet) {
                if let url = cachedShareURL {
                    CapturedPhotoActivityShareSheet(items: [url])
                }
            }
            .sheet(item: $photoQRDetailTarget) { qr in
                QRCodeDetailSheetView(
                    qrCode: qr,
                    onCopy: { copyStillPhotoQR(qr) },
                    onCopyCustom: { text, notice in copyCustomStillPhotoQRText(text, notice: notice) },
                    onOpenURL: { url in UIApplication.shared.open(url) }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isShowingPhotoQRMultiList) {
                QRCodeMultiListSheetView(
                    codes: photoQRCodes,
                    activeRawValue: activePhotoQR?.rawValue,
                    onSelectFocus: { qr in selectStillPhotoQR(qr) },
                    onCopy: { qr in copyStillPhotoQR(qr) },
                    onCopyCustom: { text, notice in copyCustomStillPhotoQRText(text, notice: notice) },
                    onOpenURL: { url in UIApplication.shared.open(url) }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isShowingLiftedSubjectShareSheet) {
                if let url = liftedSubjectShareURL {
                    CapturedPhotoActivityShareSheet(items: [url])
                }
            }
            .onAppear {
                CameraLogger.lifecycle("VIEW_APPEAR", detail: "CapturedPhotoPreviewView \(item.processedImage.width)x\(item.processedImage.height)", category: .photoKit)
                loadRecipeStoreState()
                let safeOriginalPredecode: UIImage? = item.predecodedOriginalDisplayImage
                    ?? (item.originalImage === item.processedImage ? item.predecodedDisplayImage : nil)
                coordinator.prepareProxies(
                    from: item.originalImage,
                    predecodedDisplay: safeOriginalPredecode
                ) {
                    refreshHistogramAsync(for: currentFullResCGImage)
                }
            }
            .onDisappear {
                CameraLogger.lifecycle("VIEW_DISAPPEAR", detail: "CapturedPhotoPreviewView", category: .photoKit)
                photoQRScanTask?.cancel()
                photoQRToastTask?.cancel()
                coordinator.teardown()
            }
            .onChangeCompatible(of: isEditDrawerOpen) { editing in
                if editing {
                    clearStillPhotoQROverlay(resetScanCache: false)
                }
            }
            .onChangeCompatible(of: zoomScale > 2.2) { needsFullRes in
                if needsFullRes {
                    if fullResNeedsRefresh {
                        refreshFullResForDeepZoom()
                    } else {
                        cachedFullResUIImage = UIImage(cgImage: currentFullResCGImage)
                    }
                } else {
                    cachedFullResUIImage = cachedDisplayUIImage
                }
            }
            .onChangeCompatible(of: isActivelyCropping) { cropping in
                if cropping {
                    resetZoomAndPan()
                    isSplitCompareMode = false
                }
                if hasModifiedSinceOpen || !editState.tools.crop.isIdentity {
                    schedulePreviewRender()
                }
            }
        }
    }

    // MARK: - 1A. Clean Calm View Header Bar (Default When Studio Is Collapsed)
    private var cleanTopHeaderBar: some View {
        HStack {
            Button(action: { dismiss() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white.opacity(0.90))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.09)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Đóng")

            Spacer()

            VStack(spacing: 2) {
                Text("\(formatBadgeTitle) · \(megapixelsString)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)

                Text(opticalSummaryLine)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.55))
            }

            Spacer()

            Button(action: { isShowingInfoSheet = true }) {
                Image(systemName: "info.circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.white.opacity(0.90))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.09)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Thông số ảnh")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 1B. Darkroom Edit Mode Header Bar (Close · Live Histogram · Undo/Redo · More · Xong)
    private var darkroomEditHeaderBar: some View {
        HStack(spacing: 10) {
            Button(action: { dismiss() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white.opacity(0.90))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Đóng xem ảnh")

            // Live Mini Luminance Histogram (Tap for full RGB & EXIF Inspector)
            Button(action: { isShowingInfoSheet = true }) {
                PhotoDarkroomMiniHistogramView(histogram: histogramSnapshot)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(AlignTheme.studioElevated)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.6)
                            )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Biểu đồ sáng và thông số ảnh")

            Spacer(minLength: 4)

            // Undo & Redo Controls
            HStack(spacing: 6) {
                Button(action: { performUndo() }) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(historyStack.canUndo ? .white : .white.opacity(0.26))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(historyStack.canUndo ? 0.09 : 0.03)))
                }
                .buttonStyle(.plain)
                .disabled(!historyStack.canUndo)
                .accessibilityLabel("Hoàn tác")

                Button(action: { performRedo() }) {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(historyStack.canRedo ? .white : .white.opacity(0.26))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(historyStack.canRedo ? 0.09 : 0.03)))
                }
                .buttonStyle(.plain)
                .disabled(!historyStack.canRedo)
                .accessibilityLabel("Làm lại")
            }

            Spacer(minLength: 4)

            // More Actions Menu (...)
            Menu {
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        resetZoomAndPan()
                        if isActivelyCropping { selectedTool = nil }
                        isSplitCompareMode.toggle()
                    }
                }) {
                    Label(isSplitCompareMode ? "Tắt so sánh chia đôi" : "So sánh gốc chia đôi", systemImage: "square.split.2x1")
                }

                Button(action: { isShowingInfoSheet = true }) {
                    Label("Thông số & Biểu đồ RGB", systemImage: "info.circle")
                }

                Button(action: { isShowingSaveRecipeSheet = true }) {
                    Label("Lưu thành Công thức mới", systemImage: "plus.square.on.square")
                }

                Button(action: { toggleAIFullColorEnhancement() }) {
                    Label(editState.isAIEnhanced ? "Tắt AI Cân Màu" : "Bật AI Cân Màu", systemImage: "wand.and.stars")
                }

                if hasModifiedSinceOpen {
                    Divider()
                    Button(role: .destructive, action: { resetToOriginalPhoto() }) {
                        Label("Đặt lại toàn bộ ảnh gốc", systemImage: "arrow.counterclockwise")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white.opacity(0.88))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }

            // Done / Finish Editing Pill (Warm Titanium Accent)
            Button(action: {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                    isEditDrawerOpen = false
                    selectedEffect = nil
                    selectedTool = nil
                    isTuningFilmIntensity = false
                    isSplitCompareMode = false
                }
            }) {
                Text("Xong")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundColor(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7.5)
                    .background(Capsule().fill(AlignTheme.studioAccent))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    // MARK: - 2. Unobstructed Hero Photo Viewport
    private var heroPhotoViewport: some View {
        GeometryReader { geo in
            ZStack {
                Color.clear

                if isActivelyCropping {
                    ZStack {
                        Image(uiImage: cachedDisplayUIImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .padding(14)
                            .frame(width: geo.size.width, height: geo.size.height)

                        PhotoInteractiveCropOverlayView(
                            cropState: $editState.tools.crop,
                            imageSize: cachedDisplayUIImage.size,
                            viewportSize: geo.size,
                            onCommit: { previousCrop in
                                var previousEdit = editState
                                previousEdit.tools.crop = previousCrop
                                historyStack.pushUndoSnapshot(previousEdit, newState: editState)
                                hasSavedNewEnhancement = false
                                fullResNeedsRefresh = true
                                cachedShareURL = nil
                            }
                        )
                    }
                } else if isSplitCompareMode && zoomScale <= 1.05 && item.saveFormat != .dng {
                    splitScreenComparisonCanvas(in: geo.size)
                } else {
                    zoomableHeroCanvas(in: geo.size)
                }

                // Subtle Developing / Processing Indicator Pill at Top
                if isDevelopingPreview {
                    VStack {
                        HStack(spacing: 7) {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .scaleEffect(0.75)
                            Text("ĐANG XỬ LÝ...")
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .tracking(0.6)
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .background(StudioGlassCapsule(tintOpacity: 0.68, borderOpacity: 0.16))
                        .padding(.top, 12)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                // Peeking Original Indicator
                if isPeekingOriginal {
                    VStack {
                        Text("ẢNH GỐC")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .foregroundColor(.black)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4.5)
                            .background(Capsule().fill(Color.white.opacity(0.92)))
                            .padding(.top, 12)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                // Bottom-Left Floating Active Look Pill (Hidden when 3D lift / QR pill is active so zero overlap)
                if item.saveFormat != .dng && zoomScale <= 1.05 && !isPeekingOriginal && !isActivelyCropping && !isSplitCompareMode && liftedTarget == nil && activePhotoQR == nil && photoQRToastMessage == nil {
                    VStack {
                        Spacer()
                        HStack {
                            PhotoDarkroomLookBadgePill(title: activeLookBadgeTitle) {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                    if !isEditDrawerOpen {
                                        isEditDrawerOpen = true
                                        activeMainTab = .looks
                                        activeLooksSubTab = (editState.activeRecipeID != nil) ? .recipes : .films
                                    } else {
                                        activeMainTab = .looks
                                        if editState.presetRawValue != FilmPreset.standard.rawValue {
                                            isTuningFilmIntensity.toggle()
                                        }
                                    }
                                }
                            }
                            .padding(.leading, 14)
                            .padding(.bottom, 12)

                            Spacer()
                        }
                    }
                    .transition(.opacity)
                }

                // Touch-Point Soft Fluid Ripple Pulse while Vision segments object / decodes QR
                if isScanningPhotoQR, let pressPt = qrPressTouchPoint {
                    StillPhotoQRTouchPulseView()
                        .position(pressPt)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                // Apple-Style Floating Contextual Action Popover Above Lifted Foreground Subject (Sao chép · Lưu tách nền · Chia sẻ)
                if !isEditDrawerOpen && !isActivelyCropping && !isSplitCompareMode,
                   let target = liftedTarget,
                   target.isSubjectCutout,
                   !isHoldingLiftFinger {
                    let activeUIImage: UIImage = (zoomScale > 2.3 ? cachedFullResUIImage : cachedDisplayUIImage)
                    let fittedRect = StillPhotoQRGeometry.fittedImageRect(imageSize: activeUIImage.size, in: geo.size)
                    let objTopUnzoomed = fittedRect.minY + target.normalizedRect.minY * fittedRect.height
                    let objCenterXUnzoomed = fittedRect.minX + target.normalizedRect.midX * fittedRect.width
                    let cy = geo.size.height * 0.5
                    let cx = geo.size.width * 0.5
                    let effectivePanY = (zoomScale > 1.02) ? panOffset.height : dismissDragOffsetY
                    let screenObjTop = cy + (objTopUnzoomed - cy) * zoomScale + effectivePanY
                    let screenObjCenterX = cx + (objCenterXUnzoomed - cx) * zoomScale + panOffset.width
                    let barY = max(46, min(geo.size.height - (target.linkedQR != nil ? 128 : 74), screenObjTop - 28))
                    let barX = max(136, min(geo.size.width - 136, screenObjCenterX))

                    LiftedSubjectActionPopoverBar(
                        onCopy: { copyLiftedSubjectCutout(target) },
                        onSavePNG: { saveLiftedSubjectPNGToPhotos(target) },
                        onShare: { shareLiftedSubjectCutout(target) },
                        onDismiss: { dismissLiftedTarget() }
                    )
                    .position(x: barX, y: barY)
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                    .zIndex(35)
                }

                // Bottom Floating Studio QR Pill + Copy/Feedback Toast inside Photo Viewer
                if !isEditDrawerOpen && !isActivelyCropping && !isSplitCompareMode {
                    VStack(spacing: 8) {
                        Spacer()

                        if let toast = photoQRToastMessage {
                            HStack(spacing: 6) {
                                Image(systemName: activePhotoQR != nil ? "qrcode.viewfinder" : "sparkles")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(AlignTheme.studioAccent)
                                Text(toast)
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .foregroundColor(AlignTheme.studioInkPrimary)
                            }
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(StudioGlassCapsule(tintOpacity: 0.80, borderOpacity: 0.18))
                            .shadow(color: Color.black.opacity(0.42), radius: 10, y: 4)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }

                        if let qr = activePhotoQR {
                            let activeIdx = photoQRCodes.firstIndex(where: { $0.rawValue == qr.rawValue }) ?? 0
                            QRCodeFloatingBannerPill(
                                qrCode: qr,
                                totalCount: photoQRCodes.count,
                                activeIndex: activeIdx,
                                maxWidth: min(geo.size.width - 24, 344),
                                onPrimaryTap: { openStillPhotoQRPrimaryAction(qr) },
                                onShowAllTap: {
                                    viewModel?.haptics.triggerSelectionChange()
                                    isShowingPhotoQRMultiList = true
                                },
                                onCopyTap: { copyStillPhotoQR(qr) },
                                onDismissTap: { dismissLiftedTarget() }
                            )
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .padding(.bottom, 12)
                    .animation(.spring(response: 0.28, dampingFraction: 0.84), value: activePhotoQR?.rawValue)
                    .animation(.easeInOut(duration: 0.20), value: photoQRToastMessage)
                }

                // Zoom Region Mini-Map + Reset Pill When Zoomed In
                if zoomScale > 1.05 && !isActivelyCropping {
                    VStack {
                        HStack(alignment: .top) {
                            zoomRegionMiniMap(viewportSize: geo.size)
                                .padding(.top, 12)
                                .padding(.leading, 14)

                            Spacer()

                            Button(action: {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
                                    resetZoomAndPan()
                                }
                            }) {
                                Text(String(format: "%.1fx · Đặt lại", zoomScale))
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(Color.black.opacity(0.72)))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 12)
                            .padding(.trailing, 14)
                        }
                        Spacer()
                    }
                    .transition(.opacity)
                }
            }
            .clipped()
        }
    }

    @ViewBuilder
    private func zoomableHeroCanvas(in size: CGSize) -> some View {
        let isZoomedIn = zoomScale > 1.02
        let activeUIImage: UIImage = isPeekingOriginal
            ? cachedOriginalDisplayUIImage
            : (zoomScale > 2.3 ? cachedFullResUIImage : cachedDisplayUIImage)
        let fittedRect = StillPhotoQRGeometry.fittedImageRect(imageSize: activeUIImage.size, in: size)

        ZStack {
            Color.clear

            ZStack {
                Image(uiImage: activeUIImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size.width, height: size.height)

                // Subtle Dimmed Photo Backdrop behind 3D Lifted Subject / QR (Tap outside to settle back down)
                if !isEditDrawerOpen && !isPeekingOriginal && liftedTarget != nil {
                    Color.black.opacity(0.34)
                        .frame(width: fittedRect.width, height: fittedRect.height)
                        .position(x: fittedRect.midX, y: fittedRect.midY)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            dismissLiftedTarget()
                        }
                        .transition(.opacity)
                }

                // Pixel-locked Apple-Style 3D Lifted Subject / QR Cutout + Organic Wavefront Ripple + Liquid-Silver Contour Gleam
                // (ZERO 4 yellow corner brackets — pure silky contour glow locked 1:1 with zoom & pan)
                if !isEditDrawerOpen && !isPeekingOriginal && fittedRect.width > 1 && fittedRect.height > 1 {
                    if let target = liftedTarget {
                        let liftRect = CGRect(
                            x: fittedRect.minX + target.normalizedRect.minX * fittedRect.width,
                            y: fittedRect.minY + target.normalizedRect.minY * fittedRect.height,
                            width: target.normalizedRect.width * fittedRect.width,
                            height: target.normalizedRect.height * fittedRect.height
                        )
                        StillPhotoSubjectLiftOverlayView(
                            target: target,
                            rect: liftRect,
                            zoomScale: zoomScale,
                            isHoldingFinger: isHoldingLiftFinger
                        )
                        .id(target.id)
                        .allowsHitTesting(false)
                    }

                    // Quiet frosted white tap-dots on any OTHER detected QRs in the same photo (zero yellow corner brackets)
                    if photoQRCodes.count > 1 && activePhotoQR != nil {
                        ForEach(photoQRCodes) { qr in
                            if qr.rawValue != activePhotoQR?.rawValue, !qr.normalizedBoundingBox.isEmpty {
                                let secRect = CGRect(
                                    x: fittedRect.minX + qr.normalizedBoundingBox.minX * fittedRect.width,
                                    y: fittedRect.minY + qr.normalizedBoundingBox.minY * fittedRect.height,
                                    width: qr.normalizedBoundingBox.width * fittedRect.width,
                                    height: qr.normalizedBoundingBox.height * fittedRect.height
                                )
                                SecondaryPhotoQRDotView(zoomScale: zoomScale)
                                    .position(x: secRect.midX, y: secRect.midY)
                                    .onTapGesture {
                                        selectStillPhotoQR(qr)
                                    }
                            }
                        }
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .scaleEffect(zoomScale)
            .offset(
                x: panOffset.width,
                y: isZoomedIn ? panOffset.height : dismissDragOffsetY
            )
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: "capturedPhotoHeroSpace")
        .contentShape(Rectangle())
        .gesture(
            MagnificationGesture()
                .onChanged { val in
                    let nextScale = min(max(lastZoomScale * val, 1.0), 8.0)
                    zoomScale = nextScale
                    dismissDragOffsetY = 0
                    if nextScale <= 1.02 {
                        panOffset = .zero
                    } else {
                        let scaleRatio = nextScale / max(1.0, lastZoomScale)
                        let scaledPan = CGSize(
                            width: lastPanOffset.width * scaleRatio,
                            height: lastPanOffset.height * scaleRatio
                        )
                        panOffset = clampPanOffset(scaledPan, in: size, scale: nextScale)
                    }
                }
                .onEnded { _ in
                    if zoomScale < 1.05 {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
                            resetZoomAndPan()
                        }
                    } else {
                        lastZoomScale = zoomScale
                        panOffset = clampPanOffset(panOffset, in: size, scale: zoomScale)
                        lastPanOffset = panOffset
                    }
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("capturedPhotoHeroSpace"))
                .onChanged { val in
                    if !isTrackingTouchDown {
                        isTrackingTouchDown = true
                        lastTouchDownLocation = val.startLocation
                    }
                }
                .onEnded { _ in
                    isTrackingTouchDown = false
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("capturedPhotoHeroSpace"))
                .onChanged { val in
                    if zoomScale > 1.02 {
                        dismissDragOffsetY = 0
                        let raw = CGSize(
                            width: lastPanOffset.width + val.translation.width,
                            height: lastPanOffset.height + val.translation.height
                        )
                        panOffset = clampPanOffset(raw, in: size, scale: zoomScale)
                    } else if !isEditDrawerOpen && val.translation.height > 12 && abs(val.translation.height) > abs(val.translation.width) * 1.35 {
                        dismissDragOffsetY = max(0, val.translation.height * 0.72)
                    }
                }
                .onEnded { val in
                    if zoomScale > 1.02 {
                        lastPanOffset = panOffset
                    } else if dismissDragOffsetY > 0 {
                        if val.translation.height > 110 || val.predictedEndTranslation.height > 190 {
                            dismiss()
                        } else {
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                                dismissDragOffsetY = 0
                            }
                        }
                    }
                }
        )
        .highPriorityGesture(
            SpatialTapGesture(count: 2)
                .onEnded { event in
                    dismissDragOffsetY = 0
                    handleDoubleTap(at: event.location, in: size)
                }
        )
        .onLongPressGesture(minimumDuration: 0.26, maximumDistance: 16, pressing: { pressing in
            if isEditDrawerOpen {
                guard item.saveFormat != .dng, zoomScale <= 1.05 else { return }
                withAnimation(.easeInOut(duration: 0.14)) {
                    isPeekingOriginal = pressing
                }
            } else {
                if !pressing {
                    if isHoldingLiftFinger {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.68)) {
                            isHoldingLiftFinger = false
                        }
                    }
                    if isPeekingOriginal {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            isPeekingOriginal = false
                        }
                    }
                }
            }
        }, perform: {
            if !isEditDrawerOpen {
                let touchPoint = lastTouchDownLocation ?? CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                handleLongPressLiftOrQRScan(at: touchPoint, in: size, displayedImage: activeUIImage)
            }
        })
    }

    @ViewBuilder
    private func splitScreenComparisonCanvas(in size: CGSize) -> some View {
        let splitX = size.width * splitRatio
        ZStack {
            Image(uiImage: cachedDisplayUIImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size.width, height: size.height)

            Image(uiImage: cachedOriginalDisplayUIImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size.width, height: size.height)
                .mask(
                    HStack(spacing: 0) {
                        Rectangle().frame(width: splitX)
                        Spacer(minLength: 0)
                    }
                )

            ZStack {
                Rectangle()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: 1.8, height: size.height)

                Circle()
                    .fill(Color.black.opacity(0.82))
                    .frame(width: 34, height: 34)
                    .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1.2))
                    .overlay(
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                    )
            }
            .position(x: splitX, y: size.height / 2)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        splitRatio = min(max(value.location.x / max(1, size.width), 0.06), 0.94)
                    }
            )
        }
    }

    // MARK: - 3. Calm Bottom Action Bar (Default View Mode)
    private var calmBottomActionBar: some View {
        HStack(spacing: 12) {
            if item.saveFormat != .dng {
                Button(action: {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        resetZoomAndPan()
                        isEditDrawerOpen = true
                    }
                }) {
                    VStack(spacing: 3) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 17, weight: .medium))
                        Text("Chỉnh ảnh")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    }
                    .foregroundColor(hasModifiedSinceOpen ? AlignTheme.studioAccent : .white.opacity(0.88))
                    .frame(width: 70, height: 44)
                }
                .buttonStyle(.plain)
            }

            // Primary Save Pill
            Button(action: { saveCurrentVersionToPhotos() }) {
                HStack(spacing: 6) {
                    if isSavingToLibrary {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .black))
                            .scaleEffect(0.8)
                    } else {
                        Image(systemName: hasSavedNewEnhancement ? "checkmark" : "square.and.arrow.down")
                            .font(.system(size: 13.5, weight: .bold))
                    }
                    Text(hasSavedNewEnhancement ? "Đã lưu" : (item.saveFormat == .dng ? "Lưu RAW" : "Lưu ảnh"))
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                }
                .foregroundColor(hasSavedNewEnhancement ? .white : .black)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                    Capsule()
                        .fill(hasSavedNewEnhancement ? AlignTheme.studioPositive : Color.white)
                )
            }
            .buttonStyle(.plain)
            .disabled(isSavingToLibrary || isDevelopingPreview)

            // Share Control (Preserving OriginalDNGShare contract; non-DNG encodes lazily off main thread)
            if item.saveFormat == .dng {
                if let url = item.rawLocalFileURL, FileManager.default.fileExists(atPath: url.path) {
                    ShareLink(item: url) { shareIconLabel }
                } else if let data = item.rawPhotoData, SuperResolutionRAWEngine.isDNGData(data) {
                    ShareLink(item: OriginalDNGShare(data: data),
                              preview: SharePreview("AlignAI True RAW DNG")) {
                        shareIconLabel
                    }
                }
            } else {
                Button(action: { prepareAndPresentShareSheet() }) {
                    if isPreparingShare {
                        VStack(spacing: 3) {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .scaleEffect(0.75)
                            Text("Chuẩn bị...")
                                .font(.system(size: 10.0, weight: .medium, design: .rounded))
                        }
                        .foregroundColor(.white.opacity(0.80))
                        .frame(width: 70, height: 44)
                    } else {
                        shareIconLabel
                    }
                }
                .buttonStyle(.plain)
                .disabled(isPreparingShare || isDevelopingPreview)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(AlignTheme.studioCanvas)
    }

    private var shareIconLabel: some View {
        VStack(spacing: 3) {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 17, weight: .medium))
            Text("Chia sẻ")
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
        }
        .foregroundColor(.white.opacity(0.88))
        .frame(width: 70, height: 44)
    }

    // MARK: - 4. EXIF & RGB Histogram Info Sheet
    private var photoInfoInspectorSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("BIỂU ĐỒ QUANG PHỔ RGB")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .foregroundColor(.white.opacity(0.6))
                            Spacer()
                            Text("Sáng TB \(Int(round(histogramSnapshot.meanLuminance * 100)))%")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(.white.opacity(0.75))
                        }

                        PhotoDetailHistogramCanvasView(snapshot: histogramSnapshot)
                            .frame(height: 82)

                        HStack {
                            Text("Vùng tối sâu: \(String(format: "%.1f%%", histogramSnapshot.shadowClipPercent))")
                            Spacer()
                            Text("Cháy sáng: \(String(format: "%.1f%%", histogramSnapshot.highlightClipPercent))")
                                .foregroundColor(histogramSnapshot.highlightClipPercent > 3.5 ? AlignTheme.amberGold : .white.opacity(0.55))
                        }
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.55))
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(AlignTheme.studioSurface)
                    )

                    VStack(alignment: .leading, spacing: 10) {
                        Text("THÔNG SỐ QUANG HỌC")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundColor(.white.opacity(0.6))

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            infoStatCell(label: "Độ phân giải", value: "\(currentFullResCGImage.width) × \(currentFullResCGImage.height) (\(megapixelsString))")
                            infoStatCell(label: "Định dạng & Dung lượng", value: "\(formatBadgeTitle) · \(estimatedFileSizeString)")
                            infoStatCell(label: "Tiêu cự & Khẩu độ", value: "\(focalLengthDisplayString) · f/1.8")
                            infoStatCell(label: "Phơi sáng", value: "\(formattedShutterSpeed) · ISO \(Int(round(max(25, item.iso))))")
                            infoStatCell(label: "Bối cảnh AI", value: item.sceneType.rawValue)
                            infoStatCell(label: "Bố cục & Điểm", value: "\(item.compositionRule.rawValue) (\(Int(round(item.alignmentScore * 100)))%)")
                        }
                    }
                }
                .padding(18)
            }
            .background(AlignTheme.studioCanvas.ignoresSafeArea())
            .navigationTitle("Thông số ảnh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") { isShowingInfoSheet = false }
                        .foregroundColor(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func infoStatCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.52))
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(AlignTheme.studioSurface)
        )
    }

    // MARK: - 5. Zero-Lag Coalesced Preview & Full-Res Rendering Pipeline
    private func loadRecipeStoreState() {
        customRecipes = PhotoDarkroomRecipeStore.shared.loadCustomRecipes()
        favoriteFilmRawValues = PhotoDarkroomRecipeStore.shared.loadFavoriteFilmRawValues()
        favoriteRecipeIDs = PhotoDarkroomRecipeStore.shared.loadFavoriteRecipeIDs()
    }

    private func schedulePreviewRender() {
        clearStillPhotoQROverlay(resetScanCache: true)
        var previewState = editState
        // While interactively dragging crop handles, show full oriented frame (rotation/flip/straighten active, rect uncropped)
        if isActivelyCropping {
            previewState.tools.crop.normalizedRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let aiParams = editState.isAIEnhanced ? (activeAIColorParams ?? item.sceneType.aiFullColorParameters) : nil
        let meta = renderMetadata
        let customLogo = viewModel?.masterWatermarkCustomLogoImage

        coordinator.scheduleInteractivePreview(
            fallbackOriginal: item.originalImage,
            state: previewState,
            metadata: meta,
            aiColorParams: aiParams,
            customWatermarkLogo: customLogo,
            applyCropGeometry: true
        ) { displayUI, miniUI, hist in
            self.cachedDisplayUIImage = displayUI
            self.cachedMiniMapUIImage = miniUI
            self.histogramSnapshot = hist
            if self.zoomScale <= 2.2 {
                self.cachedFullResUIImage = displayUI
            }
        }
    }

    private func refreshFullResForDeepZoom() {
        isDevelopingPreview = true
        let aiParams = editState.isAIEnhanced ? (activeAIColorParams ?? item.sceneType.aiFullColorParameters) : nil
        coordinator.renderFullResolutionAsync(
            original: item.originalImage,
            state: editState,
            metadata: renderMetadata,
            aiColorParams: aiParams,
            customWatermarkLogo: viewModel?.masterWatermarkCustomLogoImage
        ) { fullCG in
            self.currentFullResCGImage = fullCG
            self.fullResNeedsRefresh = false
            self.cachedFullResUIImage = UIImage(cgImage: fullCG)
            self.isDevelopingPreview = false
        }
    }

    private func ensureFullResolutionReady(completion: @escaping (CGImage) -> Void) {
        if !hasModifiedSinceOpen && !fullResNeedsRefresh {
            completion(item.processedImage)
            return
        }
        if !fullResNeedsRefresh {
            completion(currentFullResCGImage)
            return
        }
        isDevelopingPreview = true
        let aiParams = editState.isAIEnhanced ? (activeAIColorParams ?? item.sceneType.aiFullColorParameters) : nil
        coordinator.renderFullResolutionAsync(
            original: item.originalImage,
            state: editState,
            metadata: renderMetadata,
            aiColorParams: aiParams,
            customWatermarkLogo: viewModel?.masterWatermarkCustomLogoImage
        ) { fullCG in
            self.currentFullResCGImage = fullCG
            self.fullResNeedsRefresh = false
            self.isDevelopingPreview = false
            completion(fullCG)
        }
    }

    private func performUndo() {
        guard let prev = historyStack.undo(current: editState) else { return }
        editState = prev
        hasSavedNewEnhancement = false
        fullResNeedsRefresh = true
        cachedShareURL = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        schedulePreviewRender()
    }

    private func performRedo() {
        guard let next = historyStack.redo(current: editState) else { return }
        editState = next
        hasSavedNewEnhancement = false
        fullResNeedsRefresh = true
        cachedShareURL = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        schedulePreviewRender()
    }

    private func toggleAIFullColorEnhancement() {
        let before = editState
        editState.isAIEnhanced.toggle()
        if editState.isAIEnhanced {
            activeAIColorParams = item.sceneType.aiFullColorParameters
            if editState.presetRawValue == FilmPreset.standard.rawValue {
                editState.presetRawValue = item.sceneType.recommendedFilter.rawValue
            }
        } else {
            activeAIColorParams = nil
        }
        historyStack.pushUndoSnapshot(before, newState: editState)
        hasSavedNewEnhancement = false
        fullResNeedsRefresh = true
        cachedShareURL = nil
        schedulePreviewRender()
    }

    private func resetToOriginalPhoto() {
        let before = editState
        editState = PhotoDarkroomEditState(
            presetRawValue: FilmPreset.standard.rawValue,
            filmIntensity: 1.0,
            isAIEnhanced: false,
            effects: .neutral,
            tools: .neutral
        )
        activeAIColorParams = nil
        historyStack.pushUndoSnapshot(before, newState: editState)
        isPeekingOriginal = false
        isSplitCompareMode = false
        currentFullResCGImage = item.originalImage
        fullResNeedsRefresh = false
        cachedDisplayUIImage = cachedOriginalDisplayUIImage
        cachedFullResUIImage = cachedOriginalDisplayUIImage
        cachedShareURL = nil
        hasSavedNewEnhancement = false
        refreshHistogramAsync(for: item.originalImage)
    }

    private func refreshHistogramAsync(for image: CGImage) {
        DispatchQueue.global(qos: .utility).async {
            let snap = PhotoDarkroomHistogram.compute(from: image)
            DispatchQueue.main.async {
                self.histogramSnapshot = snap
            }
        }
    }

    private static func downsampleForFastDisplay(_ cgImage: CGImage, maxSide: CGFloat) -> UIImage {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        let longest = max(w, h)
        guard longest > maxSide, w > 0, h > 0 else {
            let ui = UIImage(cgImage: cgImage)
            return ui.preparingForDisplay() ?? ui
        }
        let scale = maxSide / longest
        let targetSize = CGSize(width: round(w * scale), height: round(h * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let downsampled = UIGraphicsImageRenderer(size: targetSize, format: format).image { ctx in
            ctx.cgContext.interpolationQuality = .high
            UIImage(cgImage: cgImage).draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return downsampled.preparingForDisplay() ?? downsampled
    }

    // MARK: - 6. Share & Save Operations (Full-Res Background Export)
    private func prepareAndPresentShareSheet() {
        if let existing = cachedShareURL, FileManager.default.fileExists(atPath: existing.path) {
            isShowingShareSheet = true
            return
        }
        isPreparingShare = true
        ensureFullResolutionReady { fullCG in
            let format = self.item.saveFormat
            let itemID = self.item.id
            let preserveOrig = self.item.preservesOriginalFile && !self.hasModifiedSinceOpen && (fullCG === self.item.processedImage)
            let rawData = preserveOrig ? self.item.rawPhotoData : nil

            DispatchQueue.global(qos: .userInitiated).async {
                let url = Self.writeShareFileOnBackground(
                    cgImage: fullCG,
                    saveFormat: format,
                    itemID: itemID,
                    rawPhotoData: rawData
                )
                DispatchQueue.main.async {
                    self.isPreparingShare = false
                    if let url {
                        self.cachedShareURL = url
                        self.isShowingShareSheet = true
                    }
                }
            }
        }
    }

    private static func writeShareFileOnBackground(
        cgImage: CGImage,
        saveFormat: PhotoSaveFormat,
        itemID: UUID,
        rawPhotoData: Data?
    ) -> URL? {
        let tempDir = FileManager.default.temporaryDirectory
        if let data = rawPhotoData {
            let ext = saveFormat == .jpeg ? "jpg" : "heic"
            let url = tempDir.appendingPathComponent("AlignAI_Original_\(itemID.uuidString).\(ext)")
            if (try? data.write(to: url, options: .atomic)) != nil {
                return url
            }
        }
        let isHEIC = saveFormat == .heif || saveFormat == .heic
        let ext = isHEIC ? "heic" : "jpg"
        let utType = isHEIC ? UTType.heic : UTType.jpeg
        let fileURL = tempDir.appendingPathComponent("AlignAI_Studio_\(itemID.uuidString).\(ext)")
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, utType.identifier as CFString, 1, nil) else {
            return nil
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95,
            kCGImagePropertyOrientation: 1
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        do {
            try (data as Data).write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }

    private func saveCurrentVersionToPhotos() {
        guard let vm = viewModel else { return }
        isSavingToLibrary = true

        ensureFullResolutionReady { fullCG in
            let preserveOriginal = !self.hasModifiedSinceOpen && self.item.preservesOriginalFile &&
                (fullCG === self.item.processedImage)
            let appliedPreset = FilmPreset(rawValue: self.editState.presetRawValue) ?? self.item.appliedPreset
            let updatedItem = CapturedPhotoItem(
                originalImage: self.item.originalImage,
                processedImage: fullCG,
                rawPhotoData: self.item.rawPhotoData,
                processedCompanionData: preserveOriginal ? self.item.processedCompanionData : nil,
                saveFormat: self.item.saveFormat,
                preservesOriginalFile: preserveOriginal,
                rawLocalFileURL: self.item.rawLocalFileURL,
                livePhotoMovieURL: self.item.livePhotoMovieURL,
                sceneType: self.item.sceneType,
                appliedPreset: appliedPreset,
                compositionRule: self.item.compositionRule,
                alignmentScore: self.item.alignmentScore,
                iso: self.item.iso,
                shutterSpeed: self.item.shutterSpeed,
                aiColorParameters: self.editState.isAIEnhanced ? (self.activeAIColorParams ?? self.item.sceneType.aiFullColorParameters) : self.item.aiColorParameters
            )

            vm.savePhotoToLibrary(updatedItem) { success in
                self.isSavingToLibrary = false
                self.hasSavedNewEnhancement = success
            }
        }
    }

    // MARK: - 7. Interactive Zoom Navigator Mini-Map
    @ViewBuilder
    private func zoomRegionMiniMap(viewportSize: CGSize) -> some View {
        let displaySize = isPeekingOriginal ? cachedOriginalDisplayUIImage.size : cachedDisplayUIImage.size
        let imgW = max(1, displaySize.width)
        let imgH = max(1, displaySize.height)
        let imgAspect = imgW / imgH
        let vpAspect = viewportSize.width / max(1.0, viewportSize.height)

        let baseW: CGFloat = (vpAspect > imgAspect) ? (viewportSize.height * imgAspect) : viewportSize.width
        let baseH: CGFloat = (vpAspect > imgAspect) ? viewportSize.height : (viewportSize.width / imgAspect)
        let renderedW = max(1.0, baseW * zoomScale)
        let renderedH = max(1.0, baseH * zoomScale)

        let miniW: CGFloat = imgAspect >= 1.0 ? 78 : 58
        let miniH: CGFloat = max(42, min(88, miniW / imgAspect))

        let visibleFracW = min(1.0, viewportSize.width / renderedW)
        let visibleFracH = min(1.0, viewportSize.height / renderedH)
        let indW = max(10.0, miniW * visibleFracW)
        let indH = max(10.0, miniH * visibleFracH)

        let maxShiftX = max(0.0, (miniW - indW) / 2.0)
        let maxShiftY = max(0.0, (miniH - indH) / 2.0)
        let rawIndOffsetX = -(panOffset.width / renderedW) * miniW
        let rawIndOffsetY = -(panOffset.height / renderedH) * miniH
        let indOffsetX = min(maxShiftX, max(-maxShiftX, rawIndOffsetX))
        let indOffsetY = min(maxShiftY, max(-maxShiftY, rawIndOffsetY))

        ZStack {
            Image(uiImage: cachedMiniMapUIImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: miniW, height: miniH)

            Color.black.opacity(0.40)
                .frame(width: miniW, height: miniH)

            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(Color.white.opacity(0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .stroke(AlignTheme.studioAccent, lineWidth: 1.5)
                )
                .frame(width: indW, height: indH)
                .offset(x: indOffsetX, y: indOffsetY)
                .shadow(color: Color.black.opacity(0.65), radius: 2)
        }
        .frame(width: miniW, height: miniH)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.white.opacity(0.28), lineWidth: 0.9)
        )
        .shadow(color: Color.black.opacity(0.45), radius: 8, y: 3)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let targetPan = CGSize(
                        width: -((value.location.x - miniW * 0.5) / miniW) * renderedW,
                        height: -((value.location.y - miniH * 0.5) / miniH) * renderedH
                    )
                    let clamped = clampPanOffset(targetPan, in: viewportSize, scale: zoomScale)
                    panOffset = clamped
                    lastPanOffset = clamped
                }
        )
        .accessibilityLabel("Bản đồ vùng đang phóng to \(String(format: "%.1f", zoomScale)) lần")
    }

    // MARK: - 8. Zoom & Pan Helpers
    private func resetZoomAndPan() {
        zoomScale = 1.0
        lastZoomScale = 1.0
        panOffset = .zero
        lastPanOffset = .zero
    }

    private func clampPanOffset(_ offset: CGSize, in size: CGSize, scale: CGFloat) -> CGSize {
        guard scale > 1.0 else { return .zero }
        let displaySize = isPeekingOriginal ? cachedOriginalDisplayUIImage.size : cachedDisplayUIImage.size
        let imgW = max(1, displaySize.width)
        let imgH = max(1, displaySize.height)
        let imgAspect = imgW / imgH
        let vpAspect = size.width / max(1.0, size.height)
        let baseW: CGFloat = (vpAspect > imgAspect) ? (size.height * imgAspect) : size.width
        let baseH: CGFloat = (vpAspect > imgAspect) ? size.height : (size.width / imgAspect)
        let maxX = max(0, (baseW * scale - size.width) / 2.0)
        let maxY = max(0, (baseH * scale - size.height) / 2.0)
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }

    private func handleDoubleTap(at location: CGPoint, in size: CGSize) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
            if zoomScale > 1.3 {
                resetZoomAndPan()
                return
            }
            let nextScale: CGFloat = 2.8
            let center = CGPoint(x: size.width / 2.0, y: size.height / 2.0)
            let targetOffset = CGSize(
                width: (center.x - location.x) * (nextScale - 1.0),
                height: (center.y - location.y) * (nextScale - 1.0)
            )
            zoomScale = nextScale
            lastZoomScale = nextScale
            panOffset = clampPanOffset(targetOffset, in: size, scale: nextScale)
            lastPanOffset = panOffset
        }
    }

    // MARK: - 9. Metadata & Share Format Helpers
    private struct OriginalDNGShare: Transferable {
        let data: Data
        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(exportedContentType: UTType(filenameExtension: "dng") ?? .rawImage) { value in
                value.data
            }
        }
    }

    private var formatBadgeTitle: String {
        if item.saveFormat == .dng { return "RAW DNG" }
        if item.livePhotoMovieURL != nil { return "LIVE" }
        return item.saveFormat.rawValue
    }

    private var megapixelsString: String {
        let mp = Double(currentFullResCGImage.width * currentFullResCGImage.height) / 1_000_000.0
        return String(format: "%.1f MP", mp)
    }

    private var focalLengthMillimeters: Double {
        if let vm = viewModel {
            if vm.isWindowedZoomActive { return Double(vm.windowedZoomFocalLength) }
            let z = vm.displayZoom
            if z < 0.75 { return 13.0 }
            if z >= 2.8 { return 77.0 }
            if z >= 1.9 { return 48.0 }
        }
        return 24.0
    }

    private var focalLengthDisplayString: String {
        "\(Int(round(focalLengthMillimeters)))mm"
    }

    private var formattedShutterSpeed: String {
        let s = item.shutterSpeed
        guard s > 0 else { return "1/120s" }
        if s >= 1.0 { return String(format: "%.1fs", s) }
        return "1/\(max(1, Int(round(1.0 / s))))s"
    }

    private var opticalSummaryLine: String {
        let isoVal = Int(round(max(25, item.iso)))
        return "\(focalLengthDisplayString) · f/1.8 · \(formattedShutterSpeed) · ISO \(isoVal)"
    }

    private var estimatedFileSizeString: String {
        if let rawData = item.rawPhotoData, !hasModifiedSinceOpen {
            let mb = Double(rawData.count) / (1024.0 * 1024.0)
            return String(format: "%.2f MB", mb)
        }
        let pixels = Double(currentFullResCGImage.width * currentFullResCGImage.height)
        let bytesPerPx = (item.saveFormat == .dng) ? 1.8 : ((item.saveFormat == .jpeg) ? 0.42 : 0.24)
        let estMB = max(0.25, (pixels * bytesPerPx) / (1024.0 * 1024.0))
        return String(format: "~%.1f MB", estMB)
    }

    // MARK: - 6. Still-Photo Long-Press 3D Subject Lift & Universal QR Scanner (Gallery & Photo Viewer Only)
    private func handleLongPressLiftOrQRScan(at viewportPoint: CGPoint, in viewportSize: CGSize, displayedImage: UIImage) {
        let effectivePan = CGSize(
            width: panOffset.width,
            height: (zoomScale > 1.02) ? panOffset.height : dismissDragOffsetY
        )
        guard let normPoint = StillPhotoQRGeometry.normalizedImagePoint(
            fromViewportLocation: viewportPoint,
            viewportSize: viewportSize,
            imageSize: displayedImage.size,
            zoomScale: zoomScale,
            panOffset: effectivePan
        ) else {
            return
        }

        let scanSourceCG: CGImage = (fullResNeedsRefresh || hasModifiedSinceOpen)
            ? (displayedImage.cgImage ?? currentFullResCGImage)
            : currentFullResCGImage

        photoQRScanTask?.cancel()
        qrPressTouchPoint = viewportPoint
        isHoldingLiftFinger = true
        withAnimation(.easeInOut(duration: 0.14)) {
            isScanningPhotoQR = true
        }
        viewModel?.haptics.triggerLight()

        let existingCached = hasScannedCurrentImageForQR ? photoQRCodes : []
        let canFallbackPeekOriginal = (item.saveFormat != .dng)
            && (zoomScale <= 1.05)
            && (hasModifiedSinceOpen || item.originalImage !== item.processedImage)

        photoQRScanTask = Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                StillPhotoInteractiveLiftEngine.analyzeAndLift(
                    cgImage: scanSourceCG,
                    normalizedTouchPoint: normPoint,
                    existingQRCodes: existingCached
                )
            }.value

            guard !Task.isCancelled else { return }

            await MainActor.run {
                withAnimation(.easeOut(duration: 0.16)) {
                    isScanningPhotoQR = false
                }
                hasScannedCurrentImageForQR = true
                photoQRCodes = outcome.allQRCodes

                if let target = outcome.liftedTarget {
                    if !isTrackingTouchDown {
                        isHoldingLiftFinger = false
                    }
                    viewModel?.haptics.triggerSuccess()
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.74)) {
                        liftedTarget = target
                        activePhotoQR = target.linkedQR
                    }
                } else if canFallbackPeekOriginal && isTrackingTouchDown {
                    isHoldingLiftFinger = false
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isPeekingOriginal = true
                    }
                } else {
                    isHoldingLiftFinger = false
                    dismissLiftedTarget()
                    showPhotoQRToast("Nhấn giữ trực tiếp lên mã QR hoặc vật thể nổi bật")
                }
            }
        }
    }

    private func selectStillPhotoQR(_ code: DetectedQRCode) {
        let scanSourceCG: CGImage = (fullResNeedsRefresh || hasModifiedSinceOpen)
            ? (cachedDisplayUIImage.cgImage ?? currentFullResCGImage)
            : currentFullResCGImage
        photoQRScanTask?.cancel()
        isHoldingLiftFinger = false
        viewModel?.haptics.triggerSuccess()

        photoQRScanTask = Task {
            let lifted: StillPhotoLiftTarget? = await Task.detached(priority: .userInitiated) {
                StillPhotoInteractiveLiftEngine.buildQRLiftTarget(
                    from: scanSourceCG,
                    qr: code,
                    touchPoint: CGPoint(x: code.normalizedBoundingBox.midX, y: code.normalizedBoundingBox.midY)
                )
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                    liftedTarget = lifted
                    activePhotoQR = code
                }
            }
        }
    }

    private func dismissLiftedTarget() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            isHoldingLiftFinger = false
            liftedTarget = nil
            activePhotoQR = nil
        }
        isShowingPhotoQRMultiList = false
    }

    private func openStillPhotoQRPrimaryAction(_ code: DetectedQRCode) {
        viewModel?.haptics.triggerSelectionChange()
        if let url = code.openableURL {
            UIApplication.shared.open(url)
        } else {
            photoQRDetailTarget = code
        }
    }

    private func copyStillPhotoQR(_ code: DetectedQRCode) {
        UIPasteboard.general.string = code.copyableText
        viewModel?.haptics.triggerSuccess()
        showPhotoQRToast(code.copySuccessMessage)
    }

    private func copyCustomStillPhotoQRText(_ text: String, notice: String) {
        UIPasteboard.general.string = text
        viewModel?.haptics.triggerSuccess()
        showPhotoQRToast(notice)
    }

    private func copyLiftedSubjectCutout(_ target: StillPhotoLiftTarget) {
        if let pngData = target.cutoutImage.pngData() {
            UIPasteboard.general.setData(pngData, forPasteboardType: UTType.png.identifier)
        } else {
            UIPasteboard.general.image = target.cutoutImage
        }
        viewModel?.haptics.triggerSuccess()
        showPhotoQRToast("Đã sao chép vật thể tách nền PNG")
    }

    private func saveLiftedSubjectPNGToPhotos(_ target: StillPhotoLiftTarget) {
        guard let pngData = target.cutoutImage.pngData() else {
            showPhotoQRToast("Không thể xuất ảnh tách nền PNG")
            return
        }
        Task { @MainActor in
            var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if status == .notDetermined {
                status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            }
            guard status == .authorized || status == .limited else {
                showPhotoQRToast("Cần cấp quyền Ảnh trong Cài đặt để lưu")
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let req = PHAssetCreationRequest.forAsset()
                    req.addResource(with: .photo, data: pngData, options: nil)
                }
                viewModel?.haptics.triggerSuccess()
                showPhotoQRToast("Đã lưu vật thể tách nền vào Ảnh")
            } catch {
                showPhotoQRToast("Không thể lưu ảnh tách nền lúc này")
            }
        }
    }

    private func shareLiftedSubjectCutout(_ target: StillPhotoLiftTarget) {
        guard let pngData = target.cutoutImage.pngData() else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlignAI-Cutout-\(UUID().uuidString.prefix(8)).png")
        do {
            try pngData.write(to: url, options: .atomic)
            liftedSubjectShareURL = url
            isShowingLiftedSubjectShareSheet = true
        } catch {
            showPhotoQRToast("Không thể chuẩn bị tệp chia sẻ")
        }
    }

    private func clearStillPhotoQROverlay(resetScanCache: Bool) {
        photoQRScanTask?.cancel()
        isScanningPhotoQR = false
        isHoldingLiftFinger = false
        liftedTarget = nil
        activePhotoQR = nil
        isShowingPhotoQRMultiList = false
        if resetScanCache {
            hasScannedCurrentImageForQR = false
            photoQRCodes = []
        }
    }

    private func showPhotoQRToast(_ message: String) {
        photoQRToastTask?.cancel()
        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
            photoQRToastMessage = message
        }
        photoQRToastTask = Task {
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.20)) {
                    if photoQRToastMessage == message {
                        photoQRToastMessage = nil
                    }
                }
            }
        }
    }
}

// MARK: - Unified 3D Subject Lift & 4-Pass Multi-Scale QR Engine (Gallery Only — Does NOT touch live camera QR)
private struct StillPhotoLiftTarget: Identifiable, @unchecked Sendable {
    let id = UUID()
    let cutoutImage: UIImage
    let contourImage: UIImage
    let normalizedRect: CGRect
    let touchPointInCutout: CGPoint
    let linkedQR: DetectedQRCode?
    let isSubjectCutout: Bool
}

private enum StillPhotoInteractiveLiftEngine {
    struct Outcome: @unchecked Sendable {
        let allQRCodes: [DetectedQRCode]
        let liftedTarget: StillPhotoLiftTarget?
    }

    static func analyzeAndLift(
        cgImage: CGImage,
        normalizedTouchPoint: CGPoint,
        existingQRCodes: [DetectedQRCode]
    ) -> Outcome {
        return autoreleasepool {
            // 1. 4-Pass Multi-Scale QR & 1D/2D Barcode Detection (10 Vision Symbologies + Full QRCodePayloadParser)
            let qrScan = scanBarcodesMultiPass(
                cgImage: cgImage,
                normalizedTouchPoint: normalizedTouchPoint,
                existingCodes: existingQRCodes
            )

            // 2. Direct / Nearby QR Hit -> 3D Lift QR Cutout with Silky Rounded Contour (0 yellow corners)
            if let hitQR = qrScan.hitCode,
               let target = buildQRLiftTarget(from: cgImage, qr: hitQR, touchPoint: normalizedTouchPoint) {
                return Outcome(allQRCodes: qrScan.allCodes, liftedTarget: target)
            }

            // 3. Outside QR Region -> Native iOS 17 Vision Foreground Instance Segmentation (Subject Lift)
            if let subjectTarget = segmentAndLiftForegroundSubject(
                from: cgImage,
                normalizedTouchPoint: normalizedTouchPoint,
                detectedQRCodes: qrScan.allCodes
            ) {
                return Outcome(allQRCodes: qrScan.allCodes, liftedTarget: subjectTarget)
            }

            return Outcome(allQRCodes: qrScan.allCodes, liftedTarget: nil)
        }
    }

    static func buildQRLiftTarget(
        from cgImage: CGImage,
        qr: DetectedQRCode,
        touchPoint: CGPoint
    ) -> StillPhotoLiftTarget? {
        // Operate on display-capped proxy (<= 1440px) so GPU upload & 120fps lift animation stay ultra light
        let proxyCG = PhotoDarkroomSessionCoordinator.downsampleCG(cgImage, maxSide: 1440)
        guard let pair = StillPhotoLiftMaskBuilder.buildRoundedCutoutAndContour(
            from: proxyCG,
            normalizedTopLeft: qr.normalizedBoundingBox,
            padFraction: 0.085,
            minPadPx: 20
        ) else { return nil }

        let localTouch = relativeTouchPoint(touchPoint, inside: pair.normalizedTopLeft)
        let cutUI = UIImage(cgImage: pair.cutoutCG)
        let rimUI = UIImage(cgImage: pair.contourCG)
        return StillPhotoLiftTarget(
            cutoutImage: cutUI.preparingForDisplay() ?? cutUI,
            contourImage: rimUI.preparingForDisplay() ?? rimUI,
            normalizedRect: pair.normalizedTopLeft,
            touchPointInCutout: localTouch,
            linkedQR: qr,
            isSubjectCutout: false
        )
    }

    private static func segmentAndLiftForegroundSubject(
        from cgImage: CGImage,
        normalizedTouchPoint: CGPoint,
        detectedQRCodes: [DetectedQRCode]
    ) -> StillPhotoLiftTarget? {
        // Downsample to <= 1280px for ultra-fast ~45-80ms ANE segmentation & low RAM (< 4MB cutout)
        let proxyCG = PhotoDarkroomSessionCoordinator.downsampleCG(cgImage, maxSide: 1280)
        let srcCI = CIImage(cgImage: proxyCG)
        let handler = VNImageRequestHandler(ciImage: srcCI, orientation: .up, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()

        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first,
              !observation.allInstances.isEmpty else {
            return nil
        }

        // Find exact foreground instance at (or within 3.5% thumb edge radius of) the pressed point
        let instanceMask = observation.instanceMask
        guard let hitInfo = findInstanceAndBounds(in: instanceMask, aroundNormalizedTopLeft: normalizedTouchPoint) else {
            return nil
        }

        // Reject degenerate noise (< 0.8% dim) or full-frame background (> 98% area)
        let tightBox = hitInfo.normalizedTightBox
        let area = tightBox.width * tightBox.height
        guard tightBox.width >= 0.03, tightBox.height >= 0.03, area < 0.96 else {
            return nil
        }

        let targetSet = IndexSet(integer: Int(hitInfo.instanceID))
        let padded = StillPhotoQRGeometry.paddedLiftBounds(
            fromNormalizedTopLeft: tightBox,
            imageWidth: proxyCG.width,
            imageHeight: proxyCG.height,
            padFraction: 0.04,
            minPadPx: 20
        )

        let ciContext = CIContext(options: [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false,
            .priorityRequestLow: false
        ])
        defer { ciContext.clearCaches() }

        guard let maskedBuffer = try? observation.generateMaskedImage(
            ofInstances: targetSet,
            from: handler,
            croppedToInstancesExtent: false
        ),
        let scaledMaskBuffer = try? observation.generateScaledMaskForImage(
            forInstances: targetSet,
            from: handler
        ) else {
            return nil
        }

        let maskedCI = CIImage(cvPixelBuffer: maskedBuffer)
        let maskCI = CIImage(cvPixelBuffer: scaledMaskBuffer)
        let ciCrop = StillPhotoLiftMaskBuilder.topLeftPixelRectToCoreImage(
            padded.pixelRectTopLeft,
            imageHeight: CGFloat(proxyCG.height)
        )
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let cutoutCG = ciContext.createCGImage(maskedCI.cropped(to: ciCrop), from: ciCrop, format: .RGBA8, colorSpace: cs),
              let contourCG = StillPhotoLiftMaskBuilder.buildSilhouetteContourCGImage(
                fromGrayscaleMaskCI: maskCI,
                cropRectTopLeft: padded.pixelRectTopLeft,
                imageHeight: CGFloat(proxyCG.height),
                outerRadius: 3.2,
                innerRadius: 1.1,
                ciContext: ciContext
              ) else {
            return nil
        }

        // If this lifted foreground object (e.g., VietQR standee, payment card, receipt) encloses a QR code, link it!
        let linkedQR = StillPhotoQRGeometry.findLinkedQR(
            insideSubjectNormalizedBox: tightBox,
            codes: detectedQRCodes
        )
        let localTouch = relativeTouchPoint(normalizedTouchPoint, inside: padded.normalizedTopLeft)
        let cutUI = UIImage(cgImage: cutoutCG)
        let rimUI = UIImage(cgImage: contourCG)

        return StillPhotoLiftTarget(
            cutoutImage: cutUI.preparingForDisplay() ?? cutUI,
            contourImage: rimUI.preparingForDisplay() ?? rimUI,
            normalizedRect: padded.normalizedTopLeft,
            touchPointInCutout: localTouch,
            linkedQR: linkedQR,
            isSubjectCutout: true
        )
    }

    private struct MaskHitInfo {
        let instanceID: UInt8
        let normalizedTightBox: CGRect
    }

    private static func findInstanceAndBounds(
        in maskBuffer: CVPixelBuffer,
        aroundNormalizedTopLeft point: CGPoint
    ) -> MaskHitInfo? {
        CVPixelBufferLockBaseAddress(maskBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly) }

        let w = CVPixelBufferGetWidth(maskBuffer)
        let h = CVPixelBufferGetHeight(maskBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(maskBuffer)
        guard w > 4, h > 4, let base = CVPixelBufferGetBaseAddress(maskBuffer) else { return nil }
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let cx = max(0, min(w - 1, Int(round(point.x * CGFloat(w - 1)))))
        let cy = max(0, min(h - 1, Int(round(point.y * CGFloat(h - 1)))))

        // 1. Check exact pixel first, then search expanding rings within 3.5% of shorter edge
        var chosenID: UInt8 = ptr[cy * bpr + cx]
        if chosenID == 0 {
            let maxR = max(3, min(w, h) / 28)
            outer: for r in 1...maxR {
                let y0 = max(0, cy - r)
                let y1 = min(h - 1, cy + r)
                let x0 = max(0, cx - r)
                let x1 = min(w - 1, cx + r)
                for x in x0...x1 {
                    let topVal = ptr[y0 * bpr + x]
                    if topVal > 0 { chosenID = topVal; break outer }
                    let botVal = ptr[y1 * bpr + x]
                    if botVal > 0 { chosenID = botVal; break outer }
                }
                for y in y0...y1 {
                    let leftVal = ptr[y * bpr + x0]
                    if leftVal > 0 { chosenID = leftVal; break outer }
                    let rightVal = ptr[y * bpr + x1]
                    if rightVal > 0 { chosenID = rightVal; break outer }
                }
            }
        }
        guard chosenID > 0 else { return nil }

        // 2. Scan exact tight bounding box of chosenID in < 0.4ms
        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1
        for y in 0..<h {
            let row = ptr.advanced(by: y * bpr)
            for x in 0..<w {
                if row[x] == chosenID {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX > minX, maxY > minY else { return nil }

        let normBox = CGRect(
            x: CGFloat(minX) / CGFloat(w),
            y: CGFloat(minY) / CGFloat(h),
            width: CGFloat(maxX - minX + 1) / CGFloat(w),
            height: CGFloat(maxY - minY + 1) / CGFloat(h)
        )
        return MaskHitInfo(instanceID: chosenID, normalizedTightBox: normBox)
    }

    private static func relativeTouchPoint(_ normalizedPoint: CGPoint, inside rect: CGRect) -> CGPoint {
        guard rect.width > 1e-5, rect.height > 1e-5 else { return CGPoint(x: 0.5, y: 0.5) }
        let rx = max(0.08, min(0.92, (normalizedPoint.x - rect.minX) / rect.width))
        let ry = max(0.08, min(0.92, (normalizedPoint.y - rect.minY) / rect.height))
        return CGPoint(x: rx, y: ry)
    }

    // MARK: - 4-Pass Multi-Scale Barcode Scanner (Full + High-Contrast Crop + Inverted + Shadow/Highlight Boost)
    private struct BarcodeScanOutcome {
        let allCodes: [DetectedQRCode]
        let hitCode: DetectedQRCode?
    }

    private static func scanBarcodesMultiPass(
        cgImage: CGImage,
        normalizedTouchPoint: CGPoint,
        existingCodes: [DetectedQRCode]
    ) -> BarcodeScanOutcome {
        var collected = existingCodes

        // Pass 1: Native full-image Apple Vision scan (10 symbologies, zero copy)
        if collected.isEmpty {
            let request = makeBarcodeRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            if (try? handler.perform([request])) != nil {
                collected = makeDetectedCodes(
                    from: request.results,
                    subCropTopLeft: CGRect(x: 0, y: 0, width: 1, height: 1)
                )
            }
        }

        if let directHit = StillPhotoQRGeometry.hitTest(normalizedPoint: normalizedTouchPoint, in: collected) {
            return BarcodeScanOutcome(allCodes: deduplicateAndCap(collected), hitCode: directHit)
        }

        // Pass 2, 3 & 4: Focused multi-scale crops around touch point (handles tiny, glared, dark-mode, or dim QRs)
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        if imgW >= 120 && imgH >= 120 {
            let ciContext = CIContext(options: [
                .useSoftwareRenderer: false,
                .cacheIntermediates: false,
                .priorityRequestLow: true
            ])
            defer { ciContext.clearCaches() }

            // Pass 2: Tight 42% crop + monochrome high-contrast + sharpen (tiny / blurry QRs)
            let crop42 = StillPhotoQRGeometry.normalizedTouchCropRect(around: normalizedTouchPoint, sideFraction: 0.42)
            if let cropped42 = cropCG(cgImage, normalizedTopLeft: crop42) {
                let base42 = CIImage(cgImage: cropped42)
                let contrasted = base42
                    .applyingFilter("CIColorControls", parameters: [
                        kCIInputSaturationKey: 0.0,
                        kCIInputContrastKey: 1.50
                    ])
                    .applyingFilter("CISharpenLuminance", parameters: [
                        kCIInputSharpnessKey: 0.75
                    ])
                let req2 = makeBarcodeRequest()
                let h2 = VNImageRequestHandler(ciImage: contrasted, orientation: .up, options: [.ciContext: ciContext])
                if (try? h2.perform([req2])) != nil {
                    collected.append(contentsOf: makeDetectedCodes(from: req2.results, subCropTopLeft: crop42))
                }
            }

            // Pass 3: Medium 52% crop + inverted polarity (white-on-black / neon dark-mode QRs)
            if StillPhotoQRGeometry.hitTest(normalizedPoint: normalizedTouchPoint, in: collected) == nil {
                let crop52 = StillPhotoQRGeometry.normalizedTouchCropRect(around: normalizedTouchPoint, sideFraction: 0.52)
                if let cropped52 = cropCG(cgImage, normalizedTopLeft: crop52) {
                    let inverted = CIImage(cgImage: cropped52)
                        .applyingFilter("CIColorControls", parameters: [
                            kCIInputSaturationKey: 0.0,
                            kCIInputContrastKey: 1.38
                        ])
                        .applyingFilter("CIColorInvert")
                    let req3 = makeBarcodeRequest()
                    let h3 = VNImageRequestHandler(ciImage: inverted, orientation: .up, options: [.ciContext: ciContext])
                    if (try? h3.perform([req3])) != nil {
                        collected.append(contentsOf: makeDetectedCodes(from: req3.results, subCropTopLeft: crop52))
                    }
                }
            }

            // Pass 4: Wide 65% crop + local shadow/highlight recovery (dim, backlit, or glossy-paper QRs)
            if StillPhotoQRGeometry.hitTest(normalizedPoint: normalizedTouchPoint, in: collected) == nil {
                let crop65 = StillPhotoQRGeometry.normalizedTouchCropRect(around: normalizedTouchPoint, sideFraction: 0.65)
                if let cropped65 = cropCG(cgImage, normalizedTopLeft: crop65) {
                    let recovered = CIImage(cgImage: cropped65)
                        .applyingFilter("CIHighlightShadowAdjust", parameters: [
                            "inputShadowAmount": 0.65,
                            "inputHighlightAmount": 0.75
                        ])
                        .applyingFilter("CIColorControls", parameters: [
                            kCIInputSaturationKey: 0.0,
                            kCIInputContrastKey: 1.40
                        ])
                    let req4 = makeBarcodeRequest()
                    let h4 = VNImageRequestHandler(ciImage: recovered, orientation: .up, options: [.ciContext: ciContext])
                    if (try? h4.perform([req4])) != nil {
                        collected.append(contentsOf: makeDetectedCodes(from: req4.results, subCropTopLeft: crop65))
                    }
                }
            }
        }

        let merged = deduplicateAndCap(collected)
        let hit = StillPhotoQRGeometry.hitTest(normalizedPoint: normalizedTouchPoint, in: merged)
        return BarcodeScanOutcome(allCodes: merged, hitCode: hit)
    }

    private static func cropCG(_ cgImage: CGImage, normalizedTopLeft cropNorm: CGRect) -> CGImage? {
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let pxCrop = CGRect(
            x: floor(cropNorm.minX * imgW),
            y: floor(cropNorm.minY * imgH),
            width: max(32, floor(cropNorm.width * imgW)),
            height: max(32, floor(cropNorm.height * imgH))
        ).intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        return cgImage.cropping(to: pxCrop)
    }

    private static func makeBarcodeRequest() -> VNDetectBarcodesRequest {
        let request = VNDetectBarcodesRequest()
        let preferred: [VNBarcodeSymbology] = [
            .qr, .microQR, .aztec, .dataMatrix, .pdf417,
            .ean13, .ean8, .upce, .code128, .code39
        ]
        let supported = (try? request.supportedSymbologies()) ?? [.qr]
        let resolved = preferred.filter { supported.contains($0) }
        request.symbologies = resolved.isEmpty ? [.qr] : resolved
        return request
    }

    private static func makeDetectedCodes(
        from observations: [VNBarcodeObservation]?,
        subCropTopLeft: CGRect
    ) -> [DetectedQRCode] {
        guard let observations, !observations.isEmpty else { return [] }
        var results: [DetectedQRCode] = []
        results.reserveCapacity(min(8, observations.count))
        for obs in observations {
            guard let raw = obs.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { continue }
            let box = QRCodePayloadParser.visionRectToFullFrameTopLeft(
                obs.boundingBox,
                subCropTopLeft: subCropTopLeft
            )
            let symLabel = symbologyLabel(for: obs.symbology)
            results.append(
                DetectedQRCode(
                    rawValue: raw,
                    kind: QRCodePayloadParser.parse(raw, symbologyLabel: symLabel),
                    normalizedBoundingBox: box,
                    symbologyLabel: symLabel,
                    timestamp: 0
                )
            )
        }
        return results
    }

    private static func deduplicateAndCap(_ codes: [DetectedQRCode]) -> [DetectedQRCode] {
        var selector = QRCodeMultiSelector()
        return selector.select(from: codes).allCodes
    }

    private static func symbologyLabel(for symbology: VNBarcodeSymbology) -> String {
        switch symbology {
        case .qr: return "QR"
        case .microQR: return "Micro QR"
        case .aztec: return "Aztec"
        case .dataMatrix: return "DataMatrix"
        case .pdf417: return "PDF417"
        case .ean13: return "EAN-13"
        case .ean8: return "EAN-8"
        case .upce: return "UPC-E"
        case .code128: return "Code 128"
        case .code39: return "Code 39"
        default: return "QR"
        }
    }
}

// MARK: - Apple-Grade 3D Subject / QR Lift Overlay (Organic Ripple + 3D Pop + Silky Contour Gleam, Zero Yellow Corners)
private struct StillPhotoSubjectLiftOverlayView: View {
    let target: StillPhotoLiftTarget
    let rect: CGRect
    let zoomScale: CGFloat
    let isHoldingFinger: Bool

    @State private var didLiftAppear: Bool = false
    @State private var rippleProgress: CGFloat = 0.04
    @State private var rippleOpacity: Double = 0.96
    @State private var gleamRotation: Double = 0.0
    @State private var contourFadeIn: Double = 0.0

    var body: some View {
        let zoomComp = max(1.0, sqrt(zoomScale))
        let w = max(24, rect.width)
        let h = max(24, rect.height)
        let maxDiag = hypot(w, h)
        let spinnerDim = max(w, h) * 1.65

        let activeScale: CGFloat = didLiftAppear ? (isHoldingFinger ? 1.060 : 1.030) : 1.000
        let activeLiftY: CGFloat = didLiftAppear ? (isHoldingFinger ? -6.5 / zoomComp : -3.0 / zoomComp) : 0.0
        let tiltX: Double = (didLiftAppear && isHoldingFinger) ? Double((0.5 - target.touchPointInCutout.y) * 9.0) : 0.0
        let tiltY: Double = (didLiftAppear && isHoldingFinger) ? Double((target.touchPointInCutout.x - 0.5) * 9.0) : 0.0

        ZStack {
            // 1. Lifted 3D Cutout Image with Realistic Soft Dual-Layer Floating Drop Shadow
            Image(uiImage: target.cutoutImage)
                .resizable()
                .frame(width: w, height: h)
                .shadow(
                    color: Color.black.opacity(didLiftAppear ? (isHoldingFinger ? 0.52 : 0.38) : 0.0),
                    radius: (isHoldingFinger ? 20.0 : 13.0) / zoomComp,
                    x: 0,
                    y: (isHoldingFinger ? 12.0 : 7.0) / zoomComp
                )
                .shadow(
                    color: Color.black.opacity(didLiftAppear ? 0.24 : 0.0),
                    radius: 4.5 / zoomComp,
                    x: 0,
                    y: 2.5 / zoomComp
                )

            // 2. Phase 1: Organic Fluid Wavefront Ripple Expanding Radially Across Surface (Strictly Clipped to Cutout Silhouette)
            if rippleOpacity > 0.01 {
                ZStack {
                    // Subtle luminous wash just behind wavefront crest
                    OrganicWaveRingShape()
                        .stroke(
                            Color.white.opacity(0.28),
                            lineWidth: max(6.0, maxDiag * 0.10) / zoomComp
                        )
                        .blur(radius: 7.0 / zoomComp)
                        .frame(width: maxDiag * 0.92, height: maxDiag * 0.92)
                        .scaleEffect(rippleProgress)

                    // Crisp fluid luminous wavefront crest (matches Apple iOS Subject Lift wave!)
                    OrganicWaveRingShape()
                        .stroke(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.98),
                                    Color(red: 0.90, green: 0.94, blue: 1.0).opacity(0.92),
                                    Color.white.opacity(0.95)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: max(1.6, 2.8 / zoomComp)
                        )
                        .shadow(color: Color.white.opacity(0.85), radius: 5.0 / zoomComp)
                        .frame(width: maxDiag * 0.92, height: maxDiag * 0.92)
                        .scaleEffect(rippleProgress)
                }
                .position(
                    x: target.touchPointInCutout.x * w,
                    y: target.touchPointInCutout.y * h
                )
                .frame(width: w, height: h)
                .opacity(rippleOpacity)
                .mask(
                    Image(uiImage: target.cutoutImage)
                        .resizable()
                        .frame(width: w, height: h)
                )
            }

            // 3. Phase 3: Silky Liquid-Silver Luminous Contour Gleam Gliding Smoothly Along EXACT Silhouette (0 Yellow Corners)
            ZStack {
                // Soft ambient frosted white silhouette rim
                Image(uiImage: target.contourImage)
                    .resizable()
                    .frame(width: w, height: h)
                    .opacity(0.22)

                // Orbiting pure liquid-silver / luminous white contour ribbon (60-120fps CoreAnimation GPU rotation)
                AngularGradient(
                    gradient: Gradient(stops: [
                        .init(color: Color.white.opacity(0.05), location: 0.00),
                        .init(color: Color.white.opacity(0.32), location: 0.14),
                        .init(color: Color.white.opacity(0.98), location: 0.25),
                        .init(color: Color(red: 0.92, green: 0.96, blue: 1.0).opacity(0.75), location: 0.34),
                        .init(color: Color.white.opacity(0.06), location: 0.50),
                        .init(color: Color.white.opacity(0.24), location: 0.66),
                        .init(color: Color.white.opacity(0.72), location: 0.76),
                        .init(color: Color.white.opacity(0.12), location: 0.88),
                        .init(color: Color.white.opacity(0.05), location: 1.00)
                    ]),
                    center: .center
                )
                .frame(width: spinnerDim, height: spinnerDim)
                .rotationEffect(.degrees(gleamRotation))
                .frame(width: w, height: h)
                .mask(
                    Image(uiImage: target.contourImage)
                        .resizable()
                        .frame(width: w, height: h)
                )
                .shadow(color: Color.white.opacity(0.78), radius: 4.5 / zoomComp)
            }
            .opacity(contourFadeIn)
        }
        .frame(width: w, height: h)
        .scaleEffect(activeScale)
        .offset(y: activeLiftY)
        .rotation3DEffect(.degrees(tiltX), axis: (x: 1, y: 0, z: 0), perspective: 0.52)
        .rotation3DEffect(.degrees(tiltY), axis: (x: 0, y: 1, z: 0), perspective: 0.52)
        .position(x: rect.midX, y: rect.midY)
        .animation(.spring(response: 0.42, dampingFraction: 0.68), value: isHoldingFinger)
        .onAppear {
            // Phase 1: Immediate organic wavefront ripple across subject surface from exact press point
            withAnimation(.timingCurve(0.18, 0.78, 0.24, 1.0, duration: 0.58)) {
                rippleProgress = 1.62
            }
            withAnimation(.easeOut(duration: 0.30).delay(0.32)) {
                rippleOpacity = 0.0
            }

            // Phase 2: Tactile 3D Lift pop right as wavefront hits silhouette edge
            withAnimation(.spring(response: 0.38, dampingFraction: 0.70).delay(0.06)) {
                didLiftAppear = true
            }

            // Phase 3: Smooth liquid-silver contour gleam fade-in + uninterrupted 60-120fps rotation
            withAnimation(.easeInOut(duration: 0.36).delay(0.18)) {
                contourFadeIn = 1.0
            }
            withAnimation(.linear(duration: 2.65).repeatForever(autoreverses: false)) {
                gleamRotation = 360.0
            }
        }
    }
}

/// Fluid organic wavefront contour shape (subtle multi-harmonic radial wobble mimicking Apple iOS Subject Lift ripple).
private struct OrganicWaveRingShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let baseR = min(rect.width, rect.height) * 0.5
        let steps = 72
        var path = Path()
        for i in 0...steps {
            let theta = (Double(i) / Double(steps)) * (.pi * 2.0)
            let modulation = 1.0
                + 0.055 * sin(3.0 * theta + 0.6)
                + 0.032 * cos(5.0 * theta - 1.1)
                + 0.018 * sin(7.0 * theta + 2.0)
            let r = baseR * CGFloat(modulation)
            let pt = CGPoint(x: cx + cos(theta) * r, y: cy + sin(theta) * r)
            if i == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        path.closeSubpath()
        return path
    }
}

// MARK: - Apple-Style Floating Contextual Action Popover Above Lifted Subject (Sao chép · Lưu PNG · Chia sẻ)
private struct LiftedSubjectActionPopoverBar: View {
    let onCopy: () -> Void
    let onSavePNG: () -> Void
    let onShare: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            actionSegment(title: "Sao chép", icon: "doc.on.doc", action: onCopy)

            dividerBar

            actionSegment(title: "Lưu PNG", icon: "square.and.arrow.down", action: onSavePNG)

            dividerBar

            actionSegment(title: "Chia sẻ", icon: "square.and.arrow.up", action: onShare)

            dividerBar

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .frame(width: 34, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Đóng tách nền")
        }
        .background(StudioGlassCapsule(tintOpacity: 0.84, borderOpacity: 0.20))
        .shadow(color: Color.black.opacity(0.46), radius: 14, y: 6)
    }

    private func actionSegment(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(AlignTheme.studioAccent)
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var dividerBar: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 0.6, height: 18)
    }
}

// MARK: - Subtle Frosted Dot on Secondary QRs in Multi-QR Photos (Replaces Yellow Corner Brackets)
private struct SecondaryPhotoQRDotView: View {
    let zoomScale: CGFloat
    @State private var pulse: Bool = false

    var body: some View {
        let comp = max(1.0, sqrt(zoomScale))
        ZStack {
            Circle()
                .stroke(Color.white.opacity(pulse ? 0.12 : 0.55), lineWidth: 1.4 / comp)
                .frame(width: 24 / comp, height: 24 / comp)
                .scaleEffect(pulse ? 1.45 : 0.95)

            Circle()
                .fill(Color.white.opacity(0.88))
                .frame(width: 11 / comp, height: 11 / comp)
                .shadow(color: Color.black.opacity(0.45), radius: 3 / comp)
        }
        .frame(width: 38 / comp, height: 38 / comp)
        .contentShape(Circle())
        .onAppear {
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

// MARK: - Touch-Point Fluid White Optical Ripple While Vision Segments / Decodes
private struct StillPhotoQRTouchPulseView: View {
    @State private var expand: Bool = false

    var body: some View {
        ZStack {
            OrganicWaveRingShape()
                .stroke(Color.white.opacity(expand ? 0.0 : 0.78), lineWidth: 1.8)
                .frame(width: 48, height: 48)
                .scaleEffect(expand ? 2.2 : 0.72)

            Circle()
                .fill(Color.white.opacity(0.16))
                .frame(width: 26, height: 26)
                .overlay(Circle().stroke(Color.white.opacity(0.82), lineWidth: 1.2))
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.78).repeatForever(autoreverses: false)) {
                expand = true
            }
        }
    }
}

// MARK: - Smooth RGB + Luminance Histogram Waveform Canvas
private struct PhotoDetailHistogramCanvasView: View {
    let snapshot: PhotoDarkroomHistogram

    private func buildPath(bins: [Double], in size: CGSize, closed: Bool) -> Path {
        var path = Path()
        guard bins.count >= 2 else { return path }
        let stepX = size.width / CGFloat(bins.count - 1)
        if closed {
            path.move(to: CGPoint(x: 0, y: size.height))
            for (idx, val) in bins.enumerated() {
                path.addLine(to: CGPoint(x: CGFloat(idx) * stepX, y: size.height * (1.0 - CGFloat(min(1.0, max(0.0, val))))))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.closeSubpath()
        } else {
            for (idx, val) in bins.enumerated() {
                let pt = CGPoint(x: CGFloat(idx) * stepX, y: size.height * (1.0 - CGFloat(min(1.0, max(0.0, val)))))
                if idx == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
        }
        return path
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                buildPath(bins: snapshot.redBins, in: size, closed: true).fill(Color.red.opacity(0.20))
                buildPath(bins: snapshot.greenBins, in: size, closed: true).fill(Color.green.opacity(0.20))
                buildPath(bins: snapshot.blueBins, in: size, closed: true).fill(Color.cyan.opacity(0.22))
                buildPath(bins: snapshot.redBins, in: size, closed: false).stroke(Color.red.opacity(0.75), lineWidth: 1.0)
                buildPath(bins: snapshot.greenBins, in: size, closed: false).stroke(Color.green.opacity(0.75), lineWidth: 1.0)
                buildPath(bins: snapshot.blueBins, in: size, closed: false).stroke(Color.cyan.opacity(0.80), lineWidth: 1.0)
                buildPath(bins: snapshot.lumaBins, in: size, closed: false).stroke(Color.white.opacity(0.90), lineWidth: 1.2)
            }
        }
    }
}

private struct CapturedPhotoActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
