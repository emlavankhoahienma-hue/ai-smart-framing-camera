import SwiftUI
import Combine
import UIKit
import QuartzCore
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

    // Unified Non-Destructive Edit State & Unified Undo/Redo Timeline (Tone + AI Brush Patches)
    private struct DarkroomUndoSnapshot {
        let editState: PhotoDarkroomEditState
        let aiEditPatches: [PhotoAIEditPatch]
    }
    @State private var editState: PhotoDarkroomEditState
    @State private var undoTimeline: [DarkroomUndoSnapshot] = []
    @State private var redoTimeline: [DarkroomUndoSnapshot] = []
    @State private var activeAIColorParams: AIColorParameters? = nil
    @State private var cachedNeuralColorProfile: NeuralAdaptiveColorProfile? = nil
    @State private var cachedGeminiDarkroomRecipe: GeminiDarkroomEditRecipe? = nil
    @State private var preGeminiToolsBaseline: PhotoToolsState? = nil
    @State private var aiColorAnalysisTask: Task<Void, Never>? = nil
    @State private var isAnalyzingAIColor: Bool = false

    // Darkroom Studio Navigation States (Studio Closed by Default so Photo Shines!)
    @State private var isEditDrawerOpen: Bool = false
    @State private var editSessionStartState: PhotoDarkroomEditState? = nil
    @State private var editSessionStartPatches: [PhotoAIEditPatch]? = nil
    @State private var activeMainTab: PhotoDarkroomMainTab = .adjust
    @State private var lastNonCropTab: PhotoDarkroomMainTab = .adjust
    @State private var activeLooksSubTab: PhotoLooksSubTab = .films
    @State private var selectedEffect: PhotoEffectKind? = nil
    @State private var selectedTool: PhotoToolKind? = nil
    @State private var selectedCropSubTool: PhotoCropSubTool? = nil
    @State private var isTuningFilmIntensity: Bool = false
    @State private var selectedHSLChannel: PhotoHSLColorChannel = .red
    @State private var selectedCurveChannel: PhotoCurveChannel = .rgb

    // Darkroom AI Brush Erase & Prompt Edit ("Sửa AI") States
    @State private var aiEditPatches: [PhotoAIEditPatch] = []
    @State private var aiBrushStrokes: [PhotoAIBrushStroke] = []
    @State private var aiBrushIsEraser: Bool = false
    @State private var aiBrushNormalizedRadius: CGFloat = 0.048
    @State private var isAdjustingAIBrushSize: Bool = false
    @State private var aiEditPromptText: String = ""
    @State private var isRunningAIBrushEdit: Bool = false
    @State private var aiBrushEditTask: Task<Void, Never>? = nil
    @State private var activeMaskDustID: UUID = UUID()
    @State private var activeMaskDustOrigCG: CGImage? = nil
    @State private var activeMaskDustAlpha: Data? = nil
    @State private var activeMaskDustWidth: Int = 0
    @State private var activeMaskDustHeight: Int = 0
    @State private var activeMaskDustTargetCG: CGImage? = nil
    @State private var pendingCommitAIPatch: PhotoAIEditPatch? = nil
    @State private var pendingCommitAIIsErase: Bool = true
    @State private var heroPhotoGlobalRect: CGRect = .zero

    // User Custom Recipes & Favorites (Persisted via PhotoDarkroomRecipeStore)
    @State private var customRecipes: [PhotoDarkroomRecipe] = []
    @State private var favoriteFilmRawValues: Set<String> = []
    @State private var favoriteRecipeIDs: Set<String> = []

    // Sheets & Inspector
    @State private var isShowingInfoSheet: Bool = false
    @State private var isShowingCatalogSheet: Bool = false
    @State private var isShowingSaveRecipeSheet: Bool = false
    @State private var histogramSnapshot: PhotoDarkroomHistogram = .empty
    @State private var lensSmudgeConfidence: Float? = nil

    // Render & Persistence Status
    @State private var isDevelopingPreview: Bool = false
    @State private var isAISharpeningActive: Bool = false
    @State private var hasAppliedAISharpen: Bool = false
    @State private var appliedAISharpenResult: AISharpenPhotoResult? = nil
    @State private var isPlayingOpticalSharpenReveal: Bool = false
    @State private var pendingRevealSharpenResult: AISharpenPhotoResult? = nil
    @State private var isSharpenToastNeutralIcon: Bool = false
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
    @State private var isScanningPhotoQR: Bool = false
    @State private var qrPressTouchPoint: CGPoint? = nil
    @State private var touchTracker = PhotoHeroTouchTracker()
    @State private var liftSessionCache = StillPhotoLiftSessionCache()
    @State private var photoQRDetailTarget: DetectedQRCode? = nil
    @State private var isShowingPhotoQRMultiList: Bool = false
    @State private var liftedSubjectShareURL: URL? = nil
    @State private var isShowingLiftedSubjectShareSheet: Bool = false
    @State private var photoQRToastMessage: String? = nil
    @State private var photoQRScanTask: Task<Void, Never>? = nil
    @State private var photoQRToastTask: Task<Void, Never>? = nil

    // High-Accuracy Hybrid Vietnamese + English OCR & Copy Text States
    @State private var isTextSelectionMode: Bool = false
    @State private var isScanningPhotoText: Bool = false
    @State private var recognizedTextDocument: StillPhotoTextDocument? = nil
    @State private var textSelectionRange: StillPhotoTextSelectionRange? = nil
    @State private var isShowingTextInspectorSheet: Bool = false
    @State private var activeSmartEntityContactDraft: StillPhotoContactDraft? = nil
    @State private var activeSmartEntityCalendarDraft: StillPhotoCalendarEventDraft? = nil
    @State private var textSessionCache = StillPhotoTextSessionCache()
    @State private var photoTextScanTask: Task<Void, Never>? = nil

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
            initialEffects.frameLogo = Self.mapWatermarkLogoOption(vm.masterWatermarkLogoStyle)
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
        editState.isModifiedComparedTo(initialPresetRaw: item.appliedPreset.rawValue) || !aiEditPatches.isEmpty
    }

    private var rawDarkroomBaseCGImage: CGImage {
        if let sharpened = appliedAISharpenResult, item.appliedPreset == .standard {
            return sharpened.sharpenedImage
        }
        return item.originalImage
    }

    private var isActivelyCropping: Bool {
        isEditDrawerOpen && activeMainTab == .crop && item.saveFormat != .dng
    }

    private var isActivelyAIEditing: Bool {
        isEditDrawerOpen && activeMainTab == .aiEdit && item.saveFormat != .dng
    }

    private var canUndoDarkroom: Bool {
        !undoTimeline.isEmpty && !isRunningAIBrushEdit
    }

    private var canRedoDarkroom: Bool {
        !redoTimeline.isEmpty && !isRunningAIBrushEdit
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
                (isEditDrawerOpen ? Color.black : AlignTheme.studioCanvas).ignoresSafeArea()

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
                            selectedCropSubTool: $selectedCropSubTool,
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
                                recordUndoSnapshot(previousState: previousState)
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
                            },
                            onConfirmCrop: {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    selectedCropSubTool = nil
                                    activeMainTab = (lastNonCropTab == .crop) ? .adjust : lastNonCropTab
                                }
                            },
                            aiEngineSummary: cachedGeminiDarkroomRecipe != nil ? "Gemini" : cachedNeuralColorProfile?.engineSummary,
                            isAnalyzingAI: isAnalyzingAIColor,
                            aiBrushStrokes: $aiBrushStrokes,
                            aiBrushIsEraser: $aiBrushIsEraser,
                            aiBrushNormalizedRadius: $aiBrushNormalizedRadius,
                            isAdjustingAIBrushSize: $isAdjustingAIBrushSize,
                            aiEditPromptText: $aiEditPromptText,
                            isProcessingAIBrushEdit: isRunningAIBrushEdit,
                            hasImageEditProviderKey: GeminiService.shared.hasImageEditProviderKey,
                            appliedAIEditPatchCount: aiEditPatches.count,
                            onApplyAIBrushEdit: {
                                runAIBrushEdit()
                            },
                            onCancelAIBrushEdit: {
                                cancelAIBrushEdit()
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
            .interactiveDismissDisabled(zoomScale > 1.02 || isSplitCompareMode || isEditDrawerOpen || isTextSelectionMode)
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
                        recordUndoSnapshot(previousState: before)
                        hasSavedNewEnhancement = false
                        fullResNeedsRefresh = true
                        cachedShareURL = nil
                        schedulePreviewRender()
                    },
                    onSelectRecipe: { recipe in
                        let before = editState
                        editState = recipe.apply(preservingCropFrom: editState)
                        recordUndoSnapshot(previousState: before)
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
            .sheet(isPresented: $isShowingTextInspectorSheet) {
                if let doc = recognizedTextDocument {
                    StillPhotoTextInspectorSheetView(
                        document: doc,
                        onCopyText: { text, notice in
                            copyCustomStillPhotoQRText(text, notice: notice)
                        },
                        onHapticSuccess: {
                            viewModel?.haptics.triggerSuccess()
                        },
                        onHapticSelection: {
                            viewModel?.haptics.triggerSelectionChange()
                        }
                    )
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
            }
            .sheet(item: $activeSmartEntityContactDraft) { draft in
                StillPhotoContactCreatorSheet(draft: draft) { saved in
                    activeSmartEntityContactDraft = nil
                    if saved {
                        viewModel?.haptics.triggerSuccess()
                        showPhotoQRToast("Đã lưu vào Danh bạ")
                    }
                }
            }
            .sheet(item: $activeSmartEntityCalendarDraft) { draft in
                StillPhotoCalendarEventCreatorSheet(draft: draft) { saved in
                    activeSmartEntityCalendarDraft = nil
                    if saved {
                        viewModel?.haptics.triggerSuccess()
                        showPhotoQRToast("Đã thêm sự kiện vào Lịch")
                    }
                }
            }
            .onAppear {
                CameraLogger.lifecycle("VIEW_APPEAR", detail: "CapturedPhotoPreviewView \(item.processedImage.width)x\(item.processedImage.height)", category: .photoKit)
                loadRecipeStoreState()
                // Pass already-decoded <= 1600px proxy so prepareProxies never downsamples 48MP again!
                coordinator.prepareProxies(
                    from: item.originalImage,
                    predecodedDisplay: cachedOriginalDisplayUIImage
                ) {
                    // Compute initial histogram from the 220px miniMap (< 0.5ms instead of decoding 48MP!)
                    refreshHistogramAsync(for: cachedMiniMapUIImage.cgImage ?? currentFullResCGImage)
                }
                isAISharpeningActive = viewModel?.isSharpeningPhoto(id: item.id) ?? false
                if let readyResult = viewModel?.sharpenedPhotoResult(for: item.id) {
                    handleIncomingAISharpenResult(readyResult)
                }
            }
            .onReceive(sharpeningIDsPublisher) { activeIDs in
                let active = activeIDs.contains(item.id)
                if active != isAISharpeningActive {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isAISharpeningActive = active
                    }
                }
            }
            .onReceive(sharpenedResultsPublisher) { results in
                if let ready = results[item.id] {
                    handleIncomingAISharpenResult(ready)
                }
            }
            .onDisappear {
                CameraLogger.lifecycle("VIEW_DISAPPEAR", detail: "CapturedPhotoPreviewView", category: .photoKit)
                isPlayingOpticalSharpenReveal = false
                pendingRevealSharpenResult = nil
                cancelAIBrushEdit()
                aiColorAnalysisTask?.cancel()
                aiColorAnalysisTask = nil
                touchTracker.cancelPendingMultiTap()
                photoQRScanTask?.cancel()
                photoQRToastTask?.cancel()
                photoTextScanTask?.cancel()
                liftSessionCache.clearAll()
                textSessionCache.invalidate()
                StillPhotoInteractiveLiftEngine.clearCaches()
                StillPhotoTextRecognitionEngine.clearCaches()
                LiquidGlassMetalEngine.shared.clearStaticBackdrop(ownerID: "photoPreview")
                coordinator.teardown()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                liftSessionCache.clearAll()
                textSessionCache.invalidate()
                liftedTarget = nil
                isHoldingLiftFinger = false
                cachedFullResUIImage = cachedDisplayUIImage
                currentFullResCGImage = appliedAISharpenResult?.sharpenedImage ?? item.processedImage
                fullResNeedsRefresh = hasModifiedSinceOpen
                StillPhotoInteractiveLiftEngine.clearCaches()
                StillPhotoTextRecognitionEngine.clearCaches()
                PhotoDarkroomRenderEngine.shared.clearCaches()
            }
            .onChangeCompatible(of: isEditDrawerOpen) { editing in
                touchTracker.cancelPendingMultiTap()
                if editing {
                    if isPlayingOpticalSharpenReveal, let pending = pendingRevealSharpenResult {
                        commitSharpenedPhotoAfterReveal(pending, showToast: false)
                    }
                    clearStillPhotoQROverlay(resetScanCache: false)
                    exitTextSelectionMode(resetCache: false)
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
            .onChangeCompatible(of: activeMainTab) { newTab in
                if newTab != .crop {
                    lastNonCropTab = newTab
                }
            }
            .onChangeCompatible(of: isActivelyCropping) { cropping in
                if cropping {
                    resetZoomAndPan()
                    isSplitCompareMode = false
                }
                if hasModifiedSinceOpen
                    || !editState.tools.crop.isIdentity
                    || editState.effects.frameStyle.isEnabled
                    || editState.effects.dateStamp.isEnabled {
                    schedulePreviewRender()
                }
            }
            .onChangeCompatible(of: isActivelyAIEditing) { editingAI in
                if editingAI {
                    isSplitCompareMode = false
                    isPeekingOriginal = false
                    resetZoomAndPan()
                } else {
                    isAdjustingAIBrushSize = false
                    if isRunningAIBrushEdit {
                        cancelAIBrushEdit()
                    }
                }
                if !editState.tools.crop.isIdentity
                    || editState.effects.frameStyle.isEnabled
                    || editState.effects.dateStamp.isEnabled {
                    schedulePreviewRender()
                }
            }
            .onChangeCompatible(of: editState.aiEnhanceIntensity) { nextIntensity in
                if editState.isAIEnhanced,
                   let recipe = cachedGeminiDarkroomRecipe,
                   let baseline = preGeminiToolsBaseline {
                    let preservedCrop = editState.tools.crop
                    let preservedCurves = editState.tools.curves
                    var updated = recipe.apply(to: baseline, intensity: nextIntensity)
                    updated.crop = preservedCrop
                    updated.curves = preservedCurves
                    editState.tools = updated
                }
            }
        }
    }

    // MARK: - 1A. Clean Calm View Header Bar (Default When Studio Is Collapsed)
    private var cleanTopHeaderBar: some View {
        HStack {
            Button(action: { dismiss() }) {
                StudioOpticalIconView(.close, size: 17, color: AlignTheme.studioInkPrimary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Đóng")

            Spacer()

            VStack(spacing: 2) {
                Text("\(formatBadgeTitle) · \(megapixelsString)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)

                Text(opticalSummaryLine)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(AlignTheme.studioInkSecondary)
            }

            Spacer()

            Button(action: { isShowingInfoSheet = true }) {
                StudioOpticalIconView(.info, size: 18, color: AlignTheme.studioInkPrimary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Thông số ảnh")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 1B. Clean Single-Row Monochrome Edit Header ([Hủy]   [↶ ↷ ◫ •••]   [Xong])
    private var darkroomEditHeaderBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // Tertiary plain text Cancel (no noisy gray pill)
                Button(action: {
                    cancelAIBrushEdit()
                    aiColorAnalysisTask?.cancel()
                    aiColorAnalysisTask = nil
                    isAnalyzingAIColor = false
                    aiBrushStrokes.removeAll()
                    aiEditPromptText = ""
                    let startPatches = editSessionStartPatches ?? []
                    let patchesChanged = startPatches.map(\.id) != aiEditPatches.map(\.id)
                    let stateChanged = (editSessionStartState != nil && editSessionStartState != editState)
                    if stateChanged || patchesChanged {
                        if let snapshot = editSessionStartState {
                            editState = snapshot
                        }
                        aiEditPatches = startPatches
                        undoTimeline.removeAll()
                        redoTimeline.removeAll()
                        hasSavedNewEnhancement = false
                        fullResNeedsRefresh = true
                        cachedShareURL = nil
                        if patchesChanged {
                            rebuildCoordinatorBaseAndRenderPreview()
                        } else {
                            schedulePreviewRender()
                        }
                    }
                    if !editState.isAIEnhanced {
                        preGeminiToolsBaseline = nil
                    }
                    editSessionStartState = nil
                    editSessionStartPatches = nil
                    withAnimation(.easeInOut(duration: 0.22)) {
                        isEditDrawerOpen = false
                        selectedEffect = nil
                        selectedTool = nil
                        selectedCropSubTool = nil
                        isTuningFilmIntensity = false
                        isSplitCompareMode = false
                    }
                }) {
                    Text("Hủy")
                        .font(.system(size: 15.0, weight: .regular))
                        .foregroundColor(Color.white.opacity(0.86))
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hủy chỉnh sửa")

                Spacer(minLength: 8)

                // Center borderless utility actions (zero circular outline clutter)
                HStack(spacing: 4) {
                    Button(action: { performUndo() }) {
                        StudioOpticalIconView(
                            .undo,
                            size: 17,
                            color: canUndoDarkroom ? .white : Color.white.opacity(0.24)
                        )
                        .frame(width: 38, height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canUndoDarkroom)
                    .accessibilityLabel("Hoàn tác")

                    Button(action: { performRedo() }) {
                        StudioOpticalIconView(
                            .redo,
                            size: 17,
                            color: canRedoDarkroom ? .white : Color.white.opacity(0.24)
                        )
                        .frame(width: 38, height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canRedoDarkroom)
                    .accessibilityLabel("Làm lại")

                    if activeMainTab != .crop {
                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                resetZoomAndPan()
                                isSplitCompareMode.toggle()
                            }
                        }) {
                            StudioOpticalIconView(
                                .splitCompare,
                                size: 17,
                                color: isSplitCompareMode ? .black : Color.white.opacity(0.88)
                            )
                            .frame(width: 32, height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSplitCompareMode ? Color.white : Color.clear)
                            )
                            .frame(width: 38, height: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isSplitCompareMode ? "Tắt so sánh ảnh gốc" : "So sánh ảnh gốc")
                    }

                    Menu {
                        Button(action: { isShowingInfoSheet = true }) {
                            Label("Thông số & Biểu đồ RGB", systemImage: "info.circle")
                        }

                        Button(action: { saveCurrentVersionToPhotos() }) {
                            Label(hasSavedNewEnhancement ? "Đã lưu vào Ảnh" : "Lưu bản chỉnh vào Ảnh", systemImage: "square.and.arrow.down")
                        }

                        Button(action: { prepareAndPresentShareSheet() }) {
                            Label("Chia sẻ ảnh", systemImage: "square.and.arrow.up")
                        }
                        .disabled(isPreparingShare || isDevelopingPreview)

                        Button(action: { isShowingSaveRecipeSheet = true }) {
                            Label("Lưu thành Công thức mới", systemImage: "plus.square.on.square")
                        }

                        Button(action: { toggleAIFullColorEnhancement() }) {
                            Label(editState.isAIEnhanced ? "Tắt AI Tự động" : "Chạy AI Tự động (Gemini)", systemImage: "wand.and.stars")
                        }

                        if hasModifiedSinceOpen {
                            Divider()
                            Button(role: .destructive, action: { resetToOriginalPhoto() }) {
                                Label("Đặt lại toàn bộ ảnh gốc", systemImage: "arrow.counterclockwise")
                            }
                        }
                    } label: {
                        StudioOpticalIconView(.more, size: 17, color: Color.white.opacity(0.88))
                            .frame(width: 38, height: 44)
                            .contentShape(Rectangle())
                    }
                }

                Spacer(minLength: 8)

                // Primary solid white Done pill (unified with View Mode "Lưu ảnh")
                Button(action: {
                    cancelAIBrushEdit()
                    aiBrushStrokes.removeAll()
                    editSessionStartState = nil
                    editSessionStartPatches = nil
                    withAnimation(.easeInOut(duration: 0.22)) {
                        isEditDrawerOpen = false
                        selectedEffect = nil
                        selectedTool = nil
                        selectedCropSubTool = nil
                        isTuningFilmIntensity = false
                        isSplitCompareMode = false
                    }
                }) {
                    Text("Xong")
                        .font(.system(size: 14.0, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 16)
                        .frame(height: 32)
                        .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .accessibilityLabel("Hoàn tất chỉnh sửa")
            }
            .padding(.horizontal, 16)

            Rectangle()
                .fill(Color.white.opacity(0.07))
                .frame(height: 0.5)
        }
        .background(Color.black)
    }

    // MARK: - 2. Unobstructed Hero Photo Viewport
    private var heroPhotoViewport: some View {
        GeometryReader { geo in
            ZStack {
                Color.clear
                    .onAppear {
                        let rect = StillPhotoQRGeometry.fittedImageRect(imageSize: cachedDisplayUIImage.size, in: geo.size)
                        let origin = geo.frame(in: .global).origin
                        let fittedGlobal = CGRect(x: origin.x + rect.minX, y: origin.y + rect.minY, width: rect.width, height: rect.height)
                        heroPhotoGlobalRect = fittedGlobal
                        if !LiquidGlassRuntime.usesNativeIOS26LiquidGlass, let cg = cachedDisplayUIImage.cgImage {
                            LiquidGlassMetalEngine.shared.publishStaticBackdrop(cgImage: cg, viewportRectInWindow: fittedGlobal, ownerID: "photoPreview")
                        }
                    }
                    .onChangeCompatible(of: geo.size) { nextSize in
                        let rect = StillPhotoQRGeometry.fittedImageRect(imageSize: cachedDisplayUIImage.size, in: nextSize)
                        let origin = geo.frame(in: .global).origin
                        let fittedGlobal = CGRect(x: origin.x + rect.minX, y: origin.y + rect.minY, width: rect.width, height: rect.height)
                        heroPhotoGlobalRect = fittedGlobal
                        if !LiquidGlassRuntime.usesNativeIOS26LiquidGlass, let cg = cachedDisplayUIImage.cgImage {
                            LiquidGlassMetalEngine.shared.publishStaticBackdrop(cgImage: cg, viewportRectInWindow: fittedGlobal, ownerID: "photoPreview")
                        }
                    }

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
                            fullResPixelSize: CGSize(
                                width: item.originalImage.width,
                                height: item.originalImage.height
                            ),
                            viewportSize: geo.size,
                            onCommit: { previousCrop in
                                var previousEdit = editState
                                previousEdit.tools.crop = previousCrop
                                recordUndoSnapshot(previousState: previousEdit)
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
                } else if isAISharpeningActive && !isEditDrawerOpen && !hasAppliedAISharpen && !isPeekingOriginal {
                    VStack {
                        HStack(spacing: 7) {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .scaleEffect(0.68)
                            Text("Đang làm nét")
                                .font(.system(size: 11.5, weight: .medium, design: .default))
                                .foregroundColor(Color.white.opacity(0.90))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(StudioGlassCapsule(tintOpacity: 0.66, borderOpacity: 0.14))
                        .padding(.top, 12)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                } else if isEditDrawerOpen, let toast = photoQRToastMessage {
                    VStack {
                        HStack(spacing: 6) {
                            Image(systemName: isSharpenToastNeutralIcon ? "checkmark" : "info.circle")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(Color.white.opacity(0.88))
                            Text(toast)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(Color.white.opacity(0.94))
                                .multilineTextAlignment(.center)
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6.5)
                        .background(StudioGlassCapsule(tintOpacity: 0.78, borderOpacity: 0.14))
                        .padding(.top, 12)
                        .padding(.horizontal, 16)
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

                // Bottom-Left Floating Active Look Pill (Hidden while editing so photo stays 100% unobstructed!)
                if !isEditDrawerOpen && item.saveFormat != .dng && zoomScale <= 1.05 && !isPeekingOriginal && !isActivelyCropping && !isSplitCompareMode && liftedTarget == nil && activePhotoQR == nil && !isTextSelectionMode && photoQRToastMessage == nil {
                    VStack {
                        Spacer()
                        HStack {
                            PhotoDarkroomLookBadgePill(title: activeLookBadgeTitle) {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                    editSessionStartState = editState
                                    editSessionStartPatches = aiEditPatches
                                    isEditDrawerOpen = true
                                    activeMainTab = .looks
                                    activeLooksSubTab = (editState.activeRecipeID != nil) ? .recipes : .films
                                }
                            }
                            .padding(.leading, 14)
                            .padding(.bottom, 12)

                            Spacer()
                        }
                    }
                    .transition(.opacity)
                }

                // Bottom-Right Floating Smoked-Glass Live Text OCR Pill (On-Demand Vietnamese + English Text Copy)
                if !isEditDrawerOpen && !isActivelyCropping && !isSplitCompareMode && !isPeekingOriginal && liftedTarget == nil && activePhotoQR == nil && !isTextSelectionMode {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Button {
                                activateTextSelectionMode(preselectNearNormalizedPoint: nil)
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(Color.black.opacity(0.68))
                                        .frame(width: 40, height: 40)
                                        .overlay(
                                            Circle().stroke(Color.white.opacity(0.24), lineWidth: 0.85)
                                        )
                                        .shadow(color: Color.black.opacity(0.45), radius: 8, y: 3)

                                    if isScanningPhotoText {
                                        ProgressView()
                                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                            .scaleEffect(0.75)
                                    } else {
                                        StudioOpticalIconView(.liveText, size: 19, color: AlignTheme.studioInkPrimary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(isScanningPhotoText)
                            .accessibilityLabel("Nhận diện và sao chép chữ trong ảnh")
                            .padding(.trailing, 14)
                            .padding(.bottom, 12)
                        }
                    }
                    .transition(.scale(scale: 0.90).combined(with: .opacity))
                }

                // Touch-Point Soft Fluid Ripple Pulse while Vision segments object / decodes QR
                if isScanningPhotoQR, let pressPt = qrPressTouchPoint {
                    StillPhotoQRTouchPulseView()
                        .frame(width: 96, height: 96)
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
                                Image(systemName: activePhotoQR != nil ? "qrcode.viewfinder" : (isSharpenToastNeutralIcon ? "checkmark" : "sparkles"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(isSharpenToastNeutralIcon ? Color.white.opacity(0.88) : AlignTheme.studioAccent)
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

                        if isTextSelectionMode, let doc = recognizedTextDocument {
                            StillPhotoTextFloatingBar(
                                document: doc,
                                selectionRange: textSelectionRange,
                                onCopySelected: { copySelectedPhotoText() },
                                onCopyAll: { copyAllPhotoText() },
                                onToggleSelectAll: { toggleSelectAllPhotoText() },
                                onOpenInspector: {
                                    viewModel?.haptics.triggerSelectionChange()
                                    isShowingTextInspectorSheet = true
                                },
                                onPerformSmartEntityAction: { action, _ in
                                    performSmartTextEntityAction(action)
                                },
                                onDismiss: { exitTextSelectionMode(resetCache: false) }
                            )
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .padding(.bottom, 12)
                    .animation(.spring(response: 0.28, dampingFraction: 0.84), value: activePhotoQR?.rawValue)
                    .animation(.spring(response: 0.28, dampingFraction: 0.84), value: isTextSelectionMode)
                    .animation(.easeInOut(duration: 0.20), value: photoQRToastMessage)
                }

                // Clean Monochrome Feedback & Error Toast inside Darkroom Edit Mode (Sửa AI / AI Tự động)
                if isEditDrawerOpen && !isActivelyCropping, let toast = photoQRToastMessage {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Image(systemName: isSharpenToastNeutralIcon ? "checkmark" : "exclamationmark.circle")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(isSharpenToastNeutralIcon ? .white : Color.white.opacity(0.92))
                            Text(toast)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(red: 0.11, green: 0.11, blue: 0.12).opacity(0.92))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.white.opacity(0.14), lineWidth: 0.5)
                        )
                        .padding(.horizontal, 18)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    .allowsHitTesting(false)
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
                                    .background(StudioGlassCapsule(tintOpacity: 0.56))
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

                // C++20 60 FPS Monochrome Optical Lens Refraction Ripple Reveal (Pixel-Locked to Zoom & Pan)
                if isPlayingOpticalSharpenReveal,
                   !isPeekingOriginal,
                   !isEditDrawerOpen,
                   let reveal = pendingRevealSharpenResult {
                    OpticalSharpenRevealView(
                        originalImage: currentFullResCGImage,
                        sharpenedImage: reveal.sharpenedRevealProxyCGImage,
                        focalPoint: reveal.focalPoint,
                        duration: 0.95
                    ) {
                        commitSharpenedPhotoAfterReveal(reveal, showToast: true)
                    }
                    .id(reveal.photoID)
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)
                }

                // Interactive Darkroom AI Brush / Eraser Mask Overlay (Pixel-Locked to Zoom & Pan)
                if isActivelyAIEditing && !isPeekingOriginal && activeMaskDustOrigCG == nil {
                    PhotoAIBrushEditOverlayView(
                        imageSize: activeUIImage.size,
                        strokes: $aiBrushStrokes,
                        isEraser: aiBrushIsEraser,
                        normalizedRadius: aiBrushNormalizedRadius,
                        isShowingSizeGuide: isAdjustingAIBrushSize,
                        isInteractionEnabled: !isRunningAIBrushEdit
                    )
                    .frame(width: size.width, height: size.height)
                }

                // C++20 60 FPS Monochrome Dust-to-Focus Dissolve (Waiting inside painted mask -> Rim-inward dissolve)
                if isActivelyAIEditing,
                   let origDust = activeMaskDustOrigCG,
                   let alphaDust = activeMaskDustAlpha,
                   activeMaskDustWidth > 0,
                   activeMaskDustHeight > 0 {
                    MaskDustRevealView(
                        originalImage: origDust,
                        maskAlpha: alphaDust,
                        maskWidth: activeMaskDustWidth,
                        maskHeight: activeMaskDustHeight,
                        targetEditedImage: activeMaskDustTargetCG,
                        resolveDuration: 0.85
                    ) {
                        commitAIBrushEditAfterDissolve()
                    }
                    .id(activeMaskDustID)
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)
                }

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

                // Pixel-locked 120 FPS Native CoreAnimation 3D Lifted Subject / QR Cutout + Organic Wavefront Ripple + Liquid-Silver Gleam
                // (ZERO 4 yellow corner brackets, ZERO SwiftUI .drawingGroup() offscreen re-rasterization!)
                if !isEditDrawerOpen && !isPeekingOriginal && fittedRect.width > 1 && fittedRect.height > 1 {
                    if let target = liftedTarget {
                        let liftRect = CGRect(
                            x: fittedRect.minX + target.normalizedRect.minX * fittedRect.width,
                            y: fittedRect.minY + target.normalizedRect.minY * fittedRect.height,
                            width: target.normalizedRect.width * fittedRect.width,
                            height: target.normalizedRect.height * fittedRect.height
                        )
                        NativeCoreAnimationLiftView(
                            target: target,
                            zoomScale: zoomScale,
                            isHoldingFinger: isHoldingLiftFinger
                        )
                        .frame(width: max(24, liftRect.width), height: max(24, liftRect.height))
                        .position(x: liftRect.midX, y: liftRect.midY)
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

                    // Pixel-locked 120 FPS Native CoreAnimation Vietnamese + English Text Selection Overlay
                    if isTextSelectionMode, let doc = recognizedTextDocument {
                        NativeCoreAnimationTextOverlayView(
                            document: doc,
                            selectionRange: textSelectionRange,
                            zoomScale: zoomScale,
                            onSelectionChanged: { nextRange in
                                textSelectionRange = nextRange
                            },
                            onSelectionDragStateChanged: { isDraggingCursor in
                                touchTracker.isDraggingTextSelection = isDraggingCursor
                            },
                            onTwoFingerPanChanged: { screenDelta in
                                guard zoomScale > 1.02 else { return }
                                if touchTracker.twoFingerBasePanOffset == nil {
                                    touchTracker.twoFingerBasePanOffset = lastPanOffset
                                }
                                let base = touchTracker.twoFingerBasePanOffset ?? lastPanOffset
                                let raw = CGSize(
                                    width: base.width + screenDelta.width,
                                    height: base.height + screenDelta.height
                                )
                                panOffset = clampPanOffset(raw, in: size, scale: zoomScale)
                            },
                            onTwoFingerPanEnded: {
                                if touchTracker.twoFingerBasePanOffset != nil {
                                    lastPanOffset = panOffset
                                    touchTracker.twoFingerBasePanOffset = nil
                                }
                            },
                            onTapEmptySpace: {
                                exitTextSelectionMode(resetCache: false)
                            }
                        )
                        .frame(width: fittedRect.width, height: fittedRect.height)
                        .position(x: fittedRect.midX, y: fittedRect.midY)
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
                    touchTracker.cancelPendingMultiTap()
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
                    // Non-observing reference box: records exact touch location with ZERO SwiftUI body diffs!
                    if !touchTracker.isTouchDown {
                        touchTracker.isTouchDown = true
                        touchTracker.touchDownLocation = val.startLocation
                    }
                }
                .onEnded { _ in
                    touchTracker.isTouchDown = false
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("capturedPhotoHeroSpace"))
                .onChanged { val in
                    if isActivelyAIEditing { return }
                    // Latch parent-drag lockout on the very first event of each drag so dragging a text
                    // cursor handle or sweeping words NEVER slides or jumps the zoomed photo!
                    if touchTracker.activeParentDragStartLocation != val.startLocation {
                        touchTracker.activeParentDragStartLocation = val.startLocation
                        touchTracker.isCurrentParentDragLockedOut = isTextSelectionMode
                            && (touchTracker.isDraggingTextSelection || touchTracker.twoFingerBasePanOffset != nil)
                    }
                    if touchTracker.isCurrentParentDragLockedOut
                        || (isTextSelectionMode && (touchTracker.isDraggingTextSelection || touchTracker.twoFingerBasePanOffset != nil)) {
                        return
                    }

                    if hypot(val.translation.width, val.translation.height) > 8.0 {
                        touchTracker.cancelPendingMultiTap()
                    }
                    if zoomScale > 1.02 {
                        dismissDragOffsetY = 0
                        let raw = CGSize(
                            width: lastPanOffset.width + val.translation.width,
                            height: lastPanOffset.height + val.translation.height
                        )
                        panOffset = clampPanOffset(raw, in: size, scale: zoomScale)
                    } else if !isEditDrawerOpen && !isTextSelectionMode && val.translation.height > 12 && abs(val.translation.height) > abs(val.translation.width) * 1.35 {
                        dismissDragOffsetY = max(0, val.translation.height * 0.72)
                    }
                }
                .onEnded { val in
                    if isActivelyAIEditing { return }
                    let wasLockedOut = touchTracker.isCurrentParentDragLockedOut
                        || (isTextSelectionMode && (touchTracker.isDraggingTextSelection || touchTracker.twoFingerBasePanOffset != nil))
                    touchTracker.activeParentDragStartLocation = nil
                    touchTracker.isCurrentParentDragLockedOut = false
                    if wasLockedOut { return }

                    if hypot(val.translation.width, val.translation.height) > 8.0 {
                        touchTracker.cancelPendingMultiTap()
                    }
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
            SpatialTapGesture(count: 1)
                .onEnded { event in
                    guard !isTextSelectionMode && !isActivelyAIEditing else { return }
                    dismissDragOffsetY = 0
                    handleHeroCanvasTap(at: event.location, in: size)
                },
            including: (isTextSelectionMode || isActivelyAIEditing) ? .subviews : .all
        )
        .onLongPressGesture(minimumDuration: 0.24, maximumDistance: 16, pressing: { pressing in
            if isTextSelectionMode || isActivelyAIEditing { return }
            if pressing {
                touchTracker.cancelPendingMultiTap()
            }
            if isEditDrawerOpen {
                guard item.saveFormat != .dng, zoomScale <= 1.05 else { return }
                withAnimation(.easeInOut(duration: 0.14)) {
                    isPeekingOriginal = pressing
                }
            } else {
                if !pressing {
                    if isHoldingLiftFinger {
                        isHoldingLiftFinger = false
                    }
                    if isPeekingOriginal {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            isPeekingOriginal = false
                        }
                    }
                }
            }
        }, perform: {
            if !isEditDrawerOpen && !isTextSelectionMode {
                let touchPoint = touchTracker.touchDownLocation ?? CGPoint(x: size.width * 0.5, y: size.height * 0.5)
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
                        editSessionStartState = editState
                        editSessionStartPatches = aiEditPatches
                        activeMainTab = .adjust
                        isEditDrawerOpen = true
                    }
                }) {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            StudioOpticalIconView(.tabAdjust, size: 19, color: AlignTheme.studioInkPrimary)
                            if hasModifiedSinceOpen {
                                Circle()
                                    .fill(AlignTheme.studioAccent)
                                    .frame(width: 5.5, height: 5.5)
                                    .offset(x: 4, y: -2)
                            }
                        }
                        Text("Chỉnh ảnh")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    }
                    .foregroundColor(AlignTheme.studioInkPrimary)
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
                        StudioOpticalIconView(
                            hasSavedNewEnhancement ? .confirmCheck : .save,
                            size: 15.5,
                            color: hasSavedNewEnhancement ? .white : AlignTheme.studioActivePillInk,
                            strokeScale: 1.1
                        )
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
            StudioOpticalIconView(.share, size: 19, color: AlignTheme.studioInkPrimary)
            Text("Chia sẻ")
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
        }
        .foregroundColor(AlignTheme.studioInkPrimary)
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
                                .foregroundColor(histogramSnapshot.highlightClipPercent > 3.5 ? AlignTheme.studioWarmNotice : .white.opacity(0.55))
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
                            infoStatCell(label: "Phiên bản SDK", value: IOSCapabilityTier.current.displayLabel)
                            if let smudge = lensSmudgeConfidence {
                                infoStatCell(
                                    label: "Ống kính (iOS 26 Vision)",
                                    value: smudge >= 0.75
                                        ? "Có vết mờ (\(Int(round(smudge * 100)))%)"
                                        : "Trong trẻo (\(Int(round((1.0 - smudge) * 100)))%)"
                                )
                            } else if let neuralSummary = cachedNeuralColorProfile?.engineSummary {
                                infoStatCell(label: "AI Cân màu", value: neuralSummary)
                            }
                        }
                    }
                }
                .padding(18)
            }
            .background(AlignTheme.studioCanvas.ignoresSafeArea())
            .navigationTitle("Thông số ảnh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatibleTopBarTrailing) {
                    Button("Xong") { isShowingInfoSheet = false }
                        .foregroundColor(.white)
                }
            }
            .task {
                if lensSmudgeConfidence == nil {
                    lensSmudgeConfidence = await IOSVisionCapabilities.detectLensSmudgeConfidence(in: item.originalImage)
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

    private func currentAIEditPreviewState() -> PhotoDarkroomEditState {
        var state = editState
        state.tools.crop = .identity
        state.effects.frameStyle = .off
        state.effects.dateStamp = .off
        return state
    }

    private func schedulePreviewRender() {
        clearStillPhotoQROverlay(resetScanCache: true)
        var previewState = editState
        // While interactively dragging crop handles, show full oriented frame (rotation/flip/straighten active, rect uncropped, frame/date hidden)
        if isActivelyCropping {
            previewState.tools.crop.normalizedRect = CGRect(x: 0, y: 0, width: 1, height: 1)
            previewState.effects.frameStyle = .off
            previewState.effects.dateStamp = .off
        } else if isActivelyAIEditing {
            // While painting AI brush strokes, show full uncropped/unframed photo so stroke coordinates map 1:1 to base pixels
            previewState.tools.crop = .identity
            previewState.effects.frameStyle = .off
            previewState.effects.dateStamp = .off
        }
        let usesLocalNeural = editState.isAIEnhanced && cachedGeminiDarkroomRecipe == nil
        let neuralProfile = usesLocalNeural ? cachedNeuralColorProfile : nil
        let aiParams: AIColorParameters? = (usesLocalNeural && neuralProfile == nil)
            ? (activeAIColorParams ?? item.sceneType.aiFullColorParameters)
            : nil
        let meta = renderMetadata
        let customLogo = viewModel?.masterWatermarkCustomLogoImage

        coordinator.scheduleInteractivePreview(
            fallbackOriginal: rawDarkroomBaseCGImage,
            state: previewState,
            metadata: meta,
            aiColorParams: aiParams,
            neuralColorProfile: neuralProfile,
            customWatermarkLogo: customLogo,
            applyCropGeometry: true
        ) { displayUI, miniUI, hist in
            self.cachedDisplayUIImage = displayUI
            self.cachedMiniMapUIImage = miniUI
            self.histogramSnapshot = hist
            if self.zoomScale <= 2.2 {
                self.cachedFullResUIImage = displayUI
            }
            if !LiquidGlassRuntime.usesNativeIOS26LiquidGlass,
               self.heroPhotoGlobalRect.width > 32,
               let cg = displayUI.cgImage {
                LiquidGlassMetalEngine.shared.publishStaticBackdrop(
                    cgImage: cg,
                    viewportRectInWindow: self.heroPhotoGlobalRect,
                    ownerID: "photoPreview"
                )
            }
        }
    }

    private func rebuildCoordinatorBaseAndRenderPreview() {
        let baseCG = rawDarkroomBaseCGImage
        let patches = aiEditPatches
        DispatchQueue.global(qos: .userInitiated).async {
            let proxyBase = Self.makeDownsampledCG(baseCG, maxSide: 1440) ?? baseCG
            let patchedProxy = patches.isEmpty
                ? proxyBase
                : NativeAIEditCompositorBridge.applyPatches(patches, onto: proxyBase)
            self.coordinator.updateBaseSourceImage(patchedProxy) {
                self.schedulePreviewRender()
                if self.zoomScale > 2.2 {
                    self.refreshFullResForDeepZoom()
                }
            }
        }
    }

    private func refreshFullResForDeepZoom() {
        isDevelopingPreview = true
        let capturedState = editState
        let capturedPatches = aiEditPatches
        let capturedBase = rawDarkroomBaseCGImage
        let usesLocalNeural = capturedState.isAIEnhanced && cachedGeminiDarkroomRecipe == nil
        let neuralProfile = usesLocalNeural ? cachedNeuralColorProfile : nil
        let aiParams: AIColorParameters? = (usesLocalNeural && neuralProfile == nil)
            ? (activeAIColorParams ?? item.sceneType.aiFullColorParameters)
            : nil
        let capturedMeta = renderMetadata
        let capturedLogo = viewModel?.masterWatermarkCustomLogoImage

        DispatchQueue.global(qos: .userInitiated).async {
            let patchedOriginal = capturedPatches.isEmpty
                ? capturedBase
                : NativeAIEditCompositorBridge.applyPatches(capturedPatches, onto: capturedBase)
            self.coordinator.renderFullResolutionAsync(
                original: patchedOriginal,
                state: capturedState,
                metadata: capturedMeta,
                aiColorParams: aiParams,
                neuralColorProfile: neuralProfile,
                customWatermarkLogo: capturedLogo
            ) { fullCG in
                if self.editState == capturedState && self.aiEditPatches.map(\.id) == capturedPatches.map(\.id) {
                    self.currentFullResCGImage = fullCG
                    self.fullResNeedsRefresh = false
                    if self.zoomScale > 2.2 {
                        self.cachedFullResUIImage = UIImage(cgImage: fullCG)
                    }
                }
                self.isDevelopingPreview = false
            }
        }
    }

    private func ensureFullResolutionReady(completion: @escaping (CGImage) -> Void) {
        if !hasModifiedSinceOpen && !fullResNeedsRefresh {
            completion(appliedAISharpenResult?.sharpenedImage ?? item.processedImage)
            return
        }
        if !fullResNeedsRefresh {
            completion(currentFullResCGImage)
            return
        }
        isDevelopingPreview = true
        let needsNeural = editState.isAIEnhanced && cachedGeminiDarkroomRecipe == nil
        let existingNeural = cachedNeuralColorProfile
        let capturedState = editState
        let capturedPatches = aiEditPatches
        let capturedBase = rawDarkroomBaseCGImage
        let capturedMeta = renderMetadata
        let capturedLogo = viewModel?.masterWatermarkCustomLogoImage
        let fallbackParams = activeAIColorParams ?? item.sceneType.aiFullColorParameters

        if needsNeural && existingNeural == nil {
            DispatchQueue.global(qos: .userInitiated).async {
                let patchedOriginal = capturedPatches.isEmpty
                    ? capturedBase
                    : NativeAIEditCompositorBridge.applyPatches(capturedPatches, onto: capturedBase)
                let computedProfile = NeuralAdaptiveColorEngine.shared.analyze(cgImage: patchedOriginal)
                DispatchQueue.main.async {
                    self.cachedNeuralColorProfile = computedProfile
                    self.coordinator.renderFullResolutionAsync(
                        original: patchedOriginal,
                        state: capturedState,
                        metadata: capturedMeta,
                        aiColorParams: nil,
                        neuralColorProfile: computedProfile,
                        customWatermarkLogo: capturedLogo
                    ) { fullCG in
                        if self.editState == capturedState && self.aiEditPatches.map(\.id) == capturedPatches.map(\.id) {
                            self.currentFullResCGImage = fullCG
                            self.fullResNeedsRefresh = false
                        }
                        self.isDevelopingPreview = false
                        completion(fullCG)
                    }
                }
            }
            return
        }

        let aiParams: AIColorParameters? = (needsNeural && existingNeural == nil) ? fallbackParams : nil
        DispatchQueue.global(qos: .userInitiated).async {
            let patchedOriginal = capturedPatches.isEmpty
                ? capturedBase
                : NativeAIEditCompositorBridge.applyPatches(capturedPatches, onto: capturedBase)
            self.coordinator.renderFullResolutionAsync(
                original: patchedOriginal,
                state: capturedState,
                metadata: capturedMeta,
                aiColorParams: aiParams,
                neuralColorProfile: needsNeural ? existingNeural : nil,
                customWatermarkLogo: capturedLogo
            ) { fullCG in
                if self.editState == capturedState && self.aiEditPatches.map(\.id) == capturedPatches.map(\.id) {
                    self.currentFullResCGImage = fullCG
                    self.fullResNeedsRefresh = false
                }
                self.isDevelopingPreview = false
                completion(fullCG)
            }
        }
    }

    private func recordUndoSnapshot(
        previousState: PhotoDarkroomEditState,
        previousPatches: [PhotoAIEditPatch]? = nil
    ) {
        let prevPatches = previousPatches ?? aiEditPatches
        if previousState == editState && prevPatches.map(\.id) == aiEditPatches.map(\.id) {
            return
        }
        undoTimeline.append(DarkroomUndoSnapshot(editState: previousState, aiEditPatches: prevPatches))
        if undoTimeline.count > 40 {
            undoTimeline.removeFirst(undoTimeline.count - 40)
        }
        redoTimeline.removeAll()
    }

    private func performUndo() {
        guard canUndoDarkroom, let prev = undoTimeline.popLast() else { return }
        redoTimeline.append(DarkroomUndoSnapshot(editState: editState, aiEditPatches: aiEditPatches))
        let patchesChanged = prev.aiEditPatches.map(\.id) != aiEditPatches.map(\.id)
        editState = prev.editState
        aiEditPatches = prev.aiEditPatches
        hasSavedNewEnhancement = false
        fullResNeedsRefresh = true
        cachedShareURL = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if patchesChanged {
            rebuildCoordinatorBaseAndRenderPreview()
        } else if editState.isAIEnhanced && cachedGeminiDarkroomRecipe == nil && cachedNeuralColorProfile == nil {
            analyzeNeuralColorProfileAsync()
        } else {
            schedulePreviewRender()
        }
    }

    private func performRedo() {
        guard canRedoDarkroom, let next = redoTimeline.popLast() else { return }
        undoTimeline.append(DarkroomUndoSnapshot(editState: editState, aiEditPatches: aiEditPatches))
        let patchesChanged = next.aiEditPatches.map(\.id) != aiEditPatches.map(\.id)
        editState = next.editState
        aiEditPatches = next.aiEditPatches
        hasSavedNewEnhancement = false
        fullResNeedsRefresh = true
        cachedShareURL = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if patchesChanged {
            rebuildCoordinatorBaseAndRenderPreview()
        } else if editState.isAIEnhanced && cachedGeminiDarkroomRecipe == nil && cachedNeuralColorProfile == nil {
            analyzeNeuralColorProfileAsync()
        } else {
            schedulePreviewRender()
        }
    }

    private func toggleAIFullColorEnhancement() {
        let before = editState
        editState.isAIEnhanced.toggle()
        activeAIColorParams = nil
        hasSavedNewEnhancement = false
        fullResNeedsRefresh = true
        cachedShareURL = nil

        if editState.isAIEnhanced {
            if editState.aiEnhanceIntensity < 0.05 {
                editState.aiEnhanceIntensity = 0.90
            }
            if let recipe = cachedGeminiDarkroomRecipe {
                preGeminiToolsBaseline = before.tools
                let preservedCrop = editState.tools.crop
                let preservedCurves = editState.tools.curves
                var updated = recipe.apply(to: before.tools, intensity: editState.aiEnhanceIntensity)
                updated.crop = preservedCrop
                updated.curves = preservedCurves
                editState.tools = updated
                recordUndoSnapshot(previousState: before)
                schedulePreviewRender()
                showPhotoQRToast(recipe.summaryVI, neutralIcon: true)
            } else {
                preGeminiToolsBaseline = before.tools
                recordUndoSnapshot(previousState: before)
                analyzeNeuralColorProfileAsync()
            }
        } else {
            aiColorAnalysisTask?.cancel()
            aiColorAnalysisTask = nil
            isAnalyzingAIColor = false
            if cachedGeminiDarkroomRecipe != nil, let baseline = preGeminiToolsBaseline {
                let preservedCrop = editState.tools.crop
                let preservedCurves = editState.tools.curves
                var restored = baseline
                restored.crop = preservedCrop
                restored.curves = preservedCurves
                editState.tools = restored
            }
            preGeminiToolsBaseline = nil
            recordUndoSnapshot(previousState: before)
            schedulePreviewRender()
        }
    }

    private func analyzeNeuralColorProfileAsync() {
        guard !isAnalyzingAIColor else { return }
        isAnalyzingAIColor = true
        let sourceCG = cachedOriginalDisplayUIImage.cgImage ?? rawDarkroomBaseCGImage
        let baselineTools = preGeminiToolsBaseline ?? editState.tools

        aiColorAnalysisTask?.cancel()
        aiColorAnalysisTask = Task {
            // 1. Prefer calibrated Gemini Vision Pro Darkroom parameters (Free Tier, exact 15 sliders + HSL)
            if let geminiRecipe = await GeminiService.shared.analyzeDarkroomPhotoEdit(image: sourceCG) {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.cachedGeminiDarkroomRecipe = geminiRecipe
                    self.cachedNeuralColorProfile = nil
                    self.isAnalyzingAIColor = false
                    self.aiColorAnalysisTask = nil
                    guard self.editState.isAIEnhanced else { return }
                    let preservedCrop = self.editState.tools.crop
                    let preservedCurves = self.editState.tools.curves
                    var updated = geminiRecipe.apply(to: baselineTools, intensity: self.editState.aiEnhanceIntensity)
                    updated.crop = preservedCrop
                    updated.curves = preservedCurves
                    self.editState.tools = updated
                    self.hasSavedNewEnhancement = false
                    self.fullResNeedsRefresh = true
                    self.cachedShareURL = nil
                    self.schedulePreviewRender()
                    self.viewModel?.haptics.triggerLight()
                    self.showPhotoQRToast(geminiRecipe.summaryVI, neutralIcon: true)
                }
                return
            }

            // 2. Seamless offline / no-key fallback to local NeuralAdaptiveColorEngine
            guard !Task.isCancelled else { return }
            let localProfile = await Task.detached(priority: .userInitiated) {
                NeuralAdaptiveColorEngine.shared.analyze(cgImage: sourceCG)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.cachedNeuralColorProfile = localProfile
                self.isAnalyzingAIColor = false
                self.aiColorAnalysisTask = nil
                if self.editState.isAIEnhanced {
                    self.schedulePreviewRender()
                }
            }
        }
    }

    private func resetToOriginalPhoto() {
        cancelAIBrushEdit()
        aiColorAnalysisTask?.cancel()
        aiColorAnalysisTask = nil
        isAnalyzingAIColor = false
        preGeminiToolsBaseline = nil
        let before = editState
        let beforePatches = aiEditPatches
        let hadPatches = !aiEditPatches.isEmpty
        editState = PhotoDarkroomEditState(
            presetRawValue: FilmPreset.standard.rawValue,
            filmIntensity: 1.0,
            isAIEnhanced: false,
            effects: .neutral,
            tools: .neutral
        )
        aiEditPatches.removeAll()
        aiBrushStrokes.removeAll()
        aiEditPromptText = ""
        activeAIColorParams = nil
        recordUndoSnapshot(previousState: before, previousPatches: beforePatches)
        isPeekingOriginal = false
        isSplitCompareMode = false
        currentFullResCGImage = rawDarkroomBaseCGImage
        fullResNeedsRefresh = false
        cachedDisplayUIImage = cachedOriginalDisplayUIImage
        cachedFullResUIImage = cachedOriginalDisplayUIImage
        cachedShareURL = nil
        hasSavedNewEnhancement = false
        clearStillPhotoQROverlay(resetScanCache: true)
        if hadPatches {
            rebuildCoordinatorBaseAndRenderPreview()
        }
        refreshHistogramAsync(for: cachedMiniMapUIImage.cgImage ?? cachedOriginalDisplayUIImage.cgImage ?? item.originalImage)
    }

    nonisolated private static func makeDownsampledCG(_ cgImage: CGImage, maxSide: Int) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 8, h >= 8 else { return nil }
        let longest = max(w, h)
        if longest <= maxSide { return cgImage }
        let scale = Double(maxSide) / Double(longest)
        let tw = max(8, Int((Double(w) * scale).rounded()))
        let th = max(8, Int((Double(h) * scale).rounded()))
        let cs = NativeAISharpenBridge.preferredRGBColorSpace(for: cgImage)
        guard let ctx = CGContext(
            data: nil,
            width: tw,
            height: th,
            bitsPerComponent: 8,
            bytesPerRow: tw * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: tw, height: th))
        return ctx.makeImage()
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
            let ext: String
            if saveFormat == .dng {
                ext = "dng"
            } else {
                ext = RAWCaptureCapabilityEngine.detectCompanionImageType(data: data).fileExtension
            }
            let url = tempDir.appendingPathComponent("AlignAI_Original_\(itemID.uuidString).\(ext)")
            if (try? data.write(to: url, options: .atomic)) != nil {
                return url
            }
        }
        let isLegacyJPEG = (saveFormat == .jpeg)
        let ext = isLegacyJPEG ? "jpg" : "heic"
        let utType = isLegacyJPEG ? UTType.jpeg : UTType.heic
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
                        .stroke(Color.white.opacity(0.92), lineWidth: 1.5)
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

    private static func mapWatermarkLogoOption(_ style: WatermarkLogoStyle) -> PhotoFrameLogoOption {
        switch style {
        case .alignStudio: return .alignStudio
        case .appleIcon: return .appleIcon
        case .aperturePro: return .aperturePro
        case .customImage: return .customImage
        case .none: return .none
        }
    }

    private func handleHeroCanvasTap(at location: CGPoint, in size: CGSize) {
        let now = CACurrentMediaTime()
        let withinWindow = (now - touchTracker.lastTapTime) <= 0.50
        let withinRadius: Bool = {
            guard let prev = touchTracker.lastTapLocation else { return false }
            return hypot(location.x - prev.x, location.y - prev.y) <= 72.0
        }()

        touchTracker.pendingDoubleTapTask?.cancel()
        touchTracker.pendingDoubleTapTask = nil

        if withinWindow && withinRadius {
            touchTracker.tapCount += 1
        } else {
            touchTracker.tapCount = 1
        }
        touchTracker.lastTapTime = now
        touchTracker.lastTapLocation = location

        let fiveTapAllowed = !isEditDrawerOpen
            && !isSplitCompareMode
            && !isActivelyCropping
            && liftedTarget == nil

        switch touchTracker.tapCount {
        case 1:
            break
        case 2:
            if !fiveTapAllowed {
                touchTracker.cancelPendingMultiTap()
                handleDoubleTap(at: location, in: size)
            } else {
                touchTracker.pendingDoubleTapTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 340_000_000)
                    guard !Task.isCancelled else { return }
                    touchTracker.cancelPendingMultiTap()
                    handleDoubleTap(at: location, in: size)
                }
            }
        case 3, 4:
            guard fiveTapAllowed else {
                touchTracker.cancelPendingMultiTap()
                return
            }
            let remaining = 5 - touchTracker.tapCount
            UISelectionFeedbackGenerator().selectionChanged()
            showPhotoQRToast("Chạm thêm \(remaining) lần để bật/tắt Khung Master")
        default:
            touchTracker.cancelPendingMultiTap()
            guard fiveTapAllowed else { return }
            toggleMasterFrameViaFiveTap()
        }
    }

    private func toggleMasterFrameViaFiveTap() {
        if item.saveFormat == .dng {
            viewModel?.haptics.triggerError()
            showPhotoQRToast("Ảnh RAW DNG không hỗ trợ gắn Khung Master")
            return
        }

        let before = editState
        let turningOn = !editState.effects.frameStyle.usesMasterWatermark
        if turningOn {
            let targetStyle: PhotoFrameStyle = (viewModel?.masterWatermarkTheme == .black) ? .studioBlack : .leicaWhite
            editState.effects.frameStyle = targetStyle
            if let vm = viewModel {
                editState.effects.frameLogo = Self.mapWatermarkLogoOption(vm.masterWatermarkLogoStyle)
            }
        } else {
            editState.effects.frameStyle = .off
        }

        recordUndoSnapshot(previousState: before)
        hasSavedNewEnhancement = false
        fullResNeedsRefresh = true
        cachedShareURL = nil
        schedulePreviewRender()

        let impact = UIImpactFeedbackGenerator(style: .medium)
        impact.prepare()
        impact.impactOccurred()
        showPhotoQRToast(turningOn ? "Đã bật Khung Master" : "Đã tắt Khung Master")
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

        let displayCG: CGImage = displayedImage.cgImage ?? currentFullResCGImage
        let fullResCG: CGImage = (fullResNeedsRefresh || hasModifiedSinceOpen)
            ? displayCG
            : currentFullResCGImage

        photoQRScanTask?.cancel()
        qrPressTouchPoint = viewportPoint
        isHoldingLiftFinger = true
        withAnimation(.easeInOut(duration: 0.14)) {
            isScanningPhotoQR = true
        }
        viewModel?.haptics.triggerLight()

        let sessionCache = liftSessionCache
        let ocrCache = textSessionCache
        let canFallbackPeekOriginal = (item.saveFormat != .dng)
            && (zoomScale <= 1.05)
            && (hasModifiedSinceOpen || hasAppliedAISharpen || item.originalImage !== item.processedImage)

        photoQRScanTask = Task {
            let result: (outcome: StillPhotoInteractiveLiftEngine.Outcome, fallbackTextDoc: StillPhotoTextDocument?) = await Task.detached(priority: .userInitiated) {
                let liftOutcome = StillPhotoInteractiveLiftEngine.analyzeAndLift(
                    displayCG: displayCG,
                    fullResCG: fullResCG,
                    normalizedTouchPoint: normPoint,
                    sessionCache: sessionCache
                )
                if liftOutcome.liftedTarget != nil {
                    return (liftOutcome, nil)
                }
                // Fast zero-heap C++20 text-stroke check (< 0.25ms): if user long-pressed directly on text,
                // seamlessly fall back into 120 FPS Vietnamese + English Text Selection Mode!
                if StillPhotoTextRecognitionEngine.hasLikelyTextNearTouch(
                    displayCG: displayCG,
                    normalizedTouchPoint: normPoint
                ) {
                    let doc = StillPhotoTextRecognitionEngine.recognizeDocument(
                        displayCG: displayCG,
                        fullResCG: fullResCG,
                        sessionCache: ocrCache
                    )
                    if !doc.isEmpty, doc.wordIndex(nearestTo: normPoint, maxDistance: 0.14) != nil {
                        return (liftOutcome, doc)
                    }
                }
                return (liftOutcome, nil)
            }.value

            guard !Task.isCancelled else { return }

            await MainActor.run {
                withAnimation(.easeOut(duration: 0.14)) {
                    isScanningPhotoQR = false
                }
                photoQRCodes = result.outcome.allQRCodes

                if let target = result.outcome.liftedTarget {
                    if !touchTracker.isTouchDown {
                        isHoldingLiftFinger = false
                    }
                    viewModel?.haptics.triggerSuccess()
                    liftedTarget = target
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                        activePhotoQR = target.linkedQR
                    }
                } else if let textDoc = result.fallbackTextDoc {
                    isHoldingLiftFinger = false
                    dismissLiftedTarget()
                    recognizedTextDocument = textDoc
                    if let wordIdx = textDoc.wordIndex(nearestTo: normPoint, maxDistance: 0.14) {
                        textSelectionRange = textDoc.lineSelectionRange(containingWordIndex: wordIdx)
                    } else {
                        textSelectionRange = nil
                    }
                    viewModel?.haptics.triggerSuccess()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        isTextSelectionMode = true
                    }
                    showPhotoQRToast("Đã nhận diện \(textDoc.lines.count) dòng chữ · Kéo để chọn")
                } else if canFallbackPeekOriginal && touchTracker.isTouchDown {
                    isHoldingLiftFinger = false
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isPeekingOriginal = true
                    }
                } else {
                    isHoldingLiftFinger = false
                    dismissLiftedTarget()
                    showPhotoQRToast("Nhấn giữ lên mã QR, vật thể hoặc chữ để chọn")
                }
            }
        }
    }

    private func selectStillPhotoQR(_ code: DetectedQRCode) {
        let displayCG: CGImage = cachedDisplayUIImage.cgImage ?? currentFullResCGImage
        let sessionCache = liftSessionCache
        photoQRScanTask?.cancel()
        isHoldingLiftFinger = false
        viewModel?.haptics.triggerSuccess()

        // 0ms cache hit when switching back to a QR already lifted in this photo
        if let cachedTarget = sessionCache.cachedQRTarget(forRawValue: code.rawValue) {
            liftedTarget = cachedTarget
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                activePhotoQR = code
            }
            return
        }

        photoQRScanTask = Task {
            let lifted: StillPhotoLiftTarget? = await Task.detached(priority: .userInitiated) {
                StillPhotoInteractiveLiftEngine.buildQRLiftTarget(
                    fromDisplayCG: displayCG,
                    qr: code,
                    touchPoint: CGPoint(x: code.normalizedBoundingBox.midX, y: code.normalizedBoundingBox.midY),
                    sessionCache: sessionCache
                )
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                liftedTarget = lifted
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    activePhotoQR = code
                }
            }
        }
    }

    private func dismissLiftedTarget() {
        withAnimation(.easeOut(duration: 0.22)) {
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
        let cutout = target.cutoutImage
        viewModel?.haptics.triggerSuccess()
        Task {
            let pngData = await Task.detached(priority: .userInitiated) { cutout.pngData() }.value
            await MainActor.run {
                if let pngData {
                    UIPasteboard.general.setData(pngData, forPasteboardType: UTType.png.identifier)
                } else {
                    UIPasteboard.general.image = cutout
                }
                showPhotoQRToast("Đã sao chép vật thể tách nền PNG")
            }
        }
    }

    private func saveLiftedSubjectPNGToPhotos(_ target: StillPhotoLiftTarget) {
        let cutout = target.cutoutImage
        Task { @MainActor in
            let pngData = await Task.detached(priority: .userInitiated) { cutout.pngData() }.value
            guard let pngData else {
                showPhotoQRToast("Không thể xuất ảnh tách nền PNG")
                return
            }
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
        let cutout = target.cutoutImage
        Task {
            let writtenURL: URL? = await Task.detached(priority: .userInitiated) {
                guard let pngData = cutout.pngData() else { return nil }
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("AlignAI-Cutout-\(UUID().uuidString.prefix(8)).png")
                do {
                    try pngData.write(to: url, options: .atomic)
                    return url
                } catch {
                    return nil
                }
            }.value
            await MainActor.run {
                if let url = writtenURL {
                    liftedSubjectShareURL = url
                    isShowingLiftedSubjectShareSheet = true
                } else {
                    showPhotoQRToast("Không thể chuẩn bị tệp chia sẻ")
                }
            }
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
            liftSessionCache.clearAll()
            photoQRCodes = []
            exitTextSelectionMode(resetCache: true)
        }
    }

    // MARK: - 6B. Hybrid Vietnamese + English Still-Photo Text Recognition & Copy Actions
    private func activateTextSelectionMode(preselectNearNormalizedPoint: CGPoint?) {
        dismissLiftedTarget()
        photoTextScanTask?.cancel()

        let displayCG: CGImage = cachedDisplayUIImage.cgImage ?? currentFullResCGImage
        let fullResCG: CGImage = (fullResNeedsRefresh || hasModifiedSinceOpen)
            ? displayCG
            : currentFullResCGImage
        let fingerprint = StillPhotoTextRecognitionEngine.imageFingerprint(displayCG: displayCG, fullResCG: fullResCG)

        // Instant 0ms cache hit if this exact photo state was already scanned
        if let cached = textSessionCache.document(for: fingerprint) {
            guard !cached.isEmpty else {
                showPhotoQRToast("Không tìm thấy văn bản trong ảnh")
                return
            }
            recognizedTextDocument = cached
            if let pt = preselectNearNormalizedPoint,
               let wordIdx = cached.wordIndex(nearestTo: pt, maxDistance: 0.14) {
                textSelectionRange = cached.lineSelectionRange(containingWordIndex: wordIdx)
            } else {
                textSelectionRange = nil
            }
            viewModel?.haptics.triggerSuccess()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                isTextSelectionMode = true
            }
            return
        }

        viewModel?.haptics.triggerLight()
        isScanningPhotoText = true
        let ocrCache = textSessionCache

        photoTextScanTask = Task {
            let doc = await Task.detached(priority: .userInitiated) {
                StillPhotoTextRecognitionEngine.recognizeDocument(
                    displayCG: displayCG,
                    fullResCG: fullResCG,
                    sessionCache: ocrCache
                )
            }.value

            guard !Task.isCancelled else { return }

            await MainActor.run {
                isScanningPhotoText = false
                guard !doc.isEmpty else {
                    showPhotoQRToast("Không tìm thấy văn bản trong ảnh")
                    return
                }
                recognizedTextDocument = doc
                if let pt = preselectNearNormalizedPoint,
                   let wordIdx = doc.wordIndex(nearestTo: pt, maxDistance: 0.14) {
                    textSelectionRange = doc.lineSelectionRange(containingWordIndex: wordIdx)
                } else {
                    textSelectionRange = nil
                }
                viewModel?.haptics.triggerSuccess()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                    isTextSelectionMode = true
                }
                showPhotoQRToast("Đã nhận diện \(doc.lines.count) dòng chữ · Chạm hoặc kéo để chọn")
            }
        }
    }

    private func exitTextSelectionMode(resetCache: Bool) {
        photoTextScanTask?.cancel()
        isScanningPhotoText = false
        touchTracker.resetTextDragLocks()
        withAnimation(.easeOut(duration: 0.20)) {
            isTextSelectionMode = false
            textSelectionRange = nil
        }
        isShowingTextInspectorSheet = false
        activeSmartEntityContactDraft = nil
        activeSmartEntityCalendarDraft = nil
        if resetCache {
            recognizedTextDocument = nil
            textSessionCache.invalidate()
        }
    }

    private func copySelectedPhotoText() {
        guard let doc = recognizedTextDocument, let range = textSelectionRange else {
            copyAllPhotoText()
            return
        }
        let text = doc.selectedText(for: range)
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        viewModel?.haptics.triggerSuccess()
        showPhotoQRToast("Đã sao chép \(range.wordCount) từ")
    }

    private func copyAllPhotoText() {
        guard let doc = recognizedTextDocument, !doc.fullText.isEmpty else { return }
        UIPasteboard.general.string = doc.fullText
        viewModel?.haptics.triggerSuccess()
        showPhotoQRToast("Đã sao chép toàn bộ \(doc.lines.count) dòng chữ")
    }

    private func toggleSelectAllPhotoText() {
        guard let doc = recognizedTextDocument, let fullRange = doc.fullSelectionRange() else { return }
        viewModel?.haptics.triggerSelectionChange()
        if textSelectionRange == fullRange {
            textSelectionRange = nil
        } else {
            textSelectionRange = fullRange
        }
    }

    private func performSmartTextEntityAction(_ action: StillPhotoSmartEntityAction) {
        StillPhotoSmartEntityExecutor.execute(
            action,
            onPresentContact: { draft in
                activeSmartEntityContactDraft = draft
            },
            onPresentCalendar: { draft in
                activeSmartEntityCalendarDraft = draft
            },
            onFeedback: { isSuccess, toast in
                if isSuccess {
                    viewModel?.haptics.triggerSuccess()
                } else {
                    viewModel?.haptics.triggerSelectionChange()
                }
                if let toast, !toast.isEmpty {
                    showPhotoQRToast(toast)
                }
            }
        )
    }

    private var sharpeningIDsPublisher: AnyPublisher<Set<UUID>, Never> {
        if let vm = viewModel {
            return vm.$sharpeningPhotoIDs.eraseToAnyPublisher()
        }
        return Empty(completeImmediately: false).eraseToAnyPublisher()
    }

    private var sharpenedResultsPublisher: AnyPublisher<[UUID: AISharpenPhotoResult], Never> {
        if let vm = viewModel {
            return vm.$sharpenedPhotosByID.eraseToAnyPublisher()
        }
        return Empty(completeImmediately: false).eraseToAnyPublisher()
    }

    private func handleIncomingAISharpenResult(_ result: AISharpenPhotoResult) {
        guard result.photoID == item.id else { return }
        guard !hasAppliedAISharpen && !isPlayingOpticalSharpenReveal else { return }
        guard item.saveFormat != .dng else { return }

        // Check actual displayed @State CGImage (NOT `item.processedImage`, which CameraMainView
        // may already have swapped to `updatedItem` on the same MainActor tick before onReceive ran!).
        if currentFullResCGImage === result.sharpenedImage {
            appliedAISharpenResult = result
            hasAppliedAISharpen = true
            isAISharpeningActive = false
            return
        }

        // Never overwrite manual Darkroom edits if user already started editing the original photo.
        guard !hasModifiedSinceOpen && !isEditDrawerOpen else { return }

        isAISharpeningActive = false
        pendingRevealSharpenResult = result
        isPlayingOpticalSharpenReveal = true
    }

    private func commitSharpenedPhotoAfterReveal(_ result: AISharpenPhotoResult, showToast: Bool) {
        appliedAISharpenResult = result
        hasAppliedAISharpen = true
        isAISharpeningActive = false
        currentFullResCGImage = result.sharpenedImage
        cachedDisplayUIImage = result.sharpenedDisplayUIImage
        cachedFullResUIImage = (zoomScale > 2.2) ? UIImage(cgImage: result.sharpenedImage) : result.sharpenedDisplayUIImage
        cachedMiniMapUIImage = result.sharpenedMiniMapUIImage
        fullResNeedsRefresh = false
        cachedShareURL = nil
        isPlayingOpticalSharpenReveal = false
        pendingRevealSharpenResult = nil

        if item.appliedPreset == .standard && aiEditPatches.isEmpty {
            coordinator.updateBaseSourceImage(result.sharpenedImage) {}
        }

        refreshHistogramAsync(for: cachedMiniMapUIImage.cgImage ?? result.sharpenedImage)
        if showToast {
            viewModel?.haptics.triggerLight()
            showPhotoQRToast("Đã làm nét ảnh", neutralIcon: true)
        }
    }

    // MARK: - Darkroom AI Brush Erase & Prompt Edit Pipeline ("Sửa AI")

    private func runAIBrushEdit() {
        guard !isRunningAIBrushEdit else { return }
        let strokesSnapshot = aiBrushStrokes
        guard strokesSnapshot.contains(where: { !$0.isEraser && !$0.points.isEmpty }) else { return }

        let promptSnapshot = aiEditPromptText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isErase = promptSnapshot.isEmpty
        let isEraseLike = isErase || Self.looksLikeErasePrompt(promptSnapshot)
        let rawBaseCG = rawDarkroomBaseCGImage
        let existingPatches = aiEditPatches
        let previewState = currentAIEditPreviewState()
        let meta = renderMetadata
        let usesLocalNeural = previewState.isAIEnhanced && cachedGeminiDarkroomRecipe == nil
        let neuralProfile = usesLocalNeural ? cachedNeuralColorProfile : nil
        let aiParams: AIColorParameters? = (usesLocalNeural && neuralProfile == nil)
            ? (activeAIColorParams ?? item.sceneType.aiFullColorParameters)
            : nil
        let customLogo = viewModel?.masterWatermarkCustomLogoImage

        aiBrushEditTask?.cancel()
        isRunningAIBrushEdit = true
        isAdjustingAIBrushSize = false
        pendingCommitAIPatch = nil
        pendingCommitAIIsErase = isErase
        activeMaskDustTargetCG = nil

        aiBrushEditTask = Task {
            do {
                // Step 1 (Fast ~6ms off-main): Prepare 1080px toned display proxy + rasterized mask so
                // C++20 Dust-to-Focus waiting particles start strictly inside the painted region immediately!
                let dustPrep = await Task.detached(priority: .userInitiated) { () -> (origProxy: CGImage, untonedProxy: CGImage, maskAlpha: Data, w: Int, h: Int)? in
                    let baseProxy = Self.makeDownsampledCG(rawBaseCG, maxSide: 1080) ?? rawBaseCG
                    let untonedPatched = existingPatches.isEmpty
                        ? baseProxy
                        : NativeAIEditCompositorBridge.applyPatches(existingPatches, onto: baseProxy)
                    let tonedOrig = PhotoDarkroomRenderEngine.shared.render(
                        cgImage: untonedPatched,
                        state: previewState,
                        metadata: meta,
                        isInteractiveProxy: true,
                        applyGeometryCrop: false,
                        applyFramesAndDate: false,
                        aiColorParams: aiParams,
                        neuralColorProfile: neuralProfile,
                        customWatermarkLogo: customLogo
                    )
                    guard let alpha = NativeAIEditCompositorBridge.rasterizeMaskAlpha(
                        strokes: strokesSnapshot,
                        width: tonedOrig.width,
                        height: tonedOrig.height
                    ) else { return nil }
                    return (tonedOrig, untonedPatched, alpha, tonedOrig.width, tonedOrig.height)
                }.value

                try Task.checkCancellation()
                guard let dustPrep else {
                    throw AIImageEditGatewayError.encodingFailed
                }

                await MainActor.run {
                    self.activeMaskDustID = UUID()
                    self.activeMaskDustOrigCG = dustPrep.origProxy
                    self.activeMaskDustAlpha = dustPrep.maskAlpha
                    self.activeMaskDustWidth = dustPrep.w
                    self.activeMaskDustHeight = dustPrep.h
                    self.activeMaskDustTargetCG = nil
                }

                // Step 2 (Background): Build full-res base with prior patches + Context-Aware Smart Crop
                let prepared = await Task.detached(priority: .userInitiated) { () -> (fullBaseSize: CGSize, job: NativeAIEditCompositorBridge.PreparedBrushEditJob)? in
                    let fullBase = existingPatches.isEmpty
                        ? rawBaseCG
                        : NativeAIEditCompositorBridge.applyPatches(existingPatches, onto: rawBaseCG)
                    guard let job = NativeAIEditCompositorBridge.prepareSmartCropJob(
                        sourceImage: fullBase,
                        strokes: strokesSnapshot,
                        maxAISide: 1024
                    ) else { return nil }
                    return (CGSize(width: fullBase.width, height: fullBase.height), job)
                }.value

                try Task.checkCancellation()
                guard let prepared else {
                    throw AIImageEditGatewayError.encodingFailed
                }

                // Step 3 (Fast ~1.2s Vision Mask Grounding): Identify the exact object & background inside the
                // painted red guide so single-image instruction editors (FLUX.1 Kontext Pro, MAI 2.7, Gemini)
                // know EXACTLY what to erase/edit instead of ignoring a separate black-and-white mask PNG!
                let visionInstruction = await AIImageEditGateway.shared.describeMaskedEditInstruction(
                    redOverlayGuide: prepared.job.sendVisionGuideCG,
                    userPrompt: isErase ? nil : promptSnapshot
                )
                try Task.checkCancellation()
                if let visionInstruction {
                    CameraLogger.info("AIBrushEdit Vision grounding: \(visionInstruction)", category: .ai)
                } else {
                    CameraLogger.warning("AIBrushEdit Vision grounding unavailable; using direct harmonic/visual fallback", category: .ai)
                }

                // Helper to run C++20 5-Layer Registration + ZNCC Gate + Anti-No-Op Verification off-main
                let runCompositeAndVerify: (AIImageEditResponse) async -> (patch: PhotoAIEditPatch, tonedTargetProxy: CGImage, diag: NAECDiagnosticsC, metrics: NAECInsideMaskMetricsC)? = { resp in
                    await Task.detached(priority: .userInitiated) { () -> (patch: PhotoAIEditPatch, tonedTargetProxy: CGImage, diag: NAECDiagnosticsC, metrics: NAECInsideMaskMetricsC)? in
                        guard let comp = NativeAIEditCompositorBridge.alignAndCompositePatch(
                            job: prepared.job,
                            aiReturnedImage: resp.image,
                            isEraseMode: isEraseLike
                        ) else { return nil }

                        let metrics = NativeAIEditCompositorBridge.measureInsideMaskChange(
                            job: prepared.job,
                            compositedPatch: comp.patchImage
                        ) ?? NAECInsideMaskMetricsC.zero

                        let patch = PhotoAIEditPatch(
                            cropRectPx: prepared.job.plan.cropRectPx,
                            targetPhotoSize: prepared.fullBaseSize,
                            patchImage: comp.patchImage,
                            promptSummary: isErase ? "Xóa vật thể" : promptSnapshot,
                            modelUsed: "\(resp.provider.shortBadge)/\(resp.modelUsed)",
                            ringNCC: comp.diagnostics.ringNCC
                        )

                        let untonedTarget = NativeAIEditCompositorBridge.applyPatches([patch], onto: dustPrep.untonedProxy)
                        let tonedTarget = PhotoDarkroomRenderEngine.shared.render(
                            cgImage: untonedTarget,
                            state: previewState,
                            metadata: meta,
                            isInteractiveProxy: true,
                            applyGeometryCrop: false,
                            applyFramesAndDate: false,
                            aiColorParams: aiParams,
                            neuralColorProfile: neuralProfile,
                            customWatermarkLogo: customLogo
                        )
                        return (patch, tonedTarget, comp.diagnostics, metrics)
                    }.value
                }

                var finalResp: AIImageEditResponse? = nil
                var finalOutcome: (patch: PhotoAIEditPatch, tonedTargetProxy: CGImage, diag: NAECDiagnosticsC, metrics: NAECInsideMaskMetricsC)? = nil
                var passLabel = "Pass1-Clean"

                // Step 4A (Pass 1 — Best Structural Geometry): Single clean image + Vision-grounded plain-English prompt.
                // Skipped directly to Pass 2 if Erase mode has no Vision description (prevents blind no-op calls!).
                let shouldRunPass1 = (visionInstruction != nil) || !isEraseLike
                if shouldRunPass1 {
                    let pass1Task: AIImageEditTaskKind = isErase
                        ? .brushErase(visionInstruction: visionInstruction)
                        : .brushPromptEdit(instruction: promptSnapshot, visionInstruction: visionInstruction)
                    // Send ONLY 1 clean image when Vision grounded the instruction; only attach visual red-overlay
                    // guide as fallback when a prompt-edit has no Vision grounding.
                    let pass1Guide: CGImage? = (!isEraseLike && visionInstruction == nil) ? prepared.job.sendVisionGuideCG : nil
                    let resp1 = try await AIImageEditGateway.shared.executeImageEdit(
                        cleanImage: prepared.job.sendCleanCropCG,
                        maskGuideImage: pass1Guide,
                        task: pass1Task,
                        preferredWidth: Int(prepared.job.plan.sendW),
                        preferredHeight: Int(prepared.job.plan.sendH)
                    )
                    try Task.checkCancellation()

                    if let out1 = await runCompositeAndVerify(resp1) {
                        try Task.checkCancellation()
                        let gateOK = (out1.diag.passedGate == 1)
                        let eraseChangedOK = (!isEraseLike || out1.metrics.didNotErase == 0)
                        if gateOK && eraseChangedOK {
                            finalResp = resp1
                            finalOutcome = out1
                        } else {
                            CameraLogger.warning(
                                "AIBrushEdit Pass1 rejected [\(resp1.provider.shortBadge)/\(resp1.modelUsed)] gate=\(out1.diag.passedGate) ringNCC=\(String(format: "%.3f", out1.diag.ringNCC)) didNotErase=\(out1.metrics.didNotErase) inNCC=\(String(format: "%.3f", out1.metrics.insideNCC)) p90=\(String(format: "%.3f", out1.metrics.insideP90Diff))",
                                category: .ai
                            )
                            if !isEraseLike {
                                if !gateOK {
                                    throw AIImageEditGatewayError.alignmentGateRejected(ringNCC: out1.diag.ringNCC)
                                }
                            }
                        }
                    }
                }

                // Step 4B (Pass 2 — GUARANTEED Physical Erase via C++20 Harmonic Pre-Fill + AI Texture Restore):
                // Fires automatically for Erase when Pass 1 was skipped, failed ZNCC gate, or returned an un-erased no-op!
                if finalOutcome == nil && isEraseLike {
                    passLabel = "Pass2-HarmonicPrefill"
                    let resp2 = try await AIImageEditGateway.shared.executeImageEdit(
                        cleanImage: prepared.job.sendPrefilledEraseCG,
                        maskGuideImage: nil,
                        task: .brushErasePrefilledRestore(visionInstruction: visionInstruction),
                        preferredWidth: Int(prepared.job.plan.sendW),
                        preferredHeight: Int(prepared.job.plan.sendH)
                    )
                    try Task.checkCancellation()

                    guard let out2 = await runCompositeAndVerify(resp2) else {
                        throw AIImageEditGatewayError.encodingFailed
                    }
                    try Task.checkCancellation()

                    guard out2.diag.passedGate == 1 else {
                        CameraLogger.warning(
                            "AIBrushEdit Pass2 gate rejected [\(resp2.provider.shortBadge)/\(resp2.modelUsed)] ringNCC=\(String(format: "%.3f", out2.diag.ringNCC))",
                            category: .ai
                        )
                        throw AIImageEditGatewayError.alignmentGateRejected(ringNCC: out2.diag.ringNCC)
                    }
                    guard out2.metrics.didNotErase == 0 else {
                        CameraLogger.warning(
                            "AIBrushEdit Pass2 no-op rejected [\(resp2.provider.shortBadge)/\(resp2.modelUsed)] inNCC=\(String(format: "%.3f", out2.metrics.insideNCC)) p90=\(String(format: "%.3f", out2.metrics.insideP90Diff))",
                            category: .ai
                        )
                        throw AIImageEditGatewayError.eraseNoOpRejected
                    }
                    finalResp = resp2
                    finalOutcome = out2
                }

                guard let aiResp = finalResp, let outcome = finalOutcome else {
                    throw AIImageEditGatewayError.encodingFailed
                }

                CameraLogger.success(
                    "AIBrushEdit \(passLabel) OK [\(aiResp.provider.shortBadge)/\(aiResp.modelUsed)] · \(aiResp.elapsedMs)ms · ringNCC=\(String(format: "%.3f", outcome.diag.ringNCC)) · inNCC=\(String(format: "%.3f", outcome.metrics.insideNCC)) · p90=\(String(format: "%.3f", outcome.metrics.insideP90Diff)) · shift=(\(String(format: "%.1f", outcome.diag.shiftX)),\(String(format: "%.1f", outcome.diag.shiftY))) · scale=(\(String(format: "%.3f", outcome.diag.scaleX)),\(String(format: "%.3f", outcome.diag.scaleY))) · cpp=\(String(format: "%.1fms", outcome.diag.elapsedMs))",
                    category: .ai
                )

                // Step 5 (MainActor): Feed target into MaskDustRevealView -> triggers 0.85s Rim-Inward Dust-to-Focus Dissolve!
                await MainActor.run {
                    guard self.isRunningAIBrushEdit else { return }
                    self.pendingCommitAIPatch = outcome.patch
                    self.activeMaskDustTargetCG = outcome.tonedTargetProxy
                }
            } catch {
                await MainActor.run {
                    let wasCancelled = (error is CancellationError) || {
                        if case AIImageEditGatewayError.cancelled = error { return true }
                        return false
                    }()
                    self.clearMaskDustOverlay()
                    self.isRunningAIBrushEdit = false
                    self.pendingCommitAIPatch = nil
                    self.aiBrushEditTask = nil
                    if !wasCancelled {
                        self.viewModel?.haptics.triggerError()
                        self.showPhotoQRToast(error.localizedDescription, neutralIcon: false)
                    }
                }
            }
        }
    }

    nonisolated private static func looksLikeErasePrompt(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return true }
        let eraseKeywords = [
            "xóa", "xoá", "xoa ", "bỏ ", "loại bỏ", "dọn ", "làm sạch",
            "remove", "erase", "delete", "clean up", "get rid", "clear out"
        ]
        return eraseKeywords.contains(where: { lower.contains($0) })
    }

    private func cancelAIBrushEdit() {
        aiBrushEditTask?.cancel()
        aiBrushEditTask = nil
        isRunningAIBrushEdit = false
        pendingCommitAIPatch = nil
        clearMaskDustOverlay()
    }

    private func commitAIBrushEditAfterDissolve() {
        guard let patch = pendingCommitAIPatch else {
            clearMaskDustOverlay()
            isRunningAIBrushEdit = false
            aiBrushEditTask = nil
            return
        }
        let isErase = pendingCommitAIIsErase
        let previousPatches = aiEditPatches

        aiEditPatches.append(patch)
        recordUndoSnapshot(previousState: editState, previousPatches: previousPatches)
        pendingCommitAIPatch = nil
        aiBrushStrokes.removeAll()
        aiEditPromptText = ""
        hasSavedNewEnhancement = false
        fullResNeedsRefresh = true
        cachedShareURL = nil
        isRunningAIBrushEdit = false
        aiBrushEditTask = nil

        // Immediately sync BOTH proxy & zoomed full-res display image from the resolved frame so removing
        // MaskDustRevealView NEVER snaps back to a stale pre-edit full-res image when zoomed in (> 2.2x)!
        if let resolvedCG = activeMaskDustTargetCG {
            let ui = UIImage(cgImage: resolvedCG)
            cachedDisplayUIImage = ui
            cachedFullResUIImage = ui
        }
        clearMaskDustOverlay()
        rebuildCoordinatorBaseAndRenderPreview()

        viewModel?.haptics.triggerLight()
        showPhotoQRToast(isErase ? "Đã xóa vật thể" : "Đã sửa ảnh AI", neutralIcon: true)
    }

    private func clearMaskDustOverlay() {
        activeMaskDustOrigCG = nil
        activeMaskDustAlpha = nil
        activeMaskDustWidth = 0
        activeMaskDustHeight = 0
        activeMaskDustTargetCG = nil
    }

    private func showPhotoQRToast(_ message: String, neutralIcon: Bool = false) {
        photoQRToastTask?.cancel()
        isSharpenToastNeutralIcon = neutralIcon
        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
            photoQRToastMessage = message
        }
        let durationNs: UInt64 = neutralIcon ? 2_200_000_000 : 3_600_000_000
        photoQRToastTask = Task {
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.20)) {
                    if photoQRToastMessage == message {
                        photoQRToastMessage = nil
                        isSharpenToastNeutralIcon = false
                    }
                }
            }
        }
    }
}

