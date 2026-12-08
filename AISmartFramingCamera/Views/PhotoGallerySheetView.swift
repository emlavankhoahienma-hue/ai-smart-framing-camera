import SwiftUI
import Photos
import AVFoundation
import UIKit

public enum GalleryTab: String, CaseIterable, Identifiable {
    case appAlbum = "Align Studio"
    case recent = "Thư viện máy"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .appAlbum: return "camera.aperture"
        case .recent: return "photo.on.rectangle"
        }
    }
}

private enum ApplePhotosMediaFilter: String, CaseIterable, Identifiable {
    case all = "Gần đây"
    case photos = "Ảnh"
    case videos = "Video"
    case favorites = "Yêu thích"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "photo.on.rectangle.angled"
        case .photos: return "photo"
        case .videos: return "video"
        case .favorites: return "heart"
        }
    }
}

private struct GalleryVideoPreviewTarget: Identifiable {
    let id = UUID()
    let url: URL
}

private struct GallerySharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

private struct GalleryDateSection<Item>: Identifiable {
    let id: String
    let title: String
    let items: [Item]
}

@MainActor
private enum GalleryDateGrouping {
    private static let monthYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "vi_VN")
        f.dateFormat = "'Tháng' M, yyyy"
        return f
    }()

    private static let dayMonthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "vi_VN")
        f.dateFormat = "d 'Thg' M"
        return f
    }()

    private static let keyDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let keyMonthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM"
        return f
    }()

    static func group<T>(_ items: [T], dateOf: (T) -> Date) -> [GalleryDateSection<T>] {
        guard !items.isEmpty else { return [] }
        let cal = Calendar.current
        let now = Date()
        let startOfToday = cal.startOfDay(for: now)
        let sevenDaysAgo = cal.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday

        var orderedKeys: [String] = []
        var titlesByKey: [String: String] = [:]
        var buckets: [String: [T]] = [:]

        for item in items {
            let date = dateOf(item)
            let key: String
            let title: String

            if cal.isDateInToday(date) {
                key = "0_today"
                title = "Hôm nay"
            } else if cal.isDateInYesterday(date) {
                key = "1_yesterday"
                title = "Hôm qua"
            } else if date >= sevenDaysAgo && date <= now {
                key = "2_\(keyDayFormatter.string(from: date))"
                title = dayMonthFormatter.string(from: date)
            } else {
                key = "3_\(keyMonthFormatter.string(from: date))"
                title = monthYearFormatter.string(from: date)
            }

            if buckets[key] == nil {
                orderedKeys.append(key)
                titlesByKey[key] = title
                buckets[key] = []
            }
            buckets[key]?.append(item)
        }

        return orderedKeys.compactMap { key in
            guard let groupItems = buckets[key], let title = titlesByKey[key] else { return nil }
            return GalleryDateSection(id: key, title: title, items: groupItems)
        }
    }
}

public struct PhotoGallerySheetView: View {
    public let viewModel: CameraViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @Namespace private var tabNamespace

    @State private var selectedTab: GalleryTab = .appAlbum
    @State private var appleFilter: ApplePhotosMediaFilter = .all
    @State private var storedRecords: [AppPhotoStorageService.StoredPhotoRecord] = []
    @State private var recentAssets: [PHAsset] = []
    @State private var isLoadingRecords: Bool = true
    @State private var isLoadingAssets: Bool = false
    @State private var isOpeningMedia: Bool = false
    @State private var openingStatusText: String = "Đang mở..."
    @State private var galleryErrorBanner: String? = nil

    // Multi-select state for Align Studio album
    @State private var isSelecting: Bool = false
    @State private var selectedRecordIDs: Set<UUID> = []
    @State private var showBatchDeleteConfirmation: Bool = false
    @State private var sharePayload: GallerySharePayload? = nil

