import Foundation
import UIKit
import Vision
import CoreImage
import CoreGraphics

/// Quản lý toàn bộ kho tài nguyên Photobooth:
/// 1) 86 Sticker PNG nền trong suốt đóng gói sẵn trong App Bundle (16 Hàn Die-Cut `CraftStickers/*.png` + 36 `PhotoboothAssets/*.png` + 34 MIT Fluent 3D `FluentStickers/*.png`)
/// 2) 48 Sticker PNG nền trong suốt tải trực tiếp từ CDN OpenMoji / FluentUI (cache đĩa tự động)
/// 3) Bộ nhớ đệm thumbnail siêu nhẹ (`cachedTakeThumbnail`) cho màn hình Chọn ảnh 120 FPS không lag
/// 4) Tách nền chủ thể trực tiếp từ ảnh vừa chụp bằng iOS 17 `VNGenerateForegroundInstanceMaskRequest`
@MainActor
public final class PhotoboothAssetManager: ObservableObject {
    public static let shared = PhotoboothAssetManager()

    /// Bộ nhớ đệm ảnh an toàn đa luồng để `PhotoboothStripRenderer` kết xuất ngoài `@MainActor` không bị khựng UI.
    private final class ThreadSafeImageCache: @unchecked Sendable {
        private let cache: NSCache<NSString, UIImage> = {
            let c = NSCache<NSString, UIImage>()
            c.countLimit = 64
            c.totalCostLimit = 40 * 1024 * 1024
            return c
        }()

        func object(forKey key: String) -> UIImage? {
            cache.object(forKey: key as NSString)
        }

        func setObject(_ img: UIImage, forKey key: String) {
            let pixelCost: Int
            if let cg = img.cgImage {
                pixelCost = max(4096, cg.bytesPerRow * cg.height)
            } else {
                pixelCost = max(4096, Int(img.size.width * img.size.height * img.scale * img.scale * 4.0))
            }
            cache.setObject(img, forKey: key as NSString, cost: pixelCost)
        }

        func removeObject(forKey key: String) {
            cache.removeObject(forKey: key as NSString)
        }

        func removeAllObjects() {
            cache.removeAllObjects()
        }
    }

    @Published public private(set) var bundledStickers: [PhotoboothStickerAsset] = []
    @Published public private(set) var onlineStickers: [PhotoboothStickerAsset] = []
    @Published public private(set) var customStickers: [PhotoboothStickerAsset] = []
    @Published public private(set) var downloadedOnlineIDs: Set<String> = []
    @Published public private(set) var customAIFrameFilenames: [String] = []
    @Published public private(set) var isDownloadingPack: PhotoboothOnlinePackCategory? = nil
    @Published public private(set) var isGeneratingAI: Bool = false
    @Published public var lastStatusMessage: String? = nil

    private nonisolated let imageCacheStore = ThreadSafeImageCache()
    private var hasCreatedCIContext = false
    private lazy var ciContext: CIContext = {
        hasCreatedCIContext = true
        let options: [CIContextOption: Any] = [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false,
            .highQualityDownsample: true
        ]
        if let mtlDevice = UnifiedMetalColorEngine.shared.device {
            return CIContext(mtlDevice: mtlDevice, options: options)
        }
        return CIContext(options: options)
    }()

    private nonisolated func cachedUIImage(forKey key: String) -> UIImage? {
        imageCacheStore.object(forKey: key)
    }

    private nonisolated func storeCachedUIImage(_ img: UIImage, forKey key: String) {
        imageCacheStore.setObject(img, forKey: key)
    }

    public func clearCaches() {
        imageCacheStore.removeAllObjects()
        if hasCreatedCIContext {
            ciContext.clearCaches()
        }
        PhotoboothColorGradingEngine.clearCaches()
    }

    private nonisolated let onlineCacheDir: URL
    private nonisolated let aiStickersDir: URL
    private nonisolated let aiFramesDir: URL
    private let customIndexKey = "alignai.photobooth.customStickers.v1"
    private let customFramesIndexKey = "alignai.photobooth.customAIFrames.v1"

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? caches
        self.onlineCacheDir = caches.appendingPathComponent("PhotoboothOnlineAssets", isDirectory: true)
        self.aiStickersDir = docs.appendingPathComponent("PhotoboothAIStickers", isDirectory: true)
        self.aiFramesDir = docs.appendingPathComponent("PhotoboothAIFrames", isDirectory: true)

        try? FileManager.default.createDirectory(at: onlineCacheDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: aiStickersDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: aiFramesDir, withIntermediateDirectories: true)