// MARK: - Zero-Diff Non-Observing Touch State & Per-Photo Lift Cache
private final class PhotoHeroTouchTracker {
    var isTouchDown: Bool = false
    var touchDownLocation: CGPoint? = nil
    var isDraggingTextSelection: Bool = false
    var activeParentDragStartLocation: CGPoint? = nil
    var isCurrentParentDragLockedOut: Bool = false
    var twoFingerBasePanOffset: CGSize? = nil

    // Multi-tap state machine (disambiguates 2-tap Zoom vs 5-tap Master Frame with 0 SwiftUI diffs)
    var tapCount: Int = 0
    var lastTapTime: CFTimeInterval = 0
    var lastTapLocation: CGPoint? = nil
    var pendingDoubleTapTask: Task<Void, Never>? = nil

    deinit {
        pendingDoubleTapTask?.cancel()
    }

    func cancelPendingMultiTap() {
        pendingDoubleTapTask?.cancel()
        pendingDoubleTapTask = nil
        tapCount = 0
        lastTapTime = 0
        lastTapLocation = nil
    }

    func resetTextDragLocks() {
        isDraggingTextSelection = false
        activeParentDragStartLocation = nil
        isCurrentParentDragLockedOut = false
        twoFingerBasePanOffset = nil
    }
}