    @State private var selectedPreviewItem: CapturedPhotoItem? = nil
    @State private var selectedVideoTarget: GalleryVideoPreviewTarget? = nil
    @State private var recordToDelete: AppPhotoStorageService.StoredPhotoRecord? = nil
    @State private var showDeleteConfirmation: Bool = false
    @State private var photoKitAuthorizationStatus: PHAuthorizationStatus = .notDetermined

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
    }

    private var filteredRecentAssets: [PHAsset] {
        switch appleFilter {
        case .all:
            return recentAssets
        case .photos:
            return recentAssets.filter { $0.mediaType == .image }
        case .videos:
            return recentAssets.filter { $0.mediaType == .video }
        case .favorites:
            return recentAssets.filter { $0.isFavorite }
        }
    }

    private var groupedStoredRecords: [GalleryDateSection<AppPhotoStorageService.StoredPhotoRecord>] {
        GalleryDateGrouping.group(storedRecords, dateOf: { $0.timestamp })
    }

    private var groupedRecentAssets: [GalleryDateSection<PHAsset>] {
        GalleryDateGrouping.group(filteredRecentAssets, dateOf: { $0.creationDate ?? Date.distantPast })
    }

    private var activeCountSubtitle: String {
        if selectedTab == .appAlbum {
            return storedRecords.isEmpty ? "Trống" : "\(storedRecords.count) ảnh"
        }
        let count = filteredRecentAssets.count
        if count == 0 {
            return "Trống"
        }
        switch appleFilter {
        case .all: return "\(count) mục"
        case .photos: return "\(count) ảnh"
        case .videos: return "\(count) video"
        case .favorites: return "\(count) yêu thích"
        }
    }

    public var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                Color.black.ignoresSafeArea()

                VStack(spacing: 0) {
                    photosTopBar

                    GeometryReader { geo in
                        let spacing: CGFloat = 1.5
                        let cellSide = max(60, floor((geo.size.width - spacing * 2) / 3.0))
                        let gridColumns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: 3)

                        ScrollView(.vertical, showsIndicators: true) {
                            if selectedTab == .appAlbum {
                                appAlbumContent(columns: gridColumns, spacing: spacing)
                            } else {
                                recentPhotosContent(columns: gridColumns, cellSide: cellSide, spacing: spacing)
                            }
                        }
                        .refreshable {
                            await refreshCurrentTab()
                        }
                    }
                }

                // Bottom Floating Switcher OR Multi-Select Action Dock
                Group {
                    if isSelecting && selectedTab == .appAlbum {
                        selectionActionBar
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        floatingTabSwitcher
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.bottom, 12)
                .zIndex(20)

                // Loading Overlay When Opening High-Res / iCloud Media
                if isOpeningMedia {
                    ZStack {
                        Color.black.opacity(0.42)
                            .ignoresSafeArea()

                        HStack(spacing: 10) {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .scaleEffect(0.85)
                            Text(openingStatusText)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(StudioGlassCapsule(tintOpacity: 0.34, backdropMode: .systemMaterial, role: .sheetOverlay))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                    .zIndex(40)
                }

                // Non-Blocking Error Toast
                if let err = galleryErrorBanner {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(AlignTheme.studioRecordRed)
                        Text(err)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.white)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(StudioGlassCapsule(tintOpacity: 0.36, backdropMode: .systemMaterial, role: .sheetOverlay))
                    .padding(.bottom, 76)
                    .allowsHitTesting(false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(50)
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isSelecting)
            .toolbar(.hidden, for: .navigationBar)
            .preferredColorScheme(.dark)
            .fullScreenCover(item: $selectedPreviewItem) { item in
                CapturedPhotoPreviewView(item: item, viewModel: viewModel)
            }
            .fullScreenCover(item: $selectedVideoTarget) { target in
                VideoPreviewSheetView(videoURL: target.url, viewModel: viewModel, isAlreadySavedInPhotos: true)
            }
            .sheet(item: $sharePayload) { payload in
                GalleryActivityShareSheet(items: payload.items)
            }
            .confirmationDialog(
                "Xóa ảnh khỏi Align Studio?",
                isPresented: $showDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Xóa ảnh", role: .destructive) {
                    if let record = recordToDelete {
                        AppPhotoStorageService.shared.deleteRecord(record)
                        fetchStoredRecords()
                        recordToDelete = nil
                    }
                }
                Button("Hủy", role: .cancel) {
                    recordToDelete = nil
                }
            } message: {
                Text("Ảnh chỉ bị xóa trong Align Studio; bản đã lưu ở Apple Photos vẫn còn nguyên.")
            }
            .confirmationDialog(
                "Xóa \(selectedRecordIDs.count) ảnh đã chọn?",
                isPresented: $showBatchDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Xóa \(selectedRecordIDs.count) ảnh", role: .destructive) {
                    deleteSelectedRecords()
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Ảnh chỉ bị xóa trong Align Studio; bản đã lưu ở Apple Photos vẫn còn nguyên.")
            }
            .onAppear {
                CameraLogger.lifecycle("VIEW_APPEAR", detail: "PhotoGallerySheetView", category: .photoKit)
                fetchStoredRecords()
                checkPhotoKitStatus()
            }
            .onDisappear {
                CameraLogger.lifecycle("VIEW_DISAPPEAR", detail: "PhotoGallerySheetView", category: .photoKit)
            }
        }
    }

    // MARK: - 1. Native Apple Photos Single-Row Header
    private var photosTopBar: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if selectedTab == .appAlbum {
                    Text("Align Studio")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(.white)
                } else {
                    Menu {
                        ForEach(ApplePhotosMediaFilter.allCases) { filter in
                            Button {
                                viewModel.haptics.triggerSelectionChange()
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    appleFilter = filter
                                }
                            } label: {
                                Label(filter.rawValue, systemImage: appleFilter == filter ? "checkmark" : filter.icon)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(appleFilter.rawValue)
                                .font(.system(size: 24, weight: .bold))
                                .foregroundColor(.white)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white.opacity(0.62))
                                .padding(.top, 2)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text(activeCountSubtitle)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundColor(.white.opacity(0.55))

                    if selectedTab == .recent && photoKitAuthorizationStatus == .limited {
                        Button("Thêm ảnh") {
                            openAppSettings()
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.86))
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 8)

            if selectedTab == .appAlbum && !storedRecords.isEmpty {
                Button(action: {
                    viewModel.haptics.triggerSelectionChange()
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        if isSelecting {
                            isSelecting = false
                            selectedRecordIDs.removeAll()
                        } else {
                            isSelecting = true
                        }
                    }
                }) {
                    Text(isSelecting ? "Hủy" : "Chọn")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }

            if !isSelecting {
                Button(action: { dismiss() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.white.opacity(0.90))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Đóng thư viện")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(Color.black)
    }

    // MARK: - 2. Floating iOS Photos Bottom Switcher Pill
    private var floatingTabSwitcher: some View {
        HStack(spacing: 3) {
            ForEach(GalleryTab.allCases) { tab in
                let isSelected = (selectedTab == tab)
                Button(action: {
                    guard selectedTab != tab else { return }
                    viewModel.haptics.triggerSelectionChange()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        isSelecting = false
                        selectedRecordIDs.removeAll()
                        selectedTab = tab
                        if tab == .recent && recentAssets.isEmpty {
                            checkPhotoKitStatus()
                        }
                    }
                }) {
                    Text(tab.rawValue)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(isSelected ? AlignTheme.studioActivePillInk : .white.opacity(0.76))
                        .padding(.horizontal, 18)
                        .frame(height: 36)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(AlignTheme.studioActivePillFill)
                                    .matchedGeometryEffect(id: "gallery_floating_tab", in: tabNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(StudioGlassCapsule(tintOpacity: 0.34, backdropMode: .systemMaterial, role: .sheetOverlay))
        .shadow(color: Color.black.opacity(0.50), radius: 16, y: 6)
    }

    // MARK: - 3. Multi-Select Floating Action Dock
    private var selectionActionBar: some View {
        let count = selectedRecordIDs.count
        return HStack(spacing: 18) {
            Button(action: {
                shareSelectedRecords()
            }) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(count > 0 ? .white : .white.opacity(0.32))
                    .frame(width: 40, height: 36)
            }
            .buttonStyle(.plain)
            .disabled(count == 0)
            .accessibilityLabel("Chia sẻ ảnh đã chọn")

            Text(count == 0 ? "Chọn ảnh" : "Đã chọn \(count)")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(.white)
                .frame(minWidth: 96)

            Button(action: {
                showBatchDeleteConfirmation = true
            }) {
                Image(systemName: "trash")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(count > 0 ? AlignTheme.studioRecordRed : .white.opacity(0.32))
                    .frame(width: 40, height: 36)
            }
            .buttonStyle(.plain)
            .disabled(count == 0)
            .accessibilityLabel("Xóa ảnh đã chọn")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(StudioGlassCapsule(tintOpacity: 0.36, backdropMode: .systemMaterial, role: .sheetOverlay))
        .shadow(color: Color.black.opacity(0.50), radius: 16, y: 6)
    }

    // MARK: - Tab 1: Align Studio Full-Bleed Date-Grouped Grid
    @ViewBuilder
    private func appAlbumContent(columns: [GridItem], spacing: CGFloat) -> some View {
        if isLoadingRecords {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                .frame(maxWidth: .infinity)
                .padding(.top, 96)
        } else if storedRecords.isEmpty {
            minimalEmptyState(
                icon: "photo.on.rectangle",
                title: "Chưa có ảnh nào",
                subtitle: "Ảnh bạn chụp bằng Align Studio sẽ xuất hiện ở đây."
            )
        } else {
            LazyVStack(alignment: .leading, spacing: 20) {
                ForEach(groupedStoredRecords) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(section.title)
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)

                        LazyVGrid(columns: columns, spacing: spacing) {
                            ForEach(section.items) { record in
                                let isChosen = selectedRecordIDs.contains(record.id)
                                StoredRecordThumbnailCell(
                                    record: record,
                                    isSelecting: isSelecting,
                                    isSelected: isChosen,
                                    onTap: {
                                        if isSelecting {
                                            toggleRecordSelection(record.id)
                                        } else {
                                            openRecordPreview(record)
                                        }
                                    },
                                    onShareRequest: {
                                        shareSingleRecord(record)
                                    },
                                    onDeleteRequest: {
                                        recordToDelete = record
                                        showDeleteConfirmation = true
                                    }
                                )
                            }
                        }
                    }
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 96)
        }
    }

    // MARK: - Tab 2: Apple Photos Full-Bleed Date-Grouped Grid
    @ViewBuilder
    private func recentPhotosContent(columns: [GridItem], cellSide: CGFloat, spacing: CGFloat) -> some View {
        if photoKitAuthorizationStatus == .notDetermined {
            minimalEmptyState(
                icon: "photo.on.rectangle.angled",
                title: "Truy cập thư viện ảnh",
                subtitle: "Cho phép mở ảnh và video trên máy ngay trong ứng dụng.",
                ctaTitle: "Cho phép"
            ) {
                requestPhotoKitAuthorization()
            }
        } else if photoKitAuthorizationStatus == .denied || photoKitAuthorizationStatus == .restricted {
            minimalEmptyState(
                icon: "lock",
                title: "Chưa có quyền truy cập Ảnh",
                subtitle: "Bật quyền Ảnh trong Cài đặt iPhone để xem thư viện máy.",
                ctaTitle: "Mở Cài đặt"
            ) {
                openAppSettings()
            }
        } else if isLoadingAssets {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                .frame(maxWidth: .infinity)
                .padding(.top, 96)
        } else if filteredRecentAssets.isEmpty {
            let emptyTitle: String = {
                switch appleFilter {
                case .all: return "Chưa có ảnh hoặc video"
                case .photos: return "Chưa có ảnh"
                case .videos: return "Chưa có video"
                case .favorites: return "Chưa có mục yêu thích"
                }
            }()
            minimalEmptyState(
                icon: appleFilter.icon,
                title: emptyTitle,
                subtitle: "Ảnh và video trên máy sẽ tự động hiển thị tại đây."
            )
        } else {
            let pixelSize = CGSize(width: cellSide * max(displayScale, 2.0), height: cellSide * max(displayScale, 2.0))
            LazyVStack(alignment: .leading, spacing: 20) {
                ForEach(groupedRecentAssets) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(section.title)
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)

                        LazyVGrid(columns: columns, spacing: spacing) {
                            ForEach(section.items, id: \.localIdentifier) { asset in
                                AssetThumbnailCell(
                                    asset: asset,
                                    targetPixelSize: pixelSize
                                ) {
                                    openApplePhotosAsset(asset)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 96)
        }
    }

    private func minimalEmptyState(
        icon: String,
        title: String,
        subtitle: String,
        ctaTitle: String? = nil,
        ctaAction: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 32, weight: .light))
                .foregroundColor(.white.opacity(0.40))
                .padding(.bottom, 4)

            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)

            Text(subtitle)
                .font(.system(size: 13.5))
                .foregroundColor(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            if let ctaTitle, let ctaAction {
                Button(action: ctaAction) {
                    Text(ctaTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 110)
    }

    // MARK: - Selection & Batch Actions
    private func toggleRecordSelection(_ id: UUID) {
        viewModel.haptics.triggerSelectionChange()
        if selectedRecordIDs.contains(id) {
            selectedRecordIDs.remove(id)
        } else {
            selectedRecordIDs.insert(id)
        }
    }

    private func deleteSelectedRecords() {
        let targets = storedRecords.filter { selectedRecordIDs.contains($0.id) }
        for record in targets {
            AppPhotoStorageService.shared.deleteRecord(record)
        }
        selectedRecordIDs.removeAll()
        isSelecting = false
        fetchStoredRecords()
    }

    private func shareSingleRecord(_ record: AppPhotoStorageService.StoredPhotoRecord) {
        let url = AppPhotoStorageService.shared.photoURL(for: record)
        if FileManager.default.fileExists(atPath: url.path) {
            sharePayload = GallerySharePayload(items: [url])
        } else {
            showTemporaryError("Không tìm thấy tệp ảnh để chia sẻ")
        }
    }

    private func shareSelectedRecords() {
        let targets = storedRecords.filter { selectedRecordIDs.contains($0.id) }
        let urls = targets
            .map { AppPhotoStorageService.shared.photoURL(for: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            showTemporaryError("Không tìm thấy tệp ảnh để chia sẻ")
            return
        }
        sharePayload = GallerySharePayload(items: urls)
    }

    // MARK: - Data Operations
    private func refreshCurrentTab() async {
        if selectedTab == .appAlbum {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let records = AppPhotoStorageService.shared.fetchAllRecords()
                    DispatchQueue.main.async {
                        self.storedRecords = records
                        self.isLoadingRecords = false
                        continuation.resume()
                    }
                }
            }
        } else {
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            photoKitAuthorizationStatus = status
            guard status == .authorized || status == .limited else { return }
            await withCheckedContinuation { continuation in
                fetchRecentMedia {
                    continuation.resume()
                }
            }
        }
    }

    private func fetchStoredRecords() {
        isLoadingRecords = true
        DispatchQueue.global(qos: .userInitiated).async {
            let records = AppPhotoStorageService.shared.fetchAllRecords()
            DispatchQueue.main.async {
                self.storedRecords = records
                self.isLoadingRecords = false
            }
        }
    }

    private func checkPhotoKitStatus(forceRefresh: Bool = false) {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        photoKitAuthorizationStatus = status
        if status == .authorized || status == .limited {
            if forceRefresh || recentAssets.isEmpty {
                fetchRecentMedia()
            }
        }
    }

    private func requestPhotoKitAuthorization() {
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            await MainActor.run {
                self.photoKitAuthorizationStatus = status
                if status == .authorized || status == .limited {
                    self.fetchRecentMedia()
                }
            }
        }
    }

    private func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private func fetchRecentMedia(completion: (() -> Void)? = nil) {
        guard photoKitAuthorizationStatus == .authorized || photoKitAuthorizationStatus == .limited else {
            completion?()
            return
        }
        isLoadingAssets = true
        DispatchQueue.global(qos: .userInitiated).async {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.predicate = NSPredicate(
                format: "mediaType == %d || mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
            options.fetchLimit = 180
            let results = PHAsset.fetchAssets(with: options)
            var assets: [PHAsset] = []
            assets.reserveCapacity(results.count)
            results.enumerateObjects { asset, _, _ in
                assets.append(asset)
            }
            DispatchQueue.main.async {
                self.recentAssets = assets
                self.isLoadingAssets = false
                completion?()
            }
        }
    }

    private func openRecordPreview(_ record: AppPhotoStorageService.StoredPhotoRecord) {
        guard !isOpeningMedia else { return }
        openingStatusText = "Đang mở ảnh..."
        isOpeningMedia = true

        DispatchQueue.global(qos: .userInitiated).async {
            let preparedItem: CapturedPhotoItem? = autoreleasepool {
                guard let fullImage = AppPhotoStorageService.shared.loadFullImage(for: record) else {
                    return nil
                }
                let photoURL = AppPhotoStorageService.shared.photoURL(for: record)
                let photoData = try? Data(contentsOf: photoURL)
                let fileExt = photoURL.pathExtension.lowercased()
                let resolvedFormat: PhotoSaveFormat = record.isDNG
                    ? .dng
                    : ((fileExt == "jpg" || fileExt == "jpeg") ? .jpeg : .heif)
                let preDisplayUI = CapturedPhotoItem.makeDownsampledDisplayImage(fullImage, maxSide: 1440)
                let preMiniUI = CapturedPhotoItem.makeDownsampledDisplayImage(fullImage, maxSide: 220)
                return CapturedPhotoItem(
                    originalImage: fullImage,
                    processedImage: fullImage,
                    rawPhotoData: photoData,
                    saveFormat: resolvedFormat,
                    preservesOriginalFile: true,
                    rawLocalFileURL: record.isDNG ? photoURL : nil,
                    sceneType: .general,
                    appliedPreset: .standard,
                    compositionRule: .ruleOfThirds,
                    alignmentScore: record.alignmentScore,
                    timestamp: record.timestamp,
                    iso: record.iso,
                    shutterSpeed: record.shutterSpeed,
                    predecodedDisplayImage: preDisplayUI,
                    predecodedOriginalDisplayImage: preDisplayUI,
                    predecodedMiniMapImage: preMiniUI
                )
            }
            DispatchQueue.main.async {
                self.isOpeningMedia = false
                if let item = preparedItem {
                    self.selectedPreviewItem = item
                } else {
                    self.showTemporaryError("Không thể đọc tệp ảnh này")
                }
            }
        }
    }

    private func openApplePhotosAsset(_ asset: PHAsset) {
        guard !isOpeningMedia else { return }
        if asset.mediaType == .video {
            loadVideoAndPreview(asset: asset)
        } else {
            loadFullPhotoAndPreview(asset: asset)
        }
    }

    private func loadFullPhotoAndPreview(asset: PHAsset) {
        openingStatusText = "Đang tải ảnh..."
        isOpeningMedia = true

        let manager = PHImageManager.default()
        let options = PHImageRequestOptions()
        options.isSynchronous = false
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true

        let creationDate = asset.creationDate ?? Date()
        manager.requestImage(for: asset, targetSize: PHImageManagerMaximumSize, contentMode: .aspectFit, options: options) { image, info in
            if (info?[PHImageCancelledKey] as? Bool) == true {
                DispatchQueue.main.async {
                    self.isOpeningMedia = false
                }
                return
            }
            guard let uiImage = image else {
                DispatchQueue.main.async {
                    self.isOpeningMedia = false
                    self.showTemporaryError("Không thể tải ảnh từ Apple Photos")
                }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let preparedItem: CapturedPhotoItem? = autoreleasepool {
                    let cgImage: CGImage
                    if uiImage.imageOrientation == .up, let directCG = uiImage.cgImage {
                        cgImage = directCG
                    } else {
                        let format = UIGraphicsImageRendererFormat()
                        format.scale = 1.0
                        format.opaque = true
                        let normalized = UIGraphicsImageRenderer(size: uiImage.size, format: format).image { _ in
                            uiImage.draw(in: CGRect(origin: .zero, size: uiImage.size))
                        }
                        guard let normCG = normalized.cgImage ?? uiImage.cgImage else {
                            return nil
                        }
                        cgImage = normCG
                    }
                    let preDisplayUI = CapturedPhotoItem.makeDownsampledDisplayImage(cgImage, maxSide: 1440)
                    let preMiniUI = CapturedPhotoItem.makeDownsampledDisplayImage(cgImage, maxSide: 220)
                    return CapturedPhotoItem(
                        originalImage: cgImage,
                        processedImage: cgImage,
                        sceneType: .general,
                        appliedPreset: .standard,
                        compositionRule: .ruleOfThirds,
                        alignmentScore: 1.0,
                        timestamp: creationDate,
                        predecodedDisplayImage: preDisplayUI,
                        predecodedOriginalDisplayImage: preDisplayUI,
                        predecodedMiniMapImage: preMiniUI
                    )
                }
                DispatchQueue.main.async {
                    self.isOpeningMedia = false
                    if let item = preparedItem {
                        self.selectedPreviewItem = item
                    } else {
                        self.showTemporaryError("Không thể giải mã ảnh")
                    }
                }
            }
        }
    }

    private func loadVideoAndPreview(asset: PHAsset) {
        openingStatusText = "Đang tải video..."
        isOpeningMedia = true

        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat

        PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
            let resolvedURL = (avAsset as? AVURLAsset)?.url
            DispatchQueue.main.async {
                self.isOpeningMedia = false
                if let resolvedURL {
                    self.selectedVideoTarget = GalleryVideoPreviewTarget(url: resolvedURL)
                } else {
                    self.showTemporaryError("Video này cần được tải về máy trước khi phát")
                }
            }
        }
    }

    private func showTemporaryError(_ message: String) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            galleryErrorBanner = message
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            withAnimation(.easeInOut(duration: 0.22)) {
                if galleryErrorBanner == message {
                    galleryErrorBanner = nil
                }
            }
        }
    }
}