        setupBundledCatalog()
        setupOnlineCatalog()
        loadPersistedUserAssets()
        scanCachedOnlineAssets()
    }

    // MARK: - 1. Catalog Setup

    private func setupBundledCatalog() {
        let coquetteItems: [(String, String, PhotoboothStickerAnchorZone)] = [
            ("pb_kitty_clip", "Kẹp mèo nơ đỏ", .hairTemple),
            ("pb_crown_silver", "Vương miện bạc", .headCrown),
            ("pb_ribbon_pink", "Nơ lụa hồng", .hairTemple),
            ("pb_ribbon_black", "Nơ nhung đen", .hairTemple),
            ("pb_bunny_ears", "Tai thỏ bông", .headCrown),
            ("pb_cat_ears", "Tai mèo cài đầu", .headCrown),
            ("pb_tulip_bouquet", "Bó hoa Tulip", .shoulderBack),
            ("pb_teddy_head", "Đầu gấu bông", .shoulderBack),
            ("pb_bear_plush", "Gấu bông", .shoulderBack),
            ("pb_speech_cute", "Bong bóng tim", .safeCorner),
            ("pb_tape_washi", "Băng keo caro", .safeCorner),
            ("pb_cherry_twin", "Cherry đôi", .cheekAccent),
            ("pb_strawberry_cake", "Bánh dâu", .safeCorner),
            ("pb_iced_latte", "Cà phê sữa đá", .safeCorner),
            ("pb_daisy_flower", "Cúc họa mi", .hairTemple),
            ("pb_pastel_cloud", "Mây pastel", .safeCorner),
            ("pb_heart_gem", "Trái tim pha lê", .cheekAccent),
            ("pb_angel_wings", "Cánh thiên thần", .shoulderBack),
        ]
        let y2kItems: [(String, String, PhotoboothStickerAnchorZone)] = [
            ("pb_camera_mini", "Máy ảnh bạc", .safeCorner),
            ("pb_headphone_y2k", "Tai nghe Y2K", .headCrown),
            ("pb_butterfly_silver", "Bướm bạc Holo", .hairTemple),
            ("pb_heart_doodle", "Tim nét bút đôi", .cheekAccent),
            ("pb_star_scribble", "Sao vẽ tay bạc", .safeCorner),
            ("pb_peace_hand", "Tay chữ V", .safeCorner),
            ("pb_chrome_star", "Ngôi sao Chrome", .safeCorner),
            ("pb_sparkle_trio", "Lấp lánh Y2K", .safeCorner),
            ("pb_film_roll", "Cuộn phim 35mm", .safeCorner),
            ("pb_clapperboard", "Bảng quay phim", .safeCorner),
            ("pb_vinyl_record", "Đĩa than Retro", .safeCorner),
            ("pb_disco_ball", "Quả cầu Disco", .safeCorner),
            ("pb_vintage_stamp", "Tem bưu chính", .safeCorner),
            ("pb_wax_seal", "Dấu sáp cổ điển", .safeCorner),
            ("pb_kiss_mark", "Dấu son môi", .cheekAccent),
            ("pb_retro_sunglasses", "Kính râm Oval", .eyeBridge),
            ("pb_lucky_clover", "Cỏ 4 lá", .safeCorner),
            ("pb_pixel_heart", "Tim Pixel 8-bit", .cheekAccent),
        ]

        let fluentCoquetteItems: [(String, String, PhotoboothStickerAnchorZone)] = [
            ("pb_fluent_ribbon", "Nơ lụa 3D", .hairTemple),
            ("pb_fluent_heart_ribbon", "Tim thắt nơ 3D", .cheekAccent),
            ("pb_fluent_sparkling_heart", "Tim lấp lánh 3D", .cheekAccent),
            ("pb_fluent_love_letter", "Thư tình 3D", .safeCorner),
            ("pb_fluent_kiss_mark", "Dấu son 3D", .cheekAccent),
            ("pb_fluent_magic_wand", "Đũa phép 3D", .safeCorner),
            ("pb_fluent_butterfly", "Bướm 3D", .hairTemple),
            ("pb_fluent_cherry_blossom", "Hoa anh đào 3D", .hairTemple),
            ("pb_fluent_tulip", "Hoa Tulip 3D", .shoulderBack),
            ("pb_fluent_clover", "Cỏ 4 lá 3D", .safeCorner),
            ("pb_fluent_crescent_moon", "Trăng khuyết 3D", .safeCorner),
            ("pb_fluent_wing", "Cánh trắng 3D", .shoulderBack),
            ("pb_fluent_cat_face", "Mèo con 3D", .shoulderBack),
            ("pb_fluent_rabbit_face", "Thỏ trắng 3D", .shoulderBack),
            ("pb_fluent_teddy_bear", "Gấu bông 3D", .shoulderBack),
            ("pb_fluent_cherries", "Cherry đôi 3D", .cheekAccent),
            ("pb_fluent_shortcake", "Bánh dâu 3D", .safeCorner),
            ("pb_fluent_heart_hands", "Tay thả tim 3D", .safeCorner),
            ("pb_fluent_finger_heart", "Bắn tim 3D", .safeCorner),
        ]
        let fluentY2KItems: [(String, String, PhotoboothStickerAnchorZone)] = [
            ("pb_fluent_sparkles", "Sao lấp lánh 3D", .safeCorner),
            ("pb_fluent_glowing_star", "Ngôi sao sáng 3D", .safeCorner),
            ("pb_fluent_shooting_star", "Sao băng 3D", .safeCorner),
            ("pb_fluent_crown", "Vương miện 3D", .headCrown),
            ("pb_fluent_gem_stone", "Kim cương 3D", .safeCorner),
            ("pb_fluent_sunglasses", "Kính mát 3D", .eyeBridge),
            ("pb_fluent_glasses", "Kính mắt 3D", .eyeBridge),
            ("pb_fluent_headphone", "Tai nghe 3D", .headCrown),
            ("pb_fluent_mirror_ball", "Cầu gương 3D", .safeCorner),
            ("pb_fluent_optical_disk", "Đĩa CD 3D", .safeCorner),
            ("pb_fluent_camera_flash", "Máy ảnh Flash 3D", .safeCorner),
            ("pb_fluent_film_frames", "Dải phim 3D", .safeCorner),
            ("pb_fluent_clapper_board", "Bảng quay 3D", .safeCorner),
            ("pb_fluent_tickets", "Vé xem phim 3D", .safeCorner),
            ("pb_fluent_victory_hand", "Tay chữ V 3D", .safeCorner),
        ]

        let craftCoquetteItems: [(String, String, PhotoboothStickerAnchorZone)] = [
            ("pb_craft_satin_bow", "Nơ lụa kem", .hairTemple),
            ("pb_craft_pearl_heart", "Tim ngọc trai", .cheekAccent),
            ("pb_craft_cherry_ribbon", "Cherry nơ hồng", .cheekAccent),
            ("pb_craft_lace_crown", "Vương miện ngọc", .headCrown),
            ("pb_craft_doodle_cat", "Mèo nét bút", .shoulderBack),
            ("pb_craft_doodle_puppy", "Cún Maltese", .shoulderBack),
            ("pb_craft_doodle_bear", "Gấu kem nơ", .shoulderBack),
            ("pb_craft_bunny_ears", "Bờm tai thỏ", .headCrown),
            ("pb_craft_daisy_bloom", "Hoa cúc trắng", .hairTemple),
            ("pb_craft_blush_hearts", "Tim màu nước", .cheekAccent),
        ]
        let craftY2KItems: [(String, String, PhotoboothStickerAnchorZone)] = [
            ("pb_craft_silver_digicam", "Máy ảnh Digicam", .safeCorner),
            ("pb_craft_star_sunglasses", "Kính hồng Y2K", .eyeBridge),
            ("pb_craft_chrome_butterfly", "Kẹp bướm bạc", .hairTemple),
            ("pb_craft_vinyl_stars", "Cụm sao bạc", .safeCorner),
            ("pb_craft_film_roll", "Cuộn phim 35mm", .safeCorner),
            ("pb_craft_cat_ears", "Bờm tai mèo đen", .headCrown),
        ]

        var all: [PhotoboothStickerAsset] = []
        for (id, title, zone) in craftCoquetteItems {
            all.append(PhotoboothStickerAsset(id: id, title: title, category: .coquette, source: .bundled(filename: "CraftStickers/\(id).png"), anchorZone: zone))
        }
        for (id, title, zone) in coquetteItems {
            all.append(PhotoboothStickerAsset(id: id, title: title, category: .coquette, source: .bundled(filename: "\(id).png"), anchorZone: zone))
        }
        for (id, title, zone) in fluentCoquetteItems {
            all.append(PhotoboothStickerAsset(id: id, title: title, category: .coquette, source: .bundled(filename: "FluentStickers/\(id).png"), anchorZone: zone))
        }
        for (id, title, zone) in craftY2KItems {
            all.append(PhotoboothStickerAsset(id: id, title: title, category: .y2k, source: .bundled(filename: "CraftStickers/\(id).png"), anchorZone: zone))
        }
        for (id, title, zone) in y2kItems {
            all.append(PhotoboothStickerAsset(id: id, title: title, category: .y2k, source: .bundled(filename: "\(id).png"), anchorZone: zone))
        }
        for (id, title, zone) in fluentY2KItems {
            all.append(PhotoboothStickerAsset(id: id, title: title, category: .y2k, source: .bundled(filename: "FluentStickers/\(id).png"), anchorZone: zone))
        }
        self.bundledStickers = all
    }

    private func setupOnlineCatalog() {
        // Toàn bộ 48 URL bên dưới đã kiểm chứng thực tế HTTP 200 PNG RGBA nền trong suốt
        let specs: [(String, String, PhotoboothOnlinePackCategory, PhotoboothStickerAnchorZone, String)] = [
            // Y2K & Cyber (8)
            ("onl_cd", "Đĩa CD Y2K", .y2kCyber, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F4BF.png"),
            ("onl_sunglasses_3d", "Kính Mát 3D", .y2kCyber, .eyeBridge, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Sunglasses/3D/sunglasses_3d.png"),
            ("onl_butterfly_3d", "Bướm 3D", .y2kCyber, .hairTemple, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Butterfly/3D/butterfly_3d.png"),
            ("onl_alien", "Pixel Alien", .y2kCyber, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F47E.png"),
            ("onl_butterfly", "Bướm xanh", .y2kCyber, .hairTemple, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F98B.png"),
            ("onl_mirror_ball", "Cầu gương", .y2kCyber, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1FAA9.png"),
            ("onl_lightning", "Tia chớp", .y2kCyber, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/26A1.png"),
            ("onl_headphone", "Tai nghe", .y2kCyber, .headCrown, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F3A7.png"),

            // Nơ & Pastel (8)
            ("onl_ribbon_3d", "Nơ Hồng 3D", .bowsPastel, .hairTemple, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Ribbon/3D/ribbon_3d.png"),
            ("onl_crown_3d", "Vương Miện 3D", .bowsPastel, .headCrown, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Crown/3D/crown_3d.png"),
            ("onl_kiss_3d", "Dấu Son 3D", .bowsPastel, .cheekAccent, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Kiss%20mark/3D/kiss_mark_3d.png"),
            ("onl_hibiscus_3d", "Hoa Dâm Bụt 3D", .bowsPastel, .hairTemple, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Hibiscus/3D/hibiscus_3d.png"),
            ("onl_pink_heart", "Tim hồng", .bowsPastel, .cheekAccent, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1FA77.png"),
            ("onl_tulip", "Hoa Tulip", .bowsPastel, .hairTemple, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F337.png"),
            ("onl_swan", "Thiên nga", .bowsPastel, .shoulderBack, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F9A2.png"),
            ("onl_blossom", "Hoa anh đào", .bowsPastel, .hairTemple, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F338.png"),
            ("onl_ballet", "Giày Ballet", .bowsPastel, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1FA70.png"),

            // Phim & Rạp (7)
            ("onl_cam_3d", "Máy ảnh 3D", .filmCinema, .safeCorner, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Camera%20with%20flash/3D/camera_with_flash_3d.png"),
            ("onl_party_popper_3d", "Pháo Giấy 3D", .filmCinema, .safeCorner, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Party%20popper/3D/party_popper_3d.png"),
            ("onl_film_frames", "Dải phim 35mm", .filmCinema, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F39E.png"),
            ("onl_clapper", "Bảng quay", .filmCinema, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F3AC.png"),
            ("onl_ticket", "Vé xem phim", .filmCinema, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F39F.png"),
            ("onl_cassette", "Băng VHS", .filmCinema, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F4FC.png"),
            ("onl_mic", "Mic thu âm", .filmCinema, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F399.png"),

            // Cà phê & Bánh (8)
            ("onl_cherry_3d", "Cherry 3D", .cafeSweet, .cheekAccent, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Cherries/3D/cherries_3d.png"),
            ("onl_strawberry_3d", "Dâu Tây 3D", .cafeSweet, .cheekAccent, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Strawberry/3D/strawberry_3d.png"),
            ("onl_croissant", "Bánh sừng bò", .cafeSweet, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F950.png"),
            ("onl_matcha", "Trà Matcha", .cafeSweet, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F375.png"),
            ("onl_strawberry", "Dâu tây", .cafeSweet, .cheekAccent, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F353.png"),
            ("onl_shortcake", "Bánh kem dâu", .cafeSweet, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F370.png"),
            ("onl_boba", "Trà sữa trân châu", .cafeSweet, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F9CB.png"),
            ("onl_cherry", "Quả Cherry", .cafeSweet, .cheekAccent, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F352.png"),

            // Lấp lánh (9)
            ("onl_sparkles_3d", "Lấp lánh 3D", .sparkleMagic, .safeCorner, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Sparkles/3D/sparkles_3d.png"),
            ("onl_star_3d", "Sao Sáng 3D", .sparkleMagic, .safeCorner, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Glowing%20star/3D/glowing_star_3d.png"),
            ("onl_heart_ribbon_3d", "Tim Nơ 3D", .sparkleMagic, .cheekAccent, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Heart%20with%20ribbon/3D/heart_with_ribbon_3d.png"),
            ("onl_clover_3d", "Cỏ 4 Lá 3D", .sparkleMagic, .safeCorner, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Four%20leaf%20clover/3D/four_leaf_clover_3d.png"),
            ("onl_moon", "Trăng lưỡi liềm", .sparkleMagic, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F319.png"),
            ("onl_dizzy", "Sao chổi", .sparkleMagic, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F4AB.png"),
            ("onl_rainbow", "Cầu vồng", .sparkleMagic, .headCrown, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F308.png"),
            ("onl_gem", "Kim cương", .sparkleMagic, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F48E.png"),
            ("onl_sun", "Mặt trời nhỏ", .sparkleMagic, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/2600.png"),

            // Mèo & Du lịch (7)
            ("onl_cat_3d", "Mèo con 3D", .petsTravel, .shoulderBack, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Cat%20face/3D/cat_face_3d.png"),
            ("onl_teddy_3d", "Gấu Bông 3D", .petsTravel, .shoulderBack, "https://cdn.jsdelivr.net/gh/microsoft/fluentui-emoji@main/assets/Teddy%20bear/3D/teddy_bear_3d.png"),
            ("onl_bunny", "Thỏ xinh", .petsTravel, .shoulderBack, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F430.png"),
            ("onl_bear", "Gấu Teddy", .petsTravel, .shoulderBack, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F9F8.png"),
            ("onl_paw", "Dấu chân mèo", .petsTravel, .cheekAccent, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F43E.png"),
            ("onl_plane", "Máy bay giấy", .petsTravel, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/2708.png"),
            ("onl_palm", "Cây dừa biển", .petsTravel, .safeCorner, "https://cdn.jsdelivr.net/gh/hfg-gmuend/openmoji@15.1.0/color/618x618/1F334.png"),
        ]

        self.onlineStickers = specs.map { id, title, pack, zone, url in
            PhotoboothStickerAsset(id: id, title: title, category: .onlinePacks, onlinePack: pack, source: .online(urlString: url), anchorZone: zone)
        }
    }

    private func loadPersistedUserAssets() {
        if let data = UserDefaults.standard.data(forKey: customIndexKey),
           let decoded = try? JSONDecoder().decode([PhotoboothStickerAsset].self, from: data) {
            self.customStickers = decoded.filter { asset in
                if case .localFile(let name) = asset.source {
                    return FileManager.default.fileExists(atPath: aiStickersDir.appendingPathComponent(name).path)
                }
                return false
            }
        }
        if let data = UserDefaults.standard.data(forKey: customFramesIndexKey),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            self.customAIFrameFilenames = decoded.filter {
                FileManager.default.fileExists(atPath: aiFramesDir.appendingPathComponent($0).path)
            }
        }
    }

    private func persistUserAssets() {
        if let data = try? JSONEncoder().encode(customStickers) {
            UserDefaults.standard.set(data, forKey: customIndexKey)
        }
        if let data = try? JSONEncoder().encode(customAIFrameFilenames) {
            UserDefaults.standard.set(data, forKey: customFramesIndexKey)
        }
    }

    private func scanCachedOnlineAssets() {
        var found = Set<String>()
        for asset in onlineStickers {
            let fileURL = onlineCacheDir.appendingPathComponent("\(asset.id).png")
            if FileManager.default.fileExists(atPath: fileURL.path) {
                found.insert(asset.id)
            }
        }
        downloadedOnlineIDs = found
    }

    // MARK: - 2. Synchronous & Thread-Safe Image Loading

    /// Tìm đường dẫn thật của file đóng gói trong `PhotoboothAssets` (hỗ trợ cả thư mục gốc lẫn `FluentStickers/`, `StudioTextures/`).
    public nonisolated static func resolveBundledAssetPath(filename: String) -> String? {
        let normalized = filename.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !normalized.isEmpty else { return nil }

        let nsPath = normalized as NSString
        let subDir = nsPath.deletingLastPathComponent
        let leaf = nsPath.lastPathComponent as NSString
        let baseName = leaf.deletingPathExtension
        let ext = leaf.pathExtension

        var candidateDirs: [String] = []
        if !subDir.isEmpty && subDir != "." {
            candidateDirs.append("PhotoboothAssets/\(subDir)")
            candidateDirs.append(subDir)
        } else {
            if baseName.hasPrefix("pb_fluent_") {
                candidateDirs.append("PhotoboothAssets/FluentStickers")
                candidateDirs.append("FluentStickers")
            } else if baseName.hasPrefix("pb_craft_frame_") {
                candidateDirs.append("PhotoboothAssets/CraftFrames")
                candidateDirs.append("CraftFrames")
            } else if baseName.hasPrefix("pb_craft_") {
                candidateDirs.append("PhotoboothAssets/CraftStickers")
                candidateDirs.append("CraftStickers")
            } else if baseName.hasPrefix("pb_studio_tex_") {
                candidateDirs.append("PhotoboothAssets/StudioTextures")
                candidateDirs.append("StudioTextures")
            } else if baseName.hasPrefix("pb_bg_") {
                candidateDirs.append("PhotoboothAssets/StudioBackdrops")
                candidateDirs.append("StudioBackdrops")
            }
        }
        candidateDirs.append("PhotoboothAssets")

        for dir in candidateDirs {
            if let found = Bundle.main.path(forResource: baseName, ofType: ext, inDirectory: dir) {
                return found
            }
        }
        if let rootFound = Bundle.main.path(forResource: baseName, ofType: ext) {
            return rootFound
        }
        if let resURL = Bundle.main.resourceURL {
            let directURL = resURL.appendingPathComponent("PhotoboothAssets").appendingPathComponent(normalized)
            if FileManager.default.fileExists(atPath: directURL.path) {
                return directURL.path
            }
            let altURL = resURL.appendingPathComponent(normalized)
            if FileManager.default.fileExists(atPath: altURL.path) {
                return altURL.path
            }
        }
        return nil
    }

    public nonisolated func cachedImage(for source: PhotoboothAssetSource, id: String) -> UIImage? {
        if let mem = cachedUIImage(forKey: id) { return mem }

        switch source {
        case .bundled(let filename):
            if let path = Self.resolveBundledAssetPath(filename: filename),
               let img = UIImage(contentsOfFile: path) {
                storeCachedUIImage(img, forKey: id)
                return img
            }
            return nil

        case .online:
            let fileURL = onlineCacheDir.appendingPathComponent("\(id).png")
            if let img = UIImage(contentsOfFile: fileURL.path) {
                storeCachedUIImage(img, forKey: id)
                return img
            }
            return nil

        case .localFile(let filename):
            let stickerURL = aiStickersDir.appendingPathComponent(filename)
            if let img = UIImage(contentsOfFile: stickerURL.path) {
                storeCachedUIImage(img, forKey: id)
                return img
            }
            let frameURL = aiFramesDir.appendingPathComponent(filename)
            if let img = UIImage(contentsOfFile: frameURL.path) {
                storeCachedUIImage(img, forKey: id)
                return img
            }
            return nil
        }
    }

    public nonisolated func loadFrameTextureImage(filename: String) -> UIImage? {
        let key = "frame_\(filename)"
        if let mem = cachedUIImage(forKey: key) { return mem }
        let url = aiFramesDir.appendingPathComponent(filename)
        if let img = UIImage(contentsOfFile: url.path) {
            storeCachedUIImage(img, forKey: key)
            return img
        }
        return nil
    }

    public nonisolated func bundledFrameTextureImage(filename: String) -> UIImage? {
        let key = "btex_\(filename)"
        if let mem = cachedUIImage(forKey: key) { return mem }
        if let path = Self.resolveBundledAssetPath(filename: filename),
           let img = UIImage(contentsOfFile: path) {
            storeCachedUIImage(img, forKey: key)
            return img
        }
        return nil
    }

    /// Ảnh thu nhỏ (180px) của phông nền Studio AI để thanh chọn phông nền trong Camera/Editor cuộn mượt 120 FPS.
    public nonisolated func bundledBackdropThumbImage(for backdrop: PhotoboothStudioBackdrop) -> UIImage? {
        guard let filename = backdrop.bundledImageFilename else { return nil }
        let key = "bgthumb_\(backdrop.rawValue)"
        if let mem = cachedUIImage(forKey: key) { return mem }
        guard let path = Self.resolveBundledAssetPath(filename: filename),
              let full = UIImage(contentsOfFile: path) else { return nil }
        let maxSide: CGFloat = 180.0
        let scale = min(1.0, maxSide / max(1.0, max(full.size.width, full.size.height)))
        let sz = CGSize(width: max(1, round(full.size.width * scale)), height: max(1, round(full.size.height * scale)))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let thumb = UIGraphicsImageRenderer(size: sz, format: fmt).image { _ in
            full.draw(in: CGRect(origin: .zero, size: sz))
        }
        storeCachedUIImage(thumb, forKey: key)
        return thumb
    }

    /// Thumbnail nhẹ (`<= 280px`) được cache theo `takeID + variant` để lưới Chọn ảnh không bao giờ giải mã lại ảnh 2048px trên Main Thread.
    public nonisolated func cachedTakeThumbnail(
        takeID: UUID,
        cgImage: CGImage,
        variantKey: String,
        maxSide: CGFloat = 280.0
    ) -> UIImage {
        let key = "takethumb_\(takeID.uuidString)_\(variantKey)"
        if let mem = cachedUIImage(forKey: key) { return mem }
        let w = CGFloat(max(1, cgImage.width))
        let h = CGFloat(max(1, cgImage.height))
        let scale = min(1.0, maxSide / max(w, h))
        let targetW = max(1, Int(round(w * scale)))
        let targetH = max(1, Int(round(h * scale)))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) {
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            if let smallCG = ctx.makeImage() {
                let thumb = UIImage(cgImage: smallCG)
                storeCachedUIImage(thumb, forKey: key)
                return thumb
            }
        }
        let fallback = UIImage(cgImage: cgImage)
        storeCachedUIImage(fallback, forKey: key)
        return fallback
    }

    // MARK: - 3. Live Online CDN Download & Caching

    public func downloadOnlineSticker(_ asset: PhotoboothStickerAsset) async -> UIImage? {
        if let cached = cachedImage(for: asset.source, id: asset.id) {
            downloadedOnlineIDs.insert(asset.id)
            return cached
        }
        guard case .online(let urlString) = asset.source,
              let url = URL(string: urlString) else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 14
        req.setValue("AlignAIStudio/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  data.count > 128,
                  let img = UIImage(data: data),
                  let pngData = img.pngData() else {
                return nil
            }
            let dest = onlineCacheDir.appendingPathComponent("\(asset.id).png")
            try? pngData.write(to: dest, options: .atomic)
            storeCachedUIImage(img, forKey: asset.id)
            downloadedOnlineIDs.insert(asset.id)
            return img
        } catch {
            return nil
        }
    }

    public func downloadOnlinePack(_ pack: PhotoboothOnlinePackCategory) async -> Int {
        guard isDownloadingPack == nil else { return 0 }
        isDownloadingPack = pack
        defer { isDownloadingPack = nil }

        let targets = onlineStickers.filter { $0.onlinePack == pack }
        var count = 0
        for asset in targets {
            if await downloadOnlineSticker(asset) != nil {
                count += 1
            }
        }
        lastStatusMessage = count > 0
            ? "Đã tải \(count)/\(targets.count) sticker gói \(pack.rawValue)"
            : "Không tải được gói \(pack.rawValue). Kiểm tra kết nối mạng."
        return count
    }

    public func syncFeaturedPackIfWiFi() async {
        let net = NetworkMonitor.shared.checkConnection()
        guard net.isConnected && net.isWiFi else { return }
        let featured = onlineStickers.filter { $0.onlinePack == .bowsPastel && !downloadedOnlineIDs.contains($0.id) }
        for asset in featured {
            _ = await downloadOnlineSticker(asset)
        }
    }

    // MARK: - 4. On-Device Vision Subject Cutout -> Die-Cut Booth Sticker

    public func createCutoutStickerFromPhoto(_ cgImage: CGImage, title: String = "Tự tách nền") async -> PhotoboothStickerAsset? {
        let ctx = ciContext
        let cutResult: UIImage? = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            Self.cutoutForegroundAndAddDieCutOutline(cgImage: cgImage, ciContext: ctx)
        }.value

        guard let finalImg = cutResult, let pngData = finalImg.pngData() else {
            lastStatusMessage = "Không tìm thấy chủ thể rõ nét để tách nền trên ảnh này."
            return nil
        }

        let id = "cut_\(UUID().uuidString.prefix(8))"
        let filename = "\(id).png"
        let dest = aiStickersDir.appendingPathComponent(filename)
        try? pngData.write(to: dest, options: .atomic)
        storeCachedUIImage(finalImg, forKey: id)

        let asset = PhotoboothStickerAsset(
            id: id,
            title: title,
            category: .myStickers,
            source: .localFile(filename: filename),
            isAIGenerated: false
        )
        customStickers.insert(asset, at: 0)
        persistUserAssets()
        lastStatusMessage = "Đã tách nền thành công thành sticker viền trắng!"
        return asset
    }

    public func deleteCustomSticker(id: String) {
        if let idx = customStickers.firstIndex(where: { $0.id == id }) {
            let item = customStickers.remove(at: idx)
            if case .localFile(let name) = item.source {
                try? FileManager.default.removeItem(at: aiStickersDir.appendingPathComponent(name))
            }
            imageCacheStore.removeObject(forKey: id)
            persistUserAssets()
        }
    }

    // MARK: - 5. AI Sticker Generation (Gemini Photo System Prompt Engine + Vision Subject Cutout + Offline Fallback)

    public func generateAISticker(
        prompt: String,
        preset: PhotoboothAIStickerPreset? = nil
    ) async -> (asset: PhotoboothStickerAsset?, backendUsed: String) {
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = cleanPrompt.isEmpty ? (preset?.displayTitle ?? "Sticker AI") : cleanPrompt
        guard !effectiveTitle.isEmpty else { return (nil, "Trống") }

        isGeneratingAI = true
        defer { isGeneratingAI = false }

        let systemPrompt = PhotoboothAISystemPromptEngine.composeStickerSystemPrompt(
            userInput: cleanPrompt,
            preset: preset
        )

        var rawCG: CGImage? = nil
        var backendLabel = "Offline Studio"

        if let geminiKey = activeGoogleGeminiKey(), NetworkMonitor.shared.checkConnection().isConnected {
            rawCG = await fetchGeminiImage(prompt: systemPrompt, apiKey: geminiKey)
            if rawCG != nil {
                backendLabel = "Gemini Photo"
            }
        }

        if rawCG == nil && NetworkMonitor.shared.checkConnection().isConnected {
            let shortPollinationsPrompt = "\(preset?.studioSubjectSpecification ?? PhotoboothAISystemPromptEngine.normalizeUserConcept(cleanPrompt, fallbackConcept: "cute photobooth sticker")), die-cut vinyl sticker on pure solid white #FFFFFF background, zero text, zero watermark"
            rawCG = await fetchPollinationsImage(prompt: shortPollinationsPrompt, width: 512, height: 512)
            if rawCG != nil {
                backendLabel = "Pollinations AI"
            }
        }

        let finalStickerUI: UIImage?
        if let cg = rawCG {
            let ctx = ciContext
            finalStickerUI = await Task.detached(priority: .userInitiated) {
                Self.cutoutForegroundAndAddDieCutOutline(cgImage: cg, ciContext: ctx)
                    ?? Self.floodFillWhiteBackgroundRemoval(cgImage: cg)
                    ?? UIImage(cgImage: cg)
            }.value
        } else {
            backendLabel = "Offline Studio Stamp"
            finalStickerUI = Self.renderOfflineProceduralSticker(title: effectiveTitle)
        }

        guard let stickerImg = finalStickerUI, let pngData = stickerImg.pngData() else {
            lastStatusMessage = "Không thể tạo sticker lúc này."
            return (nil, backendLabel)
        }

        let id = "aistk_\(UUID().uuidString.prefix(8))"
        let filename = "\(id).png"
        let dest = aiStickersDir.appendingPathComponent(filename)
        try? pngData.write(to: dest, options: .atomic)
        storeCachedUIImage(stickerImg, forKey: id)

        let shortTitle = String(effectiveTitle.prefix(18))
        let asset = PhotoboothStickerAsset(
            id: id,
            title: shortTitle,
            category: .myStickers,
            source: .localFile(filename: filename),
            anchorZone: preset?.anchorZone ?? .safeCorner,
            isAIGenerated: true
        )
        customStickers.insert(asset, at: 0)
        persistUserAssets()
        lastStatusMessage = "Đã tạo sticker '\(shortTitle)' qua \(backendLabel)!"
        return (asset, backendLabel)
    }

    // MARK: - 6. AI Custom Frame Paper Generator (Gemini Photo System Prompt Guardrail — Strict Zero-Text Surface)

    public func generateAIFrameTexture(
        prompt: String,
        preset: PhotoboothAIFramePreset? = nil,
        slotImages: [CGImage]
    ) async -> (filename: String?, backendUsed: String) {
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = cleanPrompt.isEmpty ? (preset?.displayTitle ?? "Khung AI") : cleanPrompt
        guard !effectiveTitle.isEmpty else { return (nil, "Trống") }

        isGeneratingAI = true
        defer { isGeneratingAI = false }

        let harmony = Self.extractHarmoniousColors(from: slotImages)
        let systemPrompt = PhotoboothAISystemPromptEngine.composeFrameSystemPrompt(
            userInput: cleanPrompt,
            preset: preset,
            harmonyDescription: harmony.pastelDesc
        )

        var resultImg: UIImage? = nil
        var backendLabel = "Offline Editorial Generator"

        if let geminiKey = activeGoogleGeminiKey(), NetworkMonitor.shared.checkConnection().isConnected {
            if let cg = await fetchGeminiImage(prompt: systemPrompt, apiKey: geminiKey) {
                resultImg = UIImage(cgImage: cg)
                backendLabel = "Gemini Photo"
            }
        }

        if resultImg == nil && NetworkMonitor.shared.checkConnection().isConnected {
            let shortPollinationsPrompt = "\(preset?.surfaceSpecification ?? PhotoboothAISystemPromptEngine.normalizeUserConcept(cleanPrompt, fallbackConcept: "pastel linen paper")), seamless print paper texture near \(harmony.pastelDesc), strictly no text, no faces, no boxes"
            if let cg = await fetchPollinationsImage(prompt: shortPollinationsPrompt, width: 640, height: 960) {
                resultImg = UIImage(cgImage: cg)
                backendLabel = "Pollinations AI"
            }
        }

        if resultImg == nil {
            resultImg = Self.renderOfflineProceduralFramePaper(baseColor: harmony.uiColor, seedText: effectiveTitle)
        }

        guard let finalImg = resultImg,
              let data = finalImg.jpegData(compressionQuality: 0.90) else {
            lastStatusMessage = "Không thể tạo nền khung AI."
            return (nil, backendLabel)
        }

        let filename = "aiframe_\(UUID().uuidString.prefix(8)).jpg"
        let dest = aiFramesDir.appendingPathComponent(filename)
        try? data.write(to: dest, options: .atomic)
        storeCachedUIImage(finalImg, forKey: "frame_\(filename)")
        customAIFrameFilenames.insert(filename, at: 0)
        persistUserAssets()
        lastStatusMessage = "Đã tạo nền khung '\(effectiveTitle)' qua \(backendLabel)!"
        return (filename, backendLabel)
    }

    // MARK: - 7. AI Booth Portrait Stylization (Gemini Photo Cloud + Authentic On-Device CoreImage Fallback)

    public func stylizeBoothPhotoWithAI(_ cgImage: CGImage, style: PhotoboothAIStylePreset) async -> (image: CGImage?, errorMessage: String?) {
        isGeneratingAI = true
        defer { isGeneratingAI = false }

        let isOnline = NetworkMonitor.shared.checkConnection().isConnected
        var cloudFailureReason: String? = nil
        if isOnline, let geminiKey = activeGoogleGeminiKey() {
            let srcUI = UIImage(cgImage: cgImage)
            if let jpegData = Self.resizedJPEGData(srcUI, maxDim: 1024, quality: 0.86),
               let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions") {
                let b64 = jpegData.base64EncodedString()
                let systemPrompt = PhotoboothAISystemPromptEngine.composePortraitSystemPrompt(style: style)

                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.timeoutInterval = 35
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue(geminiKey, forHTTPHeaderField: "x-goog-api-key")
                req.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")

                let payload: [String: Any] = [
                    "model": "gemini-nano-banana-2.1",
                    "input": [
                        ["type": "text", "text": systemPrompt],
                        ["type": "image", "mime_type": "image/jpeg", "data": b64]
                    ]
                ]
                if let body = try? JSONSerialization.data(withJSONObject: payload) {
                    req.httpBody = body
                    if let (data, resp) = try? await URLSession.shared.data(for: req),
                       let http = resp as? HTTPURLResponse {
                        if http.statusCode == 200,
                           let outCG = Self.decodeBase64ImageFromInteractionsJSON(data) {
                            lastStatusMessage = "Đã xử lý chân dung '\(style.displayName)' qua Gemini Photo."
                            return (outCG, nil)
                        }
                        cloudFailureReason = Self.extractAPIErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
                    }
                }
            }
        }

        // Fallback CoreImage nghệ thuật trên máy khi không có mạng, chưa cấu hình API key, hoặc cloud phản hồi lỗi.
        let ctx = ciContext
        let localCG: CGImage? = await Task.detached(priority: .userInitiated) {
            Self.applyOnDevicePortraitStyle(cgImage, style: style, ciContext: ctx)
        }.value

        if let styled = localCG {
            if !isOnline {
                lastStatusMessage = "Đang áp bộ lọc trên máy (\(style.displayName)) do không có mạng."
            } else if activeGoogleGeminiKey() == nil {
                lastStatusMessage = "Đang áp bộ lọc Studio trên máy (\(style.displayName))."
            } else if let reason = cloudFailureReason {
                lastStatusMessage = "Cloud tạm lỗi (\(reason)), đã chuyển sang bộ lọc trên máy (\(style.displayName))."
            } else {
                lastStatusMessage = "Cloud tạm gián đoạn, đã chuyển sang bộ lọc trên máy (\(style.displayName))."
            }
            return (styled, nil)
        }
        return (nil, "Không thể áp phong cách chân dung lúc này.")
    }

    /// Bộ lọc chân dung nghệ thuật chạy hoàn toàn trên máy bằng CoreImage (không phụ thuộc mạng hay API key).
    private nonisolated static func applyOnDevicePortraitStyle(
        _ cgImage: CGImage,
        style: PhotoboothAIStylePreset,
        ciContext: CIContext
    ) -> CGImage? {
        let base = CIImage(cgImage: cgImage)
        let extent = base.extent
        guard extent.width > 8, extent.height > 8 else { return cgImage }

        func colorControls(_ img: CIImage, sat: CGFloat = 1.0, bright: CGFloat = 0.0, contrast: CGFloat = 1.0) -> CIImage {
            guard let f = CIFilter(name: "CIColorControls") else { return img }
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(sat, forKey: kCIInputSaturationKey)
            f.setValue(bright, forKey: kCIInputBrightnessKey)
            f.setValue(contrast, forKey: kCIInputContrastKey)
            return f.outputImage ?? img
        }

        func tempTint(_ img: CIImage, temp: CGFloat, tint: CGFloat) -> CIImage {
            guard let f = CIFilter(name: "CITemperatureAndTint") else { return img }
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(CIVector(x: 6500, y: 0), forKey: "inputNeutral")
            f.setValue(CIVector(x: temp, y: tint), forKey: "inputTargetNeutral")
            return f.outputImage ?? img
        }

        func bloom(_ img: CIImage, radius: CGFloat, intensity: CGFloat) -> CIImage {
            guard let f = CIFilter(name: "CIBloom") else { return img }
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(radius, forKey: kCIInputRadiusKey)
            f.setValue(intensity, forKey: kCIInputIntensityKey)
            return f.outputImage?.cropped(to: extent) ?? img
        }

        func blendOver(top: CIImage, bottom: CIImage, alpha: CGFloat) -> CIImage {
            guard let mat = CIFilter(name: "CIColorMatrix"),
                  let comp = CIFilter(name: "CISourceOverCompositing") else { return top }
            mat.setValue(top, forKey: kCIInputImageKey)
            mat.setValue(CIVector(x: 1, y: 0, z: 0, w: 0), forKey: "inputRVector")
            mat.setValue(CIVector(x: 0, y: 1, z: 0, w: 0), forKey: "inputGVector")
            mat.setValue(CIVector(x: 0, y: 0, z: 1, w: 0), forKey: "inputBVector")
            mat.setValue(CIVector(x: 0, y: 0, z: 0, w: min(1.0, max(0.0, alpha))), forKey: "inputAVector")
            guard let scaledTop = mat.outputImage else { return top }
            comp.setValue(scaledTop, forKey: kCIInputImageKey)
            comp.setValue(bottom, forKey: kCIInputBackgroundImageKey)
            return comp.outputImage?.cropped(to: extent) ?? top
        }

        func vignette(_ img: CIImage, intensity: CGFloat, radius: CGFloat) -> CIImage {
            guard let f = CIFilter(name: "CIVignette") else { return img }
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(intensity, forKey: kCIInputIntensityKey)
            f.setValue(radius, forKey: kCIInputRadiusKey)
            return f.outputImage ?? img
        }

        var out = base
        switch style {
        case .koreanStudio:
            if let exp = CIFilter(name: "CIExposureAdjust") {
                exp.setValue(out, forKey: kCIInputImageKey)
                exp.setValue(0.18, forKey: kCIInputEVKey)
                out = exp.outputImage ?? out
            }
            if let hs = CIFilter(name: "CIHighlightShadowAdjust") {
                hs.setValue(out, forKey: kCIInputImageKey)
                hs.setValue(0.32, forKey: "inputShadowAmount")
                hs.setValue(0.92, forKey: "inputHighlightAmount")
                out = hs.outputImage ?? out
            }
            out = tempTint(out, temp: 6350, tint: 4)
            out = colorControls(out, sat: 0.96, bright: 0.01, contrast: 1.03)
            out = bloom(out, radius: 6.0, intensity: 0.16)

        case .fujifilmJapanese:
            if let fade = CIFilter(name: "CIPhotoEffectFade") {
                fade.setValue(out, forKey: kCIInputImageKey)
                if let faded = fade.outputImage {
                    out = blendOver(top: faded, bottom: out, alpha: 0.36)
                }
            }
            out = tempTint(out, temp: 6150, tint: -8)
            out = colorControls(out, sat: 1.04, bright: 0.025, contrast: 1.04)

        case .y2kDirectFlash:
            out = tempTint(out, temp: 6800, tint: 4)
            out = colorControls(out, sat: 1.12, bright: 0.035, contrast: 1.15)
            if let sharp = CIFilter(name: "CISharpenLuminance") {
                sharp.setValue(out, forKey: kCIInputImageKey)
                sharp.setValue(0.35, forKey: kCIInputSharpnessKey)
                out = sharp.outputImage ?? out
            }
            out = vignette(out, intensity: 0.62, radius: 1.45)

        case .anime90s:
            var smooth = out
            if let med = CIFilter(name: "CIMedianFilter") {
                med.setValue(out, forKey: kCIInputImageKey)
                if let mOut = med.outputImage {
                    smooth = blendOver(top: mOut, bottom: out, alpha: 0.55)
                }
            }
            if let chrome = CIFilter(name: "CIPhotoEffectChrome") {
                chrome.setValue(smooth, forKey: kCIInputImageKey)
                if let cOut = chrome.outputImage {
                    smooth = blendOver(top: cOut, bottom: smooth, alpha: 0.32)
                }
            }
            out = tempTint(smooth, temp: 6100, tint: 8)
            out = colorControls(out, sat: 1.16, bright: 0.03, contrast: 1.08)
            out = bloom(out, radius: 7.0, intensity: 0.22)

        case .pastelPorcelain:
            if let exp = CIFilter(name: "CIExposureAdjust") {
                exp.setValue(out, forKey: kCIInputImageKey)
                exp.setValue(0.22, forKey: kCIInputEVKey)
                out = exp.outputImage ?? out
            }
            out = tempTint(out, temp: 6250, tint: 12)
            out = colorControls(out, sat: 0.84, bright: 0.03, contrast: 0.94)
            out = bloom(out, radius: 9.0, intensity: 0.24)

        case .watercolorEditorial:
            var soft = out
            if let med = CIFilter(name: "CIMedianFilter") {
                med.setValue(out, forKey: kCIInputImageKey)
                if let mOut = med.outputImage {
                    soft = blendOver(top: mOut, bottom: out, alpha: 0.72)
                }
            }
            if let fade = CIFilter(name: "CIPhotoEffectFade") {
                fade.setValue(soft, forKey: kCIInputImageKey)
                if let fOut = fade.outputImage {
                    soft = blendOver(top: fOut, bottom: soft, alpha: 0.42)
                }
            }
            out = tempTint(soft, temp: 6000, tint: 6)
            out = colorControls(out, sat: 0.90, bright: 0.03, contrast: 0.96)
            out = bloom(out, radius: 8.0, intensity: 0.18)

        case .magazineVogue:
            if let noir = CIFilter(name: "CIPhotoEffectNoir") {
                noir.setValue(out, forKey: kCIInputImageKey)
                out = noir.outputImage ?? out
            }
            out = colorControls(out, sat: 0.0, bright: 0.02, contrast: 1.14)
            if let sharp = CIFilter(name: "CISharpenLuminance") {
                sharp.setValue(out, forKey: kCIInputImageKey)
                sharp.setValue(0.25, forKey: kCIInputSharpnessKey)
                out = sharp.outputImage ?? out
            }
            out = vignette(out, intensity: 0.55, radius: 1.50)

        case .cyberNeonBooth:
            out = tempTint(out, temp: 7400, tint: 18)
            out = colorControls(out, sat: 1.24, bright: 0.01, contrast: 1.15)
            out = bloom(out, radius: 8.0, intensity: 0.28)
            out = vignette(out, intensity: 0.48, radius: 1.45)
        }

        return ciContext.createCGImage(out.cropped(to: extent), from: extent) ?? cgImage
    }

    // MARK: - 8. Private Network & Vision Cutout Helpers

    private func activeGoogleGeminiKey() -> String? {
        if let direct = KeychainHelper.standard.read(forKey: "ai_provider_key_google_gemini")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !direct.isEmpty {
            return direct
        }
        if GeminiService.shared.selectedProvider == .googleGemini {
            let k = GeminiService.shared.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty { return k }
        }
        return nil
    }

    private func fetchGeminiImage(prompt: String, apiKey: String) async -> CGImage? {
        // 1. Try modern Gemini Interactions image generation endpoint (`gemini-nano-banana-2.1`)
        if let interactionsURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions") {
            var iReq = URLRequest(url: interactionsURL)
            iReq.httpMethod = "POST"
            iReq.timeoutInterval = 26
            iReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            iReq.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            iReq.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")
            let iPayload: [String: Any] = [
                "model": "gemini-nano-banana-2.1",
                "input": [
                    ["type": "text", "text": prompt]
                ]
            ]
            if let iBody = try? JSONSerialization.data(withJSONObject: iPayload) {
                iReq.httpBody = iBody
                if let (iData, iResp) = try? await URLSession.shared.data(for: iReq),
                   let iHttp = iResp as? HTTPURLResponse, iHttp.statusCode == 200,
                   let cg = Self.decodeBase64ImageFromInteractionsJSON(iData) {
                    return cg
                }
            }
        }

        // 2. Fallback to OpenAI-compatible Gemini Photo endpoint (`gemini-2.5-flash-image`)
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/images/generations") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 28
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let payload: [String: Any] = [
            "model": "gemini-2.5-flash-image",
            "prompt": prompt,
            "response_format": "b64_json",
            "n": 1
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        req.httpBody = body

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = obj["data"] as? [[String: Any]],
                  let b64 = arr.first?["b64_json"] as? String,
                  let imgData = Data(base64Encoded: b64),
                  let ui = UIImage(data: imgData) else {
                return nil
            }
            return ui.cgImage
        } catch {
            return nil
        }
    }

    private func fetchPollinationsImage(prompt: String, width: Int, height: Int) async -> CGImage? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        guard let encoded = prompt.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let seed = Int.random(in: 1000...999999)
        let urlStr = "https://image.pollinations.ai/prompt/\(encoded)?width=\(width)&height=\(height)&seed=\(seed)&nologo=true"
        guard let url = URL(string: urlStr) else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        req.setValue("AlignAIStudio/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  data.count > 1024,
                  let ui = UIImage(data: data) else {
                return nil
            }
            return ui.cgImage
        } catch {
            return nil
        }
    }

    private nonisolated static func decodeBase64ImageFromInteractionsJSON(_ data: Data) -> CGImage? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let outImg = json["output_image"] as? [String: Any],
           let b64 = outImg["data"] as? String,
           let imgData = Data(base64Encoded: b64),
           let ui = UIImage(data: imgData) {
            return ui.cgImage
        }
        if let outputs = json["outputs"] as? [[String: Any]] {
            for item in outputs {
                if (item["type"] as? String) == "image",
                   let b64 = item["data"] as? String,
                   let imgData = Data(base64Encoded: b64),
                   let ui = UIImage(data: imgData) {
                    return ui.cgImage
                }
            }
        }
        return nil
    }

    private nonisolated static func extractAPIErrorMessage(from data: Data) -> String? {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = obj["error"] as? [String: Any],
           let msg = err["message"] as? String {
            return String(msg.prefix(80))
        }
        return nil
    }

    /// Tách chủ thể sắc nét bằng iOS 17+ `VNGenerateForegroundInstanceMaskRequest` (fallback iOS 16 `VNGeneratePersonSegmentationRequest`) + thêm viền trắng die-cut chuẩn tiệm Photobooth.
    private nonisolated static func cutoutForegroundAndAddDieCutOutline(cgImage: CGImage, ciContext: CIContext) -> UIImage? {
        if #available(iOS 17.0, *) {
            let srcCI = CIImage(cgImage: cgImage)
            let handler = VNImageRequestHandler(ciImage: srcCI, options: [:])
            let request = VNGenerateForegroundInstanceMaskRequest()

            do {
                try handler.perform([request])
                guard let result = request.results?.first, !result.allInstances.isEmpty else {
                    return nil
                }
                let maskedBuffer = try result.generateMaskedImage(
                    ofInstances: result.allInstances,
                    from: handler,
                    croppedToInstancesExtent: true
                )
                let cutCI = CIImage(cvPixelBuffer: maskedBuffer)
                let extent = cutCI.extent
                guard extent.width > 12, extent.height > 12,
                      let cutCG = ciContext.createCGImage(cutCI, from: extent) else {
                    return nil
                }
                return wrapWithSoftDieCutBorder(cutCG: cutCG)
            } catch {
                return nil
            }
        } else {
            guard let cutCG = IOSVisionCapabilities.cutoutPersonFallbackIOS16(cgImage: cgImage, ciContext: ciContext) else {
                return nil
            }
            return wrapWithSoftDieCutBorder(cutCG: cutCG)
        }
    }

    private nonisolated static func wrapWithSoftDieCutBorder(cutCG: CGImage) -> UIImage? {
        let w = cutCG.width
        let h = cutCG.height
        let maxSide = max(w, h)
        let outSide = 320
        let pad = 22
        let scale = CGFloat(outSide - pad * 2) / CGFloat(max(1, maxSide))
        let dw = CGFloat(w) * scale
        let dh = CGFloat(h) * scale
        let drawRect = CGRect(
            x: (CGFloat(outSide) - dw) * 0.5,
            y: (CGFloat(outSide) - dh) * 0.5,
            width: dw,
            height: dh
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let canvasCGSize = CGSize(width: outSide, height: outSide)
        let cutUI = UIImage(cgImage: cutCG)

        // Build solid white die-cut silhouette cleanly with modern UIGraphicsImageRenderer (upright & zero iOS 17 deprecations)
        let whiteSil = UIGraphicsImageRenderer(size: canvasCGSize, format: format).image { silCtx in
            silCtx.cgContext.interpolationQuality = .high
            cutUI.draw(in: drawRect)
            silCtx.cgContext.setBlendMode(.sourceIn)
            UIColor.white.setFill()
            silCtx.cgContext.fill(CGRect(origin: .zero, size: canvasCGSize))
        }

        let renderer = UIGraphicsImageRenderer(size: canvasCGSize, format: format)
        return renderer.image { ctx in
            ctx.cgContext.interpolationQuality = .high
            let borderRadius: CGFloat = 5.5
            for step in 0..<12 {
                let angle = (CGFloat(step) / 12.0) * .pi * 2.0
                let ox = cos(angle) * borderRadius
                let oy = sin(angle) * borderRadius
                whiteSil.draw(in: CGRect(x: ox, y: oy, width: CGFloat(outSide), height: CGFloat(outSide)))
            }
            cutUI.draw(in: drawRect)
        }
    }

    private nonisolated static func floodFillWhiteBackgroundRemoval(cgImage: CGImage) -> UIImage? {
        let w = min(384, max(64, cgImage.width))
        let h = min(384, max(64, cgImage.height))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let drewSource: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let baseAddress = buf.baseAddress,
                  let ctx = CGContext(data: baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: colorSpace, bitmapInfo: bitmapInfo) else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drewSource else { return nil }

        var bgMask = [Bool](repeating: false, count: w * h)
        var queue: [Int] = []
        queue.reserveCapacity(w * 4)

        @inline(__always)
        func isNearWhite(_ idx: Int) -> Bool {
            let o = idx * 4
            return pixels[o] >= 240 && pixels[o + 1] >= 240 && pixels[o + 2] >= 240
        }

        for x in 0..<w {
            let top = x
            let bot = (h - 1) * w + x
            if isNearWhite(top) && !bgMask[top] { bgMask[top] = true; queue.append(top) }
            if isNearWhite(bot) && !bgMask[bot] { bgMask[bot] = true; queue.append(bot) }
        }
        for y in 0..<h {
            let left = y * w
            let right = y * w + (w - 1)
            if isNearWhite(left) && !bgMask[left] { bgMask[left] = true; queue.append(left) }
            if isNearWhite(right) && !bgMask[right] { bgMask[right] = true; queue.append(right) }
        }

        var head = 0
        while head < queue.count {
            let idx = queue[head]
            head += 1
            let x = idx % w
            let y = idx / w
            let neighbors = [
                y > 0 ? idx - w : -1,
                y + 1 < h ? idx + w : -1,
                x > 0 ? idx - 1 : -1,
                x + 1 < w ? idx + 1 : -1
            ]
            for n in neighbors where n >= 0 && !bgMask[n] && isNearWhite(n) {
                bgMask[n] = true
                queue.append(n)
            }
        }

        for i in 0..<(w * h) where bgMask[i] {
            let o = i * 4
            pixels[o] = 0; pixels[o + 1] = 0; pixels[o + 2] = 0; pixels[o + 3] = 0
        }
        let outCG: CGImage? = pixels.withUnsafeMutableBytes { buf in
            guard let baseAddress = buf.baseAddress,
                  let outCtx = CGContext(data: baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: colorSpace, bitmapInfo: bitmapInfo) else {
                return nil
            }
            return outCtx.makeImage()
        }
        guard let outCG else { return nil }
        return UIImage(cgImage: outCG)
    }

    private nonisolated static func renderOfflineProceduralSticker(title: String) -> UIImage {
        let size = CGSize(width: 280, height: 140)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let clean = String(title.prefix(18)).uppercased()
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let rect = CGRect(x: 10, y: 20, width: 260, height: 100)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 28)
            UIColor.white.setFill()
            path.fill()
            UIColor(red: 0.90, green: 0.72, blue: 0.42, alpha: 1.0).setStroke()
            path.lineWidth = 4.0
            path.stroke()

            let inner = rect.insetBy(dx: 8, dy: 8)
            let innerPath = UIBezierPath(roundedRect: inner, cornerRadius: 22)
            UIColor(red: 0.14, green: 0.14, blue: 0.17, alpha: 1.0).setFill()
            innerPath.fill()

            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: para
            ]
            let txt = NSString(string: clean.isEmpty ? "STUDIO" : clean)
            let txtSize = txt.size(withAttributes: attrs)
            let txtRect = CGRect(
                x: inner.minX + 8,
                y: inner.midY - txtSize.height * 0.5,
                width: inner.width - 16,
                height: txtSize.height
            )
            txt.draw(in: txtRect, withAttributes: attrs)
            _ = ctx
        }
    }

    private nonisolated static func renderOfflineProceduralFramePaper(baseColor: UIColor, seedText: String) -> UIImage {
        let size = CGSize(width: 600, height: 900)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            baseColor.setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            // Subtle fine halftone dot studio paper texture
            let dotColor = UIColor.black.withAlphaComponent(0.035)
            dotColor.setFill()
            let spacing: CGFloat = 24
            var y: CGFloat = 12
            var row = 0
            while y < size.height {
                var x: CGFloat = (row % 2 == 0) ? 12 : 24
                while x < size.width {
                    cg.fillEllipse(in: CGRect(x: x - 2, y: y - 2, width: 4, height: 4))
                    x += spacing
                }
                y += spacing
                row += 1
            }
            _ = seedText
        }
    }

    public nonisolated static func extractHarmoniousColors(from images: [CGImage]) -> (uiColor: UIColor, pastelDesc: String) {
        guard !images.isEmpty else {
            return (UIColor(red: 0.96, green: 0.93, blue: 0.89, alpha: 1.0), "warm cream studio pastel")
        }
        let sampleSide = 24
        let pixelsPerImage = sampleSide * sampleSide
        var buf = [UInt8](repeating: 0, count: pixelsPerImage * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let bi = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        var rSum = 0.0, gSum = 0.0, bSum = 0.0
        var totalSamples = 0.0

        for img in images.prefix(8) {
            let drew: Bool = buf.withUnsafeMutableBytes { rawBuf in
                guard let baseAddress = rawBuf.baseAddress,
                      let ctx = CGContext(
                        data: baseAddress,
                        width: sampleSide,
                        height: sampleSide,
                        bitsPerComponent: 8,
                        bytesPerRow: sampleSide * 4,
                        space: cs,
                        bitmapInfo: bi
                      ) else {
                    return false
                }
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: sampleSide, height: sampleSide))
                return true
            }
            guard drew else { continue }
            for i in 0..<pixelsPerImage {
                rSum += Double(buf[i * 4]) / 255.0
                gSum += Double(buf[i * 4 + 1]) / 255.0
                bSum += Double(buf[i * 4 + 2]) / 255.0
            }
            totalSamples += Double(pixelsPerImage)
        }

        guard totalSamples > 0 else {
            return (UIColor(red: 0.96, green: 0.93, blue: 0.89, alpha: 1.0), "warm cream studio pastel")
        }
        let rAvg = rSum / totalSamples
        let gAvg = gSum / totalSamples
        let bAvg = bSum / totalSamples
        // Pull towards clean soft studio pastel background
        let pr = 0.78 + rAvg * 0.20
        let pg = 0.78 + gAvg * 0.20
        let pb = 0.78 + bAvg * 0.20
        let desc = String(format: "RGB(%.0f,%.0f,%.0f)", pr * 255.0, pg * 255.0, pb * 255.0)
        return (UIColor(red: pr, green: pg, blue: pb, alpha: 1.0), desc)
    }

    private nonisolated static func resizedJPEGData(_ img: UIImage, maxDim: CGFloat, quality: CGFloat) -> Data? {
        let sz = img.size
        let maxSide = max(sz.width, sz.height)
        if maxSide <= maxDim {
            return img.jpegData(compressionQuality: quality)
        }
        let scale = maxDim / max(1.0, maxSide)
        let target = CGSize(width: round(sz.width * scale), height: round(sz.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            img.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: quality)
    }
}