private final class StillPhotoLiftSessionCache: @unchecked Sendable {
    private let lock = NSLock()
    private var hasCompletedFullFrameQRScan: Bool = false
    private var cachedQRCodes: [DetectedQRCode] = []
    private var cachedQRTargets: [String: StillPhotoLiftTarget] = [:]
    private var cachedQRTargetOrder: [String] = []
    private var cachedMaskProxyCG: CGImage? = nil
    private var cachedMaskObservationAny: AnyObject? = nil
    private var cachedMaskHandler: VNImageRequestHandler? = nil

    func fullFrameQRState() -> (scanned: Bool, codes: [DetectedQRCode]) {
        lock.lock()
        defer { lock.unlock() }
        return (hasCompletedFullFrameQRScan, cachedQRCodes)
    }

    func storeFullFrameQRCodes(_ codes: [DetectedQRCode]) {
        lock.lock()
        hasCompletedFullFrameQRScan = true
        cachedQRCodes = codes
        lock.unlock()
    }

    func updateQRCodes(_ codes: [DetectedQRCode]) {
        lock.lock()
        cachedQRCodes = codes
        lock.unlock()
    }

    func cachedQRTarget(forRawValue rawValue: String) -> StillPhotoLiftTarget? {
        lock.lock()
        defer { lock.unlock() }
        return cachedQRTargets[rawValue]
    }