// MARK: - Native UIActivityViewController Wrapper for Batch & Single Sharing
private struct GalleryActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Bounded NSCache for Align Studio Gallery Thumbnails (Prevents Re-Decode Spikes & RAM Bloat)
public final class GalleryThumbnailMemoryCache: @unchecked Sendable {
    public static let shared = GalleryThumbnailMemoryCache()
    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 120
        c.totalCostLimit = 24 * 1024 * 1024
        return c
    }()

    public func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    public func store(_ image: UIImage, forKey key: String) {
        let cost: Int
        if let cg = image.cgImage {
            cost = max(4096, cg.bytesPerRow * cg.height)
        } else {
            cost = max(4096, Int(image.size.width * image.size.height * image.scale * image.scale * 4.0))
        }
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }

    public static func clearAll() {
        shared.cache.removeAllObjects()
    }
}

// MARK: - Stored Record Full-Bleed Square Cell (Apple Photos Style)
private struct StoredRecordThumbnailCell: View {
    let record: AppPhotoStorageService.StoredPhotoRecord
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: () -> Void
    let onShareRequest: () -> Void
    let onDeleteRequest: () -> Void

    @State private var thumbnailImage: UIImage? = nil

    var body: some View {
        Button(action: onTap) {
            Color(white: 0.08)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let thumb = thumbnailImage {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .clipped()
                .overlay(alignment: .bottomLeading) {
                    if record.isDNG {
                        Text("RAW")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(.white)
                            .shadow(color: .black.opacity(0.75), radius: 2, y: 1)
                            .padding(.leading, 6)
                            .padding(.bottom, 5)
                    }
                }
                .overlay {
                    if isSelecting && isSelected {
                        Color.black.opacity(0.24)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if isSelecting {
                        ZStack {
                            if isSelected {
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 22, height: 22)
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.black)
                            } else {
                                Circle()
                                    .fill(Color.black.opacity(0.28))
                                    .frame(width: 22, height: 22)
                                    .overlay(
                                        Circle().stroke(Color.white.opacity(0.82), lineWidth: 1.4)
                                    )
                            }
                        }
                        .padding(7)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onShareRequest) {
                Label("Chia sẻ", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive, action: onDeleteRequest) {
                Label("Xóa ảnh", systemImage: "trash")
            }
        }
        .onAppear {
            loadThumbnail()
        }
    }

    private func loadThumbnail() {
        guard thumbnailImage == nil else { return }
        let cacheKey = record.thumbnailFilename.isEmpty ? record.id.uuidString : record.thumbnailFilename
        if let cached = GalleryThumbnailMemoryCache.shared.image(forKey: cacheKey) {
            self.thumbnailImage = cached
            return
        }
        let targetRecord = record
        DispatchQueue.global(qos: .userInitiated).async {
            if let cgThumb = AppPhotoStorageService.shared.loadThumbnailImage(for: targetRecord) {
                let rawThumb = UIImage(cgImage: cgThumb)
                let uiThumb = rawThumb.preparingForDisplay() ?? rawThumb
                GalleryThumbnailMemoryCache.shared.store(uiThumb, forKey: cacheKey)
                DispatchQueue.main.async {
                    self.thumbnailImage = uiThumb
                }
            }
        }
    }
}

// MARK: - Apple Photos Full-Bleed Square Cell (Native Scrim + Duration + Favorite)
private struct AssetThumbnailCell: View {
    let asset: PHAsset
    let targetPixelSize: CGSize
    let onTap: () -> Void

    @State private var thumbnail: UIImage? = nil
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        Button(action: onTap) {
            Color(white: 0.08)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let thumb = thumbnail {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .clipped()
                .overlay(alignment: .bottom) {
                    if asset.mediaType == .video || asset.isFavorite {
                        ZStack(alignment: .bottom) {
                            LinearGradient(
                                colors: [Color.clear, Color.black.opacity(0.55)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 28)

                            HStack(alignment: .bottom) {
                                if asset.isFavorite {
                                    Image(systemName: "heart.fill")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.white)
                                        .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                                }

                                Spacer()

                                if asset.mediaType == .video {
                                    Text(VideoPreviewMetadata.formatDuration(asset.duration))
                                        .font(.system(size: 11, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundColor(.white)
                                        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.bottom, 5)
                        }
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear {
            loadThumbnail()
        }
        .onDisappear {
            if requestID != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(requestID)
                requestID = PHInvalidImageRequestID
            }
        }
    }

    private func loadThumbnail() {
        guard thumbnail == nil else { return }
        let manager = PHImageManager.default()
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        requestID = manager.requestImage(
            for: asset,
            targetSize: targetPixelSize,
            contentMode: .aspectFill,
            options: options
        ) { image, info in
            let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            if !isDegraded {
                DispatchQueue.main.async {
                    self.requestID = PHInvalidImageRequestID
                }
            }
            if let img = image {
                DispatchQueue.main.async {
                    self.thumbnail = img
                }
            }
        }
    }
}