    func storeQRTarget(_ target: StillPhotoLiftTarget, forRawValue rawValue: String) {
        lock.lock()
        if cachedQRTargets[rawValue] == nil {
            cachedQRTargetOrder.append(rawValue)
            while cachedQRTargetOrder.count > 4 {
                let evicted = cachedQRTargetOrder.removeFirst()
                cachedQRTargets.removeValue(forKey: evicted)
            }
        }
        cachedQRTargets[rawValue] = target
        lock.unlock()
    }

    @available(iOS 17.0, *)
    func cachedForegroundSegmentation() -> (proxyCG: CGImage, observation: VNInstanceMaskObservation, handler: VNImageRequestHandler)? {
        lock.lock()
        defer { lock.unlock() }
        guard let proxy = cachedMaskProxyCG,
              let obs = cachedMaskObservationAny as? VNInstanceMaskObservation,
              let handler = cachedMaskHandler else {
            return nil
        }
        return (proxy, obs, handler)
    }

    @available(iOS 17.0, *)
    func storeForegroundSegmentation(proxyCG: CGImage, observation: VNInstanceMaskObservation, handler: VNImageRequestHandler) {
        lock.lock()
        cachedMaskProxyCG = proxyCG
        cachedMaskObservationAny = observation
        cachedMaskHandler = handler
        lock.unlock()
    }

    func clearAll() {
        lock.lock()
        hasCompletedFullFrameQRScan = false
        cachedQRCodes.removeAll()
        cachedQRTargets.removeAll()
        cachedQRTargetOrder.removeAll()
        cachedMaskProxyCG = nil
        cachedMaskObservationAny = nil
        cachedMaskHandler = nil
        lock.unlock()
    }
}

// MARK: - Unified 3D Subject Lift & Vision + C++20 NEON Sub-Pixel QR Engine (Gallery Only — Zero Live Camera Changes)
private struct StillPhotoLiftTarget: Identifiable, @unchecked Sendable {
    let id = UUID()
    let cutoutImage: UIImage
    let contourImage: UIImage
    let shadowImage: UIImage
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

    /// Single reusable Metal-backed CIContext (eliminates 40–100ms per-press CIContext creation stall; flushed after each lift).
    private static let sharedCIContext: CIContext = {
        let options: [CIContextOption: Any] = [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false,
            .priorityRequestLow: false
        ]
        if let mtlDevice = UnifiedMetalColorEngine.shared.device {
            return CIContext(mtlDevice: mtlDevice, options: options)
        }
        return CIContext(options: options)
    }()

    private static let symbologiesLock = NSLock()
    private static var cachedSymbologies: [VNBarcodeSymbology]? = nil

    static func clearCaches() {
        sharedCIContext.clearCaches()
    }

    static func analyzeAndLift(
        displayCG: CGImage,
        fullResCG: CGImage,
        normalizedTouchPoint: CGPoint,
        sessionCache: StillPhotoLiftSessionCache
    ) -> Outcome {
        return autoreleasepool {
            defer { sharedCIContext.clearCaches() }

            // 1. Fast Cached Pass 1 + C++20 NEON Pre-Screened Pass 2/3/4 QR/Barcode Scan:
            // - Pass 1 runs at most ONCE per photo (~20ms on <= 1440px proxy, 0ms on subsequent presses!)
            // - On non-QR objects (cups, people, pets, sky), C++20 NEON barcode pre-screen (< 0.25ms)
            //   skips expensive Pass 2/3/4 crops completely -> 8x faster non-QR Subject Lift!
            // - When high-frequency barcode texture IS present under thumb, Pass 2/3/4 run on <= 1280px crops.
            let qrScan = scanBarcodesMultiPass(
                displayCG: displayCG,
                fullResCG: fullResCG,
                normalizedTouchPoint: normalizedTouchPoint,
                sessionCache: sessionCache
            )

            // 2. Direct / Nearby QR Hit -> C++20 NEON Sub-Pixel Perspective/Curved Sticker 3D Lift (~2.8% quiet zone)
            if let hitQR = qrScan.hitCode {
                if let cachedTarget = sessionCache.cachedQRTarget(forRawValue: hitQR.rawValue) {
                    return Outcome(allQRCodes: qrScan.allCodes, liftedTarget: cachedTarget)
                }
                if let target = buildQRLiftTarget(
                    fromDisplayCG: displayCG,
                    qr: hitQR,
                    touchPoint: normalizedTouchPoint,
                    sessionCache: sessionCache
                ) {
                    return Outcome(allQRCodes: qrScan.allCodes, liftedTarget: target)
                }
            }

            // 3. Outside QR Region -> Native iOS 17 Vision Foreground Instance Segmentation (Cached per photo!)
            if let subjectTarget = segmentAndLiftForegroundSubject(
                fromDisplayCG: displayCG,
                normalizedTouchPoint: normalizedTouchPoint,
                detectedQRCodes: qrScan.allCodes,
                sessionCache: sessionCache
            ) {
                return Outcome(allQRCodes: qrScan.allCodes, liftedTarget: subjectTarget)
            }

            return Outcome(allQRCodes: qrScan.allCodes, liftedTarget: nil)
        }
    }

    /// Builds a zero-lag 3D lifted QR sticker directly from the pre-decoded <= 1440px display proxy:
    /// 1) Extracts a tiny <= 288px grayscale patch around Vision's 4 perspective corners (~82 KB, zero heap retention)
    /// 2) Calls C++20 NEON `noc_qr_refine_contour_luma` (Scharr sub-pixel snap + RANSAC + curve fit + 2.8% quiet zone)
    /// 3) Pre-bakes exact curved/tilted cutout + feathered bloom contour + soft floating 3D shadow with shared Metal CIContext!
    static func buildQRLiftTarget(
        fromDisplayCG displayCG: CGImage,
        qr: DetectedQRCode,
        touchPoint: CGPoint,
        sessionCache: StillPhotoLiftSessionCache? = nil
    ) -> StillPhotoLiftTarget? {
        return autoreleasepool {
            defer { sharedCIContext.clearCaches() }
            let initialQuad = qr.normalizedQuad ?? QRNormalizedQuad(rect: qr.normalizedBoundingBox)
            let refinedQuad = refineQRQuadWithNativeCPP(
                sourceCG: displayCG,
                initialQuad: initialQuad,
                quietZoneExpandFraction: 0.028
            )

            guard let bundle = StillPhotoLiftMaskBuilder.buildCurvedQuadLiftBundle(
                from: displayCG,
                quad: refinedQuad,
                ciContext: sharedCIContext
            ) else { return nil }

            let localTouch = relativeTouchPoint(touchPoint, inside: bundle.normalizedTopLeft)
            let cutUI = UIImage(cgImage: bundle.cutoutCG)
            let rimUI = UIImage(cgImage: bundle.contourCG)
            let shdUI = UIImage(cgImage: bundle.shadowCG)
            let target = StillPhotoLiftTarget(
                cutoutImage: cutUI.preparingForDisplay() ?? cutUI,
                contourImage: rimUI.preparingForDisplay() ?? rimUI,
                shadowImage: shdUI.preparingForDisplay() ?? shdUI,
                normalizedRect: bundle.normalizedTopLeft,
                touchPointInCutout: localTouch,
                linkedQR: qr,
                isSubjectCutout: false
            )
            sessionCache?.storeQRTarget(target, forRawValue: qr.rawValue)
            return target
        }
    }

    /// Ultra-fast C++20 zero-heap pre-screen on a 1:1 native <= 224x224 grayscale patch around the user's thumb (< 0.25ms).
    /// Returns true ONLY when crisp alternating dark/light 1D/2D barcode transitions exist near the touch point.
    private static func touchRegionLikelyContainsBarcode(
        displayCG: CGImage,
        normalizedTouchPoint: CGPoint
    ) -> Bool {
        let imgW = CGFloat(displayCG.width)
        let imgH = CGFloat(displayCG.height)
        guard imgW >= 48, imgH >= 48 else { return false }

        // Native 1:1 224x224 pixel patch centered on touch (zero downsampling blur for tiny QRs, ~50 KB stack/transient)
        let sidePx = min(224.0, min(imgW, imgH))
        let cx = normalizedTouchPoint.x * imgW
        let cy = normalizedTouchPoint.y * imgH
        let x0 = max(0.0, min(imgW - sidePx, floor(cx - sidePx * 0.5)))
        let y0 = max(0.0, min(imgH - sidePx, floor(cy - sidePx * 0.5)))
        let cropRect = CGRect(x: x0, y: y0, width: sidePx, height: sidePx)
        guard let patchCG = displayCG.cropping(to: cropRect) else { return true }

        let pw = max(24, Int(patchCG.width))
        let ph = max(24, Int(patchCG.height))
        var lumaBytes = [UInt8](repeating: 0, count: pw * ph)
        let grayCS = CGColorSpaceCreateDeviceGray()
        let drewPatch: Bool = lumaBytes.withUnsafeMutableBytes { buf in
            guard let baseAddress = buf.baseAddress,
                  let grayCtx = CGContext(
                      data: baseAddress,
                      width: pw,
                      height: ph,
                      bitsPerComponent: 8,
                      bytesPerRow: pw,
                      space: grayCS,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            grayCtx.interpolationQuality = .none
            grayCtx.draw(patchCG, in: CGRect(x: 0, y: 0, width: pw, height: ph))
            return true
        }
        guard drewPatch else { return true }

        var score: Float = 0.0
        return lumaBytes.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return true }
            return noc_qr_estimate_barcode_likelihood_luma(
                base,
                Int32(pw),
                Int32(ph),
                Int32(pw),
                &score
            )
        }
    }

    /// Runs C++20 NEON sub-pixel edge snap + RANSAC + optional quadratic curve fit on a tiny <= 288x288
    /// 1-channel grayscale patch around the QR code (<= 82 KB transient buffer, 0 bytes retained).
    private static func refineQRQuadWithNativeCPP(
        sourceCG: CGImage,
        initialQuad: QRNormalizedQuad,
        quietZoneExpandFraction: Float
    ) -> QRNormalizedQuad {
        let imgW = CGFloat(sourceCG.width)
        let imgH = CGFloat(sourceCG.height)
        guard imgW >= 32, imgH >= 32 else { return initialQuad }

        let tightBox = initialQuad.boundingRect
        let patchBounds = StillPhotoQRGeometry.paddedLiftBounds(
            fromNormalizedTopLeft: tightBox,
            imageWidth: sourceCG.width,
            imageHeight: sourceCG.height,
            padFraction: 0.24,
            minPadPx: 24
        )
        let srcCrop = patchBounds.pixelRectTopLeft
        guard srcCrop.width >= 20, srcCrop.height >= 20,
              let croppedCG = sourceCG.cropping(to: srcCrop) else {
            return initialQuad
        }

        // Cap grayscale analysis patch to <= 288px longest side (~82 KB, runs in < 0.8ms in C++20)
        let maxPatchSide: CGFloat = 288.0
        let scale = min(1.0, maxPatchSide / max(srcCrop.width, srcCrop.height))
        let pw = max(16, Int(round(srcCrop.width * scale)))
        let ph = max(16, Int(round(srcCrop.height * scale)))
        var lumaBytes = [UInt8](repeating: 0, count: pw * ph)

        let grayCS = CGColorSpaceCreateDeviceGray()
        let drewCrop: Bool = lumaBytes.withUnsafeMutableBytes { buf in
            guard let baseAddress = buf.baseAddress,
                  let grayCtx = CGContext(
                      data: baseAddress,
                      width: pw,
                      height: ph,
                      bitsPerComponent: 8,
                      bytesPerRow: pw,
                      space: grayCS,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            grayCtx.interpolationQuality = .medium
            grayCtx.draw(croppedCG, in: CGRect(x: 0, y: 0, width: pw, height: ph))
            return true
        }
        guard drewCrop else { return initialQuad }

        func normToPatch(_ pt: CGPoint) -> (Float, Float) {
            let px = (pt.x * imgW - srcCrop.minX) * (CGFloat(pw) / srcCrop.width)
            let py = (pt.y * imgH - srcCrop.minY) * (CGFloat(ph) / srcCrop.height)
            return (Float(px), Float(py))
        }
        func patchToNorm(_ px: Float, _ py: Float) -> CGPoint {
            let fx = (srcCrop.minX + CGFloat(px) * (srcCrop.width / CGFloat(pw))) / imgW
            let fy = (srcCrop.minY + CGFloat(py) * (srcCrop.height / CGFloat(ph))) / imgH
            return CGPoint(x: max(0.0, min(1.0, fx)), y: max(0.0, min(1.0, fy)))
        }

        let pTL = normToPatch(initialQuad.topLeft)
        let pTR = normToPatch(initialQuad.topRight)
        let pBR = normToPatch(initialQuad.bottomRight)
        let pBL = normToPatch(initialQuad.bottomLeft)
        let inQuad: [Float] = [pTL.0, pTL.1, pTR.0, pTR.1, pBR.0, pBR.1, pBL.0, pBL.1]
        var outQuad = [Float](repeating: 0, count: 8)
        var outCtrl = [Float](repeating: 0, count: 8)
        var confidence: Float = 0.0
        var usedCurve: Bool = false

        _ = lumaBytes.withUnsafeBufferPointer { lumaPtr in
            inQuad.withUnsafeBufferPointer { inPtr in
                outQuad.withUnsafeMutableBufferPointer { qPtr in
                    outCtrl.withUnsafeMutableBufferPointer { cPtr in
                        noc_qr_refine_contour_luma(
                            lumaPtr.baseAddress!,
                            Int32(pw),
                            Int32(ph),
                            Int32(pw),
                            inPtr.baseAddress!,
                            quietZoneExpandFraction,
                            qPtr.baseAddress!,
                            cPtr.baseAddress!,
                            &confidence,
                            &usedCurve
                        )
                    }
                }
            }
        }

        return QRNormalizedQuad(
            topLeft: patchToNorm(outQuad[0], outQuad[1]),
            topRight: patchToNorm(outQuad[2], outQuad[3]),
            bottomRight: patchToNorm(outQuad[4], outQuad[5]),
            bottomLeft: patchToNorm(outQuad[6], outQuad[7]),
            topControl: patchToNorm(outCtrl[0], outCtrl[1]),
            rightControl: patchToNorm(outCtrl[2], outCtrl[3]),
            bottomControl: patchToNorm(outCtrl[4], outCtrl[5]),
            leftControl: patchToNorm(outCtrl[6], outCtrl[7]),
            isCurved: usedCurve
        )
    }

    private static func segmentAndLiftForegroundSubject(
        fromDisplayCG displayCG: CGImage,
        normalizedTouchPoint: CGPoint,
        detectedQRCodes: [DetectedQRCode],
        sessionCache: StillPhotoLiftSessionCache
    ) -> StillPhotoLiftTarget? {
        if #available(iOS 17.0, *) {
            return segmentAndLiftForegroundSubjectIOS17(
                fromDisplayCG: displayCG,
                normalizedTouchPoint: normalizedTouchPoint,
                detectedQRCodes: detectedQRCodes,
                sessionCache: sessionCache
            )
        } else {
            return segmentAndLiftPersonFallbackIOS16(
                fromDisplayCG: displayCG,
                normalizedTouchPoint: normalizedTouchPoint,
                detectedQRCodes: detectedQRCodes
            )
        }
    }

    @available(iOS 17.0, *)
    private static func segmentAndLiftForegroundSubjectIOS17(
        fromDisplayCG displayCG: CGImage,
        normalizedTouchPoint: CGPoint,
        detectedQRCodes: [DetectedQRCode],
        sessionCache: StillPhotoLiftSessionCache
    ) -> StillPhotoLiftTarget? {
        let proxyCG: CGImage
        let observation: VNInstanceMaskObservation
        let handler: VNImageRequestHandler

        if let cached = sessionCache.cachedForegroundSegmentation() {
            proxyCG = cached.proxyCG
            observation = cached.observation
            handler = cached.handler
        } else {
            // 1024px matches Apple Vision ANE foreground mask sharpness while trimming 30%+ pixel work vs 1152px
            let downsampled = PhotoDarkroomSessionCoordinator.downsampleCG(displayCG, maxSide: 1024)
            let srcCI = CIImage(cgImage: downsampled)
            let reqHandler = VNImageRequestHandler(ciImage: srcCI, orientation: .up, options: [.ciContext: sharedCIContext])
            let request = VNGenerateForegroundInstanceMaskRequest()

            guard (try? reqHandler.perform([request])) != nil,
                  let obs = request.results?.first,
                  !obs.allInstances.isEmpty else {
                return nil
            }
            proxyCG = downsampled
            observation = obs
            handler = reqHandler
            sessionCache.storeForegroundSegmentation(proxyCG: downsampled, observation: obs, handler: reqHandler)
        }

        let instanceMask = observation.instanceMask
        guard let hitInfo = findInstanceAndBounds(in: instanceMask, aroundNormalizedTopLeft: normalizedTouchPoint) else {
            return nil
        }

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
            minPadPx: 26
        )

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

        guard let bundle = StillPhotoLiftMaskBuilder.buildSubjectLiftBundle(
            maskedSubjectCI: CIImage(cvPixelBuffer: maskedBuffer),
            grayscaleMaskCI: CIImage(cvPixelBuffer: scaledMaskBuffer),
            paddedBounds: padded,
            imageHeight: CGFloat(proxyCG.height),
            ciContext: sharedCIContext
        ) else {
            return nil
        }

        let linkedQR = StillPhotoQRGeometry.findLinkedQR(
            insideSubjectNormalizedBox: tightBox,
            codes: detectedQRCodes
        )
        let localTouch = relativeTouchPoint(normalizedTouchPoint, inside: bundle.normalizedTopLeft)
        let cutUI = UIImage(cgImage: bundle.cutoutCG)
        let rimUI = UIImage(cgImage: bundle.contourCG)
        let shdUI = UIImage(cgImage: bundle.shadowCG)

        return StillPhotoLiftTarget(
            cutoutImage: cutUI.preparingForDisplay() ?? cutUI,
            contourImage: rimUI.preparingForDisplay() ?? rimUI,
            shadowImage: shdUI.preparingForDisplay() ?? shdUI,
            normalizedRect: bundle.normalizedTopLeft,
            touchPointInCutout: localTouch,
            linkedQR: linkedQR,
            isSubjectCutout: true
        )
    }

    /// iOS 16 fallback using Vision `VNGeneratePersonSegmentationRequest` (iOS 15+).
    private static func segmentAndLiftPersonFallbackIOS16(
        fromDisplayCG displayCG: CGImage,
        normalizedTouchPoint: CGPoint,
        detectedQRCodes: [DetectedQRCode]
    ) -> StillPhotoLiftTarget? {
        let proxyCG = PhotoDarkroomSessionCoordinator.downsampleCG(displayCG, maxSide: 1024)
        let srcCI = CIImage(cgImage: proxyCG)
        let reqHandler = VNImageRequestHandler(ciImage: srcCI, orientation: .up, options: [.ciContext: sharedCIContext])
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8

        guard (try? reqHandler.perform([request])) != nil,
              let maskBuffer = request.results?.first?.pixelBuffer else {
            return nil
        }

        // Verify touch hits segmented foreground (>= 128) and compute tight bounding box (unlock BEFORE CoreImage GPU pass!)
        let tightBox: CGRect? = {
            CVPixelBufferLockBaseAddress(maskBuffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(maskBuffer) else { return nil }
            let mw = CVPixelBufferGetWidth(maskBuffer)
            let mh = CVPixelBufferGetHeight(maskBuffer)
            let bpr = CVPixelBufferGetBytesPerRow(maskBuffer)
            guard mw > 4, mh > 4 else { return nil }
            let ptr = base.assumingMemoryBound(to: UInt8.self)

            let tx = max(0, min(mw - 1, Int(round(normalizedTouchPoint.x * CGFloat(mw - 1)))))
            let ty = max(0, min(mh - 1, Int(round(normalizedTouchPoint.y * CGFloat(mh - 1)))))
            var touchHitsPerson = false
            let searchR = max(4, min(mw, mh) / 28)
            for dy in -searchR...searchR where !touchHitsPerson {
                let py = ty + dy
                if py < 0 || py >= mh { continue }
                for dx in -searchR...searchR {
                    let px = tx + dx
                    if px < 0 || px >= mw { continue }
                    if ptr[py * bpr + px] >= 128 {
                        touchHitsPerson = true
                        break
                    }
                }
            }
            guard touchHitsPerson else { return nil }

            var minX = mw, minY = mh, maxX = -1, maxY = -1
            for y in 0..<mh {
                let row = y * bpr
                for x in 0..<mw {
                    if ptr[row + x] >= 128 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
            guard maxX > minX, maxY > minY else { return nil }
            return CGRect(
                x: CGFloat(minX) / CGFloat(mw),
                y: CGFloat(minY) / CGFloat(mh),
                width: CGFloat(maxX - minX + 1) / CGFloat(mw),
                height: CGFloat(maxY - minY + 1) / CGFloat(mh)
            )
        }()
        guard let tightBox else { return nil }
        let area = tightBox.width * tightBox.height
        guard tightBox.width >= 0.03, tightBox.height >= 0.03, area < 0.96 else {
            return nil
        }

        let rawMaskCI = CIImage(cvPixelBuffer: maskBuffer)
        let scaleX = srcCI.extent.width / max(1.0, rawMaskCI.extent.width)
        let scaleY = srcCI.extent.height / max(1.0, rawMaskCI.extent.height)
        let scaledMaskCI = rawMaskCI.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .cropped(to: srcCI.extent)

        guard let blend = CIFilter(name: "CIBlendWithMask") else { return nil }
        blend.setValue(srcCI, forKey: kCIInputImageKey)
        blend.setValue(CIImage.empty(), forKey: kCIInputBackgroundImageKey)
        blend.setValue(scaledMaskCI, forKey: kCIInputMaskImageKey)
        guard let maskedCI = blend.outputImage?.cropped(to: srcCI.extent) else { return nil }

        let padded = StillPhotoQRGeometry.paddedLiftBounds(
            fromNormalizedTopLeft: tightBox,
            imageWidth: proxyCG.width,
            imageHeight: proxyCG.height,
            padFraction: 0.04,
            minPadPx: 26
        )
        guard let bundle = StillPhotoLiftMaskBuilder.buildSubjectLiftBundle(
            maskedSubjectCI: maskedCI,
            grayscaleMaskCI: scaledMaskCI,
            paddedBounds: padded,
            imageHeight: CGFloat(proxyCG.height),
            ciContext: sharedCIContext
        ) else {
            return nil
        }

        let linkedQR = StillPhotoQRGeometry.findLinkedQR(
            insideSubjectNormalizedBox: tightBox,
            codes: detectedQRCodes
        )
        let localTouch = relativeTouchPoint(normalizedTouchPoint, inside: bundle.normalizedTopLeft)
        let cutUI = UIImage(cgImage: bundle.cutoutCG)
        let rimUI = UIImage(cgImage: bundle.contourCG)
        let shdUI = UIImage(cgImage: bundle.shadowCG)

        return StillPhotoLiftTarget(
            cutoutImage: cutUI.preparingForDisplay() ?? cutUI,
            contourImage: rimUI.preparingForDisplay() ?? rimUI,
            shadowImage: shdUI.preparingForDisplay() ?? shdUI,
            normalizedRect: bundle.normalizedTopLeft,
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

    // MARK: - Cached Pass 1 + C++20 NEON Pre-Screened Focused Barcode Scanner
    private struct BarcodeScanOutcome {
        let allCodes: [DetectedQRCode]
        let hitCode: DetectedQRCode?
    }

    private static func scanBarcodesMultiPass(
        displayCG: CGImage,
        fullResCG: CGImage,
        normalizedTouchPoint: CGPoint,
        sessionCache: StillPhotoLiftSessionCache
    ) -> BarcodeScanOutcome {
        let cachedState = sessionCache.fullFrameQRState()
        var collected = cachedState.codes

        // Pass 1: Run full-frame native Vision barcode scan AT MOST ONCE per photo (even on non-QR photos!)
        if !cachedState.scanned {
            let request = makeBarcodeRequest()
            let handler = VNImageRequestHandler(cgImage: displayCG, orientation: .up, options: [:])
            if (try? handler.perform([request])) != nil {
                collected = deduplicateAndCap(
                    makeDetectedCodes(
                        from: request.results,
                        subCropTopLeft: CGRect(x: 0, y: 0, width: 1, height: 1)
                    )
                )
            }
            sessionCache.storeFullFrameQRCodes(collected)
        }

        if let directHit = StillPhotoQRGeometry.hitTest(normalizedPoint: normalizedTouchPoint, in: collected) {
            return BarcodeScanOutcome(allCodes: collected, hitCode: directHit)
        }

        // C++20 NEON Barcode Pre-Screen (< 0.25ms):
        // Smooth foreground subjects (cups, people, pets, food, sky) skip Pass 2/3/4 completely -> saves 450-650ms!
        guard touchRegionLikelyContainsBarcode(displayCG: displayCG, normalizedTouchPoint: normalizedTouchPoint) else {
            return BarcodeScanOutcome(allCodes: collected, hitCode: nil)
        }

        // Pass 2, 3 & 4: Focused multi-scale crops around touch point (capped <= 1280px so Vision stays blazing fast!)
        let imgW = CGFloat(fullResCG.width)
        let imgH = CGFloat(fullResCG.height)
        if imgW >= 120 && imgH >= 120 {
            let maxFocusedSide: CGFloat = 1280.0

            // Pass 2: Tight 42% crop + monochrome high-contrast + sharpen (tiny / distant / blurred QRs)
            let crop42 = StillPhotoQRGeometry.normalizedTouchCropRect(around: normalizedTouchPoint, sideFraction: 0.42)
            if let cropped42 = cropAndCapCG(fullResCG, normalizedTopLeft: crop42, maxSide: maxFocusedSide) {
                let contrasted = CIImage(cgImage: cropped42)
                    .applyingFilter("CIColorControls", parameters: [
                        kCIInputSaturationKey: 0.0,
                        kCIInputContrastKey: 1.50
                    ])
                    .applyingFilter("CISharpenLuminance", parameters: [
                        kCIInputSharpnessKey: 0.75
                    ])
                let req2 = makeBarcodeRequest()
                let h2 = VNImageRequestHandler(ciImage: contrasted, orientation: .up, options: [.ciContext: sharedCIContext])
                if (try? h2.perform([req2])) != nil {
                    collected.append(contentsOf: makeDetectedCodes(from: req2.results, subCropTopLeft: crop42))
                }
            }

            // Pass 3: Medium 52% crop + inverted polarity (white-on-black / neon dark-mode QRs)
            if StillPhotoQRGeometry.hitTest(normalizedPoint: normalizedTouchPoint, in: collected) == nil {
                let crop52 = StillPhotoQRGeometry.normalizedTouchCropRect(around: normalizedTouchPoint, sideFraction: 0.52)
                if let cropped52 = cropAndCapCG(fullResCG, normalizedTopLeft: crop52, maxSide: maxFocusedSide) {
                    let inverted = CIImage(cgImage: cropped52)
                        .applyingFilter("CIColorControls", parameters: [
                            kCIInputSaturationKey: 0.0,
                            kCIInputContrastKey: 1.38
                        ])
                        .applyingFilter("CIColorInvert")
                    let req3 = makeBarcodeRequest()
                    let h3 = VNImageRequestHandler(ciImage: inverted, orientation: .up, options: [.ciContext: sharedCIContext])
                    if (try? h3.perform([req3])) != nil {
                        collected.append(contentsOf: makeDetectedCodes(from: req3.results, subCropTopLeft: crop52))
                    }
                }
            }

            // Pass 4: Wide 65% crop + local shadow/highlight recovery (dim, backlit, or glossy-paper QRs)
            if StillPhotoQRGeometry.hitTest(normalizedPoint: normalizedTouchPoint, in: collected) == nil {
                let crop65 = StillPhotoQRGeometry.normalizedTouchCropRect(around: normalizedTouchPoint, sideFraction: 0.65)
                if let cropped65 = cropAndCapCG(fullResCG, normalizedTopLeft: crop65, maxSide: maxFocusedSide) {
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
                    let h4 = VNImageRequestHandler(ciImage: recovered, orientation: .up, options: [.ciContext: sharedCIContext])
                    if (try? h4.perform([req4])) != nil {
                        collected.append(contentsOf: makeDetectedCodes(from: req4.results, subCropTopLeft: crop65))
                    }
                }
            }
        }

        let merged = deduplicateAndCap(collected)
        if merged.count != cachedState.codes.count {
            sessionCache.updateQRCodes(merged)
        }
        let hit = StillPhotoQRGeometry.hitTest(normalizedPoint: normalizedTouchPoint, in: merged)
        return BarcodeScanOutcome(allCodes: merged, hitCode: hit)
    }

    private static func cropAndCapCG(_ cgImage: CGImage, normalizedTopLeft cropNorm: CGRect, maxSide: CGFloat) -> CGImage? {
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let pxCrop = CGRect(
            x: floor(cropNorm.minX * imgW),
            y: floor(cropNorm.minY * imgH),
            width: max(32, floor(cropNorm.width * imgW)),
            height: max(32, floor(cropNorm.height * imgH))
        ).intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        guard let rawCrop = cgImage.cropping(to: pxCrop) else { return nil }
        if max(CGFloat(rawCrop.width), CGFloat(rawCrop.height)) > maxSide {
            return PhotoDarkroomSessionCoordinator.downsampleCG(rawCrop, maxSide: maxSide)
        }
        return rawCrop
    }

    private static func makeBarcodeRequest() -> VNDetectBarcodesRequest {
        let request = VNDetectBarcodesRequest()
        symbologiesLock.lock()
        let cached = cachedSymbologies
        symbologiesLock.unlock()
        if let cached {
            request.symbologies = cached
            return request
        }
        let preferred: [VNBarcodeSymbology] = [
            .qr, .microQR, .aztec, .dataMatrix, .pdf417,
            .ean13, .ean8, .upce, .code128, .code39
        ]
        let supported = (try? request.supportedSymbologies()) ?? [.qr]
        let resolved = preferred.filter { supported.contains($0) }
        let finalSymbologies = resolved.isEmpty ? [.qr] : resolved
        symbologiesLock.lock()
        cachedSymbologies = finalSymbologies
        symbologiesLock.unlock()
        request.symbologies = finalSymbologies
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
            // Preserve Vision's exact 4 perspective corners (VNRectangleObservation superclass!)
            let quad = QRNormalizedQuad(
                topLeft: QRCodePayloadParser.visionPointToFullFrameTopLeft(obs.topLeft, subCropTopLeft: subCropTopLeft),
                topRight: QRCodePayloadParser.visionPointToFullFrameTopLeft(obs.topRight, subCropTopLeft: subCropTopLeft),
                bottomRight: QRCodePayloadParser.visionPointToFullFrameTopLeft(obs.bottomRight, subCropTopLeft: subCropTopLeft),
                bottomLeft: QRCodePayloadParser.visionPointToFullFrameTopLeft(obs.bottomLeft, subCropTopLeft: subCropTopLeft),
                isCurved: false
            )
            let symLabel = symbologyLabel(for: obs.symbology)
            results.append(
                DetectedQRCode(
                    rawValue: raw,
                    kind: QRCodePayloadParser.parse(raw, symbologyLabel: symLabel),
                    normalizedBoundingBox: box,
                    normalizedQuad: quad,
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

// MARK: - Locked 120 FPS ProMotion Native CoreAnimation 3D Subject & QR Lift Renderer
/// Runs 100% on the iOS CoreAnimation Render Server (`CALayer` + `CAGradientLayer(type: .conic)` + `CASpringAnimation`):
/// - ZERO SwiftUI `.drawingGroup()` offscreen texture re-rasterization
/// - ZERO Main Thread per-frame ticks during the continuous liquid-silver contour gleam
/// - One-shot 0.56s organic fluid wavefront ripple auto-hides and drops its mask -> 0.00ms steady ripple cost
/// - Unified 3D perspective lift + dynamic finger-hold tilt + spring settle identical for both real objects AND curved/tilted QRs!
private struct NativeCoreAnimationLiftView: UIViewRepresentable {
    let target: StillPhotoLiftTarget
    let zoomScale: CGFloat
    let isHoldingFinger: Bool

    func makeUIView(context: Context) -> NativeCoreAnimationLiftHostView {
        let view = NativeCoreAnimationLiftHostView()
        view.configure(target: target, zoomScale: zoomScale, isHoldingFinger: isHoldingFinger)
        return view
    }

    func updateUIView(_ uiView: NativeCoreAnimationLiftHostView, context: Context) {
        uiView.configure(target: target, zoomScale: zoomScale, isHoldingFinger: isHoldingFinger)
    }
}

@MainActor
private final class NativeCoreAnimationLiftHostView: UIView {
    private let shadowLayer = CALayer()
    private let liftContainerLayer = CALayer()
    private let cutoutLayer = CALayer()
    private let rippleHostLayer = CALayer()
    private let rippleCutoutMaskLayer = CALayer()
    private let rippleOuterRingLayer = CAShapeLayer()
    private let rippleInnerRingLayer = CAShapeLayer()
    private let ambientContourLayer = CALayer()
    private let gleamMaskHostLayer = CALayer()
    private let contourMaskLayer = CALayer()
    private let conicGleamLayer = CAGradientLayer()

    private var currentTargetID: UUID? = nil
    private var currentTouchPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)
    private var currentZoomScale: CGFloat = 1.0
    private var currentHoldingFinger: Bool = false
    private var hasAnimatedEntrance: Bool = false
    private var pendingEntranceAnimation: Bool = false
    private var lastLaidOutSize: CGSize = .zero
    private var rippleCleanupTask: Task<Void, Never>? = nil

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayers()
    }

    private func setupLayers() {
        backgroundColor = .clear
        isUserInteractionEnabled = false
        clipsToBounds = false
        layer.masksToBounds = false

        shadowLayer.contentsGravity = .resize
        shadowLayer.opacity = 0.0
        layer.addSublayer(shadowLayer)

        liftContainerLayer.masksToBounds = false
        layer.addSublayer(liftContainerLayer)

        cutoutLayer.contentsGravity = .resize
        liftContainerLayer.addSublayer(cutoutLayer)

        rippleHostLayer.masksToBounds = true
        rippleCutoutMaskLayer.contentsGravity = .resize
        rippleOuterRingLayer.fillColor = nil
        rippleOuterRingLayer.strokeColor = UIColor.white.withAlphaComponent(0.24).cgColor
        rippleInnerRingLayer.fillColor = nil
        rippleInnerRingLayer.strokeColor = UIColor.white.withAlphaComponent(0.95).cgColor
        rippleHostLayer.addSublayer(rippleOuterRingLayer)
        rippleHostLayer.addSublayer(rippleInnerRingLayer)
        liftContainerLayer.addSublayer(rippleHostLayer)

        ambientContourLayer.contentsGravity = .resize
        ambientContourLayer.opacity = 0.0
        liftContainerLayer.addSublayer(ambientContourLayer)

        gleamMaskHostLayer.masksToBounds = true
        gleamMaskHostLayer.opacity = 0.0
        contourMaskLayer.contentsGravity = .resize
        gleamMaskHostLayer.mask = contourMaskLayer

        conicGleamLayer.type = .conic
        conicGleamLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        conicGleamLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
        conicGleamLayer.colors = [
            UIColor.white.withAlphaComponent(0.05).cgColor,
            UIColor.white.withAlphaComponent(0.38).cgColor,
            UIColor.white.withAlphaComponent(1.00).cgColor,
            UIColor(red: 0.92, green: 0.96, blue: 1.0, alpha: 0.80).cgColor,
            UIColor.white.withAlphaComponent(0.08).cgColor,
            UIColor.white.withAlphaComponent(0.28).cgColor,
            UIColor.white.withAlphaComponent(0.78).cgColor,
            UIColor.white.withAlphaComponent(0.14).cgColor,
            UIColor.white.withAlphaComponent(0.05).cgColor
        ]
        conicGleamLayer.locations = [0.00, 0.14, 0.25, 0.35, 0.50, 0.66, 0.76, 0.88, 1.00]
        gleamMaskHostLayer.addSublayer(conicGleamLayer)
        liftContainerLayer.addSublayer(gleamMaskHostLayer)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            tearDownAnimations()
        }
    }

    private func tearDownAnimations() {
        rippleCleanupTask?.cancel()
        rippleCleanupTask = nil
        shadowLayer.removeAllAnimations()
        liftContainerLayer.removeAllAnimations()
        rippleOuterRingLayer.removeAllAnimations()
        rippleInnerRingLayer.removeAllAnimations()
        ambientContourLayer.removeAllAnimations()
        gleamMaskHostLayer.removeAllAnimations()
        conicGleamLayer.removeAllAnimations()
        rippleHostLayer.mask = nil
    }

    func configure(target: StillPhotoLiftTarget, zoomScale: CGFloat, isHoldingFinger: Bool) {
        let isNewTarget = (currentTargetID != target.id)
        let holdingChanged = (currentHoldingFinger != isHoldingFinger)
        let zoomChanged = abs(currentZoomScale - zoomScale) > 0.005

        currentZoomScale = zoomScale
        currentHoldingFinger = isHoldingFinger

        if isNewTarget {
            currentTargetID = target.id
            currentTouchPoint = target.touchPointInCutout
            hasAnimatedEntrance = false
            pendingEntranceAnimation = true
            rippleCleanupTask?.cancel()
            rippleCleanupTask = nil

            let cutoutCG = target.cutoutImage.cgImage
            let contourCG = target.contourImage.cgImage
            let shadowCG = target.shadowImage.cgImage

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shadowLayer.removeAllAnimations()
            liftContainerLayer.removeAllAnimations()
            rippleOuterRingLayer.removeAllAnimations()
            rippleInnerRingLayer.removeAllAnimations()
            ambientContourLayer.removeAllAnimations()
            gleamMaskHostLayer.removeAllAnimations()
            conicGleamLayer.removeAllAnimations()

            shadowLayer.contents = shadowCG
            shadowLayer.transform = CATransform3DIdentity
            shadowLayer.opacity = 0.0

            liftContainerLayer.transform = CATransform3DIdentity
            cutoutLayer.contents = cutoutCG
            rippleCutoutMaskLayer.contents = cutoutCG
            rippleHostLayer.mask = rippleCutoutMaskLayer
            rippleHostLayer.isHidden = false

            ambientContourLayer.contents = contourCG
            ambientContourLayer.opacity = 0.0

            contourMaskLayer.contents = contourCG
            gleamMaskHostLayer.mask = contourMaskLayer
            gleamMaskHostLayer.opacity = 0.0
            CATransaction.commit()

            if bounds.width > 1 && bounds.height > 1 {
                syncLayerGeometry(for: bounds.size, forceRipplePath: true)
                pendingEntranceAnimation = false
                triggerEntranceAnimations()
            } else {
                setNeedsLayout()
            }
            return
        }

        if hasAnimatedEntrance && (holdingChanged || zoomChanged) {
            animateLiftPose(holding: isHoldingFinger, zoom: zoomScale, animated: holdingChanged)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        let sizeChanged = abs(size.width - lastLaidOutSize.width) > 0.25 || abs(size.height - lastLaidOutSize.height) > 0.25
        if sizeChanged || pendingEntranceAnimation {
            syncLayerGeometry(for: size, forceRipplePath: pendingEntranceAnimation)
        }
        if pendingEntranceAnimation {
            pendingEntranceAnimation = false
            triggerEntranceAnimations()
        }
    }

    private func syncLayerGeometry(for size: CGSize, forceRipplePath: Bool) {
        lastLaidOutSize = size
        let w = size.width
        let h = size.height
        let center = CGPoint(x: w * 0.5, y: h * 0.5)
        let localBounds = CGRect(origin: .zero, size: size)
        let conicDim = ceil(hypot(w, h) * 1.16)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Always update bounds + position (never .frame) on transformed layers so 3D CATransform3D stays exact!
        shadowLayer.bounds = localBounds
        shadowLayer.position = center

        liftContainerLayer.bounds = localBounds
        liftContainerLayer.position = center

        cutoutLayer.frame = localBounds
        rippleHostLayer.frame = localBounds
        rippleCutoutMaskLayer.frame = localBounds

        ambientContourLayer.frame = localBounds
        gleamMaskHostLayer.frame = localBounds
        contourMaskLayer.frame = localBounds

        conicGleamLayer.bounds = CGRect(x: 0, y: 0, width: conicDim, height: conicDim)
        conicGleamLayer.position = center

        if forceRipplePath || !rippleHostLayer.isHidden {
            let maxDiag = hypot(w, h)
            let ringRadius = max(14.0, maxDiag * 0.46)
            let zoomComp = max(1.0, sqrt(currentZoomScale))
            let organicPath = Self.makeOrganicWaveCGPath(radius: ringRadius)
            let rippleOrigin = CGPoint(
                x: currentTouchPoint.x * w,
                y: currentTouchPoint.y * h
            )
            rippleOuterRingLayer.path = organicPath
            rippleOuterRingLayer.lineWidth = max(8.0, maxDiag * 0.088) / zoomComp
            rippleOuterRingLayer.bounds = CGRect(x: -ringRadius, y: -ringRadius, width: ringRadius * 2, height: ringRadius * 2)
            rippleOuterRingLayer.position = rippleOrigin

            rippleInnerRingLayer.path = organicPath
            rippleInnerRingLayer.lineWidth = max(1.6, 2.5 / zoomComp)
            rippleInnerRingLayer.bounds = CGRect(x: -ringRadius, y: -ringRadius, width: ringRadius * 2, height: ringRadius * 2)
            rippleInnerRingLayer.position = rippleOrigin
        }

        CATransaction.commit()
    }

    private func triggerEntranceAnimations() {
        hasAnimatedEntrance = true
        let now = CACurrentMediaTime()

        // Phase 1: One-shot organic fluid wavefront ripple (0.00s -> 0.56s, then hidden + mask released -> 0.00ms GPU!)
        let rippleScale = CABasicAnimation(keyPath: "transform.scale")
        rippleScale.fromValue = 0.06
        rippleScale.toValue = 1.62
        rippleScale.duration = 0.56
        rippleScale.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.78, 0.24, 1.0)

        let rippleOpacity = CAKeyframeAnimation(keyPath: "opacity")
        rippleOpacity.values = [0.96, 0.90, 0.0]
        rippleOpacity.keyTimes = [0.0, 0.52, 1.0]
        rippleOpacity.duration = 0.56

        let rippleGroup = CAAnimationGroup()
        rippleGroup.animations = [rippleScale, rippleOpacity]
        rippleGroup.duration = 0.56
        rippleGroup.fillMode = .forwards
        rippleGroup.isRemovedOnCompletion = false

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rippleOuterRingLayer.opacity = 0.0
        rippleInnerRingLayer.opacity = 0.0
        CATransaction.commit()
        rippleOuterRingLayer.add(rippleGroup, forKey: "organicRippleBurst")
        rippleInnerRingLayer.add(rippleGroup, forKey: "organicRippleBurst")

        let expectedID = currentTargetID
        rippleCleanupTask?.cancel()
        rippleCleanupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 590_000_000)
            guard let self, !Task.isCancelled, self.currentTargetID == expectedID else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.rippleOuterRingLayer.removeAllAnimations()
            self.rippleInnerRingLayer.removeAllAnimations()
            self.rippleHostLayer.isHidden = true
            self.rippleHostLayer.mask = nil
            CATransaction.commit()
        }

        // Phase 2: Tactile 3D Perspective Spring Lift + Pre-Baked Shadow Separation (starts at +0.04s)
        animateLiftPose(holding: currentHoldingFinger, zoom: currentZoomScale, animated: true, beginDelay: 0.04)

        // Phase 3: Silky Liquid-Silver Luminous Contour Gleam (100% CoreAnimation Render Server at 120 FPS!)
        let ambientFade = CABasicAnimation(keyPath: "opacity")
        ambientFade.fromValue = 0.0
        ambientFade.toValue = 0.26
        ambientFade.beginTime = now + 0.15
        ambientFade.duration = 0.32
        ambientFade.fillMode = .backwards
        ambientFade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

        let gleamFade = CABasicAnimation(keyPath: "opacity")
        gleamFade.fromValue = 0.0
        gleamFade.toValue = 1.0
        gleamFade.beginTime = now + 0.15
        gleamFade.duration = 0.34
        gleamFade.fillMode = .backwards
        gleamFade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ambientContourLayer.opacity = 0.26
        gleamMaskHostLayer.opacity = 1.0
        CATransaction.commit()
        ambientContourLayer.add(ambientFade, forKey: "ambientContourFadeIn")
        gleamMaskHostLayer.add(gleamFade, forKey: "gleamContourFadeIn")

        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0.0
        spin.toValue = Double.pi * 2.0
        spin.duration = 2.55
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        conicGleamLayer.add(spin, forKey: "liquidSilverGleamSpin")
    }

    private func animateLiftPose(holding: Bool, zoom: CGFloat, animated: Bool, beginDelay: CFTimeInterval = 0.0) {
        let targetLift = makeLiftTransform(holding: holding, zoom: zoom, touch: currentTouchPoint)
        let targetShadow = makeShadowTransform(holding: holding, zoom: zoom)
        let targetShadowOpacity: Float = holding ? 0.92 : 0.68

        if !animated {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            liftContainerLayer.transform = targetLift
            shadowLayer.transform = targetShadow
            shadowLayer.opacity = targetShadowOpacity
            CATransaction.commit()
            return
        }

        let fromLift = liftContainerLayer.presentation()?.transform ?? liftContainerLayer.transform
        let fromShadow = shadowLayer.presentation()?.transform ?? shadowLayer.transform
        let fromShadowOpacity = shadowLayer.presentation()?.opacity ?? shadowLayer.opacity
        let beginTime = beginDelay > 0 ? CACurrentMediaTime() + beginDelay : 0.0

        let liftSpring = CASpringAnimation(keyPath: "transform")
        liftSpring.fromValue = NSValue(caTransform3D: fromLift)
        liftSpring.toValue = NSValue(caTransform3D: targetLift)
        liftSpring.mass = 1.0
        liftSpring.stiffness = 225.0
        liftSpring.damping = 18.5
        liftSpring.duration = liftSpring.settlingDuration
        if beginTime > 0 {
            liftSpring.beginTime = beginTime
            liftSpring.fillMode = .backwards
        }

        let shadowSpring = CASpringAnimation(keyPath: "transform")
        shadowSpring.fromValue = NSValue(caTransform3D: fromShadow)
        shadowSpring.toValue = NSValue(caTransform3D: targetShadow)
        shadowSpring.mass = 1.0
        shadowSpring.stiffness = 225.0
        shadowSpring.damping = 19.5
        shadowSpring.duration = shadowSpring.settlingDuration
        if beginTime > 0 {
            shadowSpring.beginTime = beginTime
            shadowSpring.fillMode = .backwards
        }

        let shadowFade = CABasicAnimation(keyPath: "opacity")
        shadowFade.fromValue = fromShadowOpacity
        shadowFade.toValue = targetShadowOpacity
        shadowFade.duration = 0.28
        shadowFade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        if beginTime > 0 {
            shadowFade.beginTime = beginTime
            shadowFade.fillMode = .backwards
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        liftContainerLayer.transform = targetLift
        shadowLayer.transform = targetShadow
        shadowLayer.opacity = targetShadowOpacity
        CATransaction.commit()

        liftContainerLayer.add(liftSpring, forKey: "lift3DPose")
        shadowLayer.add(shadowSpring, forKey: "shadow3DPose")
        shadowLayer.add(shadowFade, forKey: "shadowOpacity")
    }

    private func makeLiftTransform(holding: Bool, zoom: CGFloat, touch: CGPoint) -> CATransform3D {
        let zoomComp = max(1.0, sqrt(zoom))
        let scale: CGFloat = holding ? 1.062 : 1.032
        let liftY: CGFloat = (holding ? -6.5 : -3.0) / zoomComp
        var t = CATransform3DIdentity
        t.m34 = -1.0 / 720.0
        t = CATransform3DTranslate(t, 0, liftY, 0)
        t = CATransform3DScale(t, scale, scale, 1.0)
        if holding {
            let tiltX = CGFloat((0.5 - touch.y) * 8.5) * .pi / 180.0
            let tiltY = CGFloat((touch.x - 0.5) * 8.5) * .pi / 180.0
            t = CATransform3DRotate(t, tiltX, 1, 0, 0)
            t = CATransform3DRotate(t, tiltY, 0, 1, 0)
        }
        return t
    }

    private func makeShadowTransform(holding: Bool, zoom: CGFloat) -> CATransform3D {
        let zoomComp = max(1.0, sqrt(zoom))
        let scale: CGFloat = holding ? 1.045 : 1.022
        let dropY: CGFloat = (holding ? 10.0 : 5.5) / zoomComp
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, 0, dropY, 0)
        t = CATransform3DScale(t, scale, scale, 1.0)
        return t
    }

    private static func makeOrganicWaveCGPath(radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let steps = 56
        for i in 0...steps {
            let theta = (Double(i) / Double(steps)) * (.pi * 2.0)
            let modulation = 1.0
                + 0.052 * sin(3.0 * theta + 0.6)
                + 0.030 * cos(5.0 * theta - 1.1)
                + 0.016 * sin(7.0 * theta + 2.0)
            let r = radius * CGFloat(modulation)
            let pt = CGPoint(x: cos(theta) * r, y: sin(theta) * r)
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
        .shadow(color: Color.black.opacity(0.42), radius: 12, y: 5)
    }

    private func actionSegment(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(AlignTheme.studioInkPrimary)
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

// MARK: - Zero-Overhead Static Frosted Dot on Secondary QRs in Multi-QR Photos (Zero Animation Loop, Zero Dynamic Shadow)
private struct SecondaryPhotoQRDotView: View {
    let zoomScale: CGFloat

    var body: some View {
        let comp = max(1.0, sqrt(zoomScale))
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.42))
                .frame(width: 22 / comp, height: 22 / comp)
                .overlay(
                    Circle().stroke(Color.white.opacity(0.75), lineWidth: 1.2 / comp)
                )

            Circle()
                .fill(Color.white.opacity(0.94))
                .frame(width: 9 / comp, height: 9 / comp)
        }
        .frame(width: 38 / comp, height: 38 / comp)
        .contentShape(Circle())
    }
}

// MARK: - Native CoreAnimation Touch-Point Optical Pulse While Vision Segments / Decodes (0 SwiftUI Per-Frame Diffs)
private struct StillPhotoQRTouchPulseView: UIViewRepresentable {
    func makeUIView(context: Context) -> NativeTouchPulseHostView {
        NativeTouchPulseHostView()
    }

    func updateUIView(_ uiView: NativeTouchPulseHostView, context: Context) {}
}

@MainActor
private final class NativeTouchPulseHostView: UIView {
    private let ringLayer = CALayer()
    private let coreLayer = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false

        ringLayer.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        ringLayer.cornerRadius = 22
        ringLayer.borderWidth = 1.8
        ringLayer.borderColor = UIColor.white.withAlphaComponent(0.80).cgColor
        ringLayer.backgroundColor = UIColor.clear.cgColor
        layer.addSublayer(ringLayer)

        coreLayer.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
        coreLayer.cornerRadius = 12
        coreLayer.borderWidth = 1.2
        coreLayer.borderColor = UIColor.white.withAlphaComponent(0.84).cgColor
        coreLayer.backgroundColor = UIColor.white.withAlphaComponent(0.16).cgColor
        layer.addSublayer(coreLayer)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: 96, height: 96)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringLayer.position = center
        coreLayer.position = center
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.72
            scale.toValue = 2.15

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.85
            fade.toValue = 0.0

            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 0.72
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ringLayer.add(group, forKey: "touchPulseExpand")
        } else {
            ringLayer.removeAllAnimations()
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
