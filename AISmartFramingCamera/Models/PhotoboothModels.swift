import Foundation
import SwiftUI
import CoreGraphics
import ImageIO

// MARK: - Photobooth Print Layouts (Chuẩn in tiệm Hàn Quốc 300 DPI — Đủ 4×1, 6 Cut Studio, 2×4, 2×4 Đôi, 2×2, 3×1, 2×1, 3×2, 1×1, Polaroid, Tạp chí)
public enum PhotoboothLayout: String, CaseIterable, Identifiable, Codable, Sendable {
    case strip4x1 = "strip_4x1"
    case photoTime6Cut = "phototime_6cut"
    case grid2x2 = "grid_2x2"
    case grid2x4 = "grid_2x4"
    case twin2x4 = "twin_2x4"
    case strip3x1 = "strip_3x1"
    case couple2x1 = "couple_2x1"
    case mini6Cut = "mini_6cut"
    case polaroidSingle = "polaroid_1x1"
    case polaroidClassic = "polaroid_classic"
    case editorial3 = "editorial_3"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .strip4x1: return "Dải 4 ảnh (4×1)"
        case .photoTime6Cut: return "6 Cut Studio (2×3)"
        case .grid2x4: return "Lưới 8 ảnh (2×4)"
        case .twin2x4: return "Đôi 2 dải (2×4 Cắt đôi)"
        case .grid2x2: return "Lưới 4 ảnh (2×2)"
        case .strip3x1: return "Dải 3 ảnh (3×1)"
        case .couple2x1: return "Đôi 2 ảnh (2×1)"
        case .mini6Cut: return "Lưới 6 ảnh (3×2)"
        case .polaroidSingle: return "Đơn 1 ảnh (1×1)"
        case .polaroidClassic: return "Polaroid 1 khung"
        case .editorial3: return "Tạp chí 3 khung"
        }
    }

    public var shortBadge: String {
        switch self {
        case .strip4x1: return "4×1"
        case .photoTime6Cut: return "6 Cut"
        case .grid2x4: return "2×4"
        case .twin2x4: return "2×4 Đôi"
        case .grid2x2: return "2×2"
        case .strip3x1: return "3×1"
        case .couple2x1: return "2×1"
        case .mini6Cut: return "3×2"
        case .polaroidSingle: return "1×1"
        case .polaroidClassic: return "Polaroid"
        case .editorial3: return "Tạp chí"
        }
    }

    /// Số lượng tấm ảnh cần chụp trong 1 lượt (`twin2x4` chụp 4 tấm rồi in song song thành 2 dải 4×1 để cắt đôi).
    public var slotCount: Int {
        switch self {
        case .strip4x1: return 4
        case .photoTime6Cut: return 6
        case .grid2x4: return 8
        case .twin2x4: return 4
        case .grid2x2: return 4
        case .strip3x1: return 3
        case .couple2x1: return 2
        case .mini6Cut: return 6
        case .polaroidSingle: return 1
        case .polaroidClassic: return 1
        case .editorial3: return 3
        }
    }

    /// Kích thước xuất in chuẩn 300 DPI sắc nét tuyệt đối.
    public var canvasSize: CGSize {
        switch self {
        case .strip4x1: return CGSize(width: 900, height: 2700)      // 1:3 classic strip
        case .photoTime6Cut: return CGSize(width: 1600, height: 2400) // 2:3 6-cut studio header print (2 cols × 3 rows)
        case .grid2x4: return CGSize(width: 1600, height: 2400)      // 2:3 8-cut sheet (Photo Story 2×4)
        case .twin2x4: return CGSize(width: 1800, height: 2700)      // 2:3 twin 4×1 cut strips side-by-side
        case .grid2x2: return CGSize(width: 1600, height: 2400)      // 2:3 4R booth postcard
        case .strip3x1: return CGSize(width: 900, height: 2150)
        case .couple2x1: return CGSize(width: 1400, height: 1950)
        case .mini6Cut: return CGSize(width: 1600, height: 2400)
        case .polaroidSingle: return CGSize(width: 1400, height: 1700)
        case .polaroidClassic: return CGSize(width: 1080, height: 1300) // Square 960×960 + 220px+ chin
        case .editorial3: return CGSize(width: 1200, height: 1600)      // 3:4 editorial 1 hero + 2 balanced cells
        }
    }

    public var aspectRatio: CGFloat {
        canvasSize.width / max(1.0, canvasSize.height)
    }

    public var slotAspectRatio: CGFloat {
        let rects = slotRects(in: canvasSize)
        guard let first = rects.first, first.height > 1 else { return 4.0 / 3.0 }
        return first.width / first.height
    }

    /// Ánh xạ chỉ số hình chữ nhật vẽ trên giấy in về chỉ số ảnh chụp (`twin2x4` lặp lại 0..3 trên cả 2 cột).
    public func photoIndex(forRenderedRectIndex rectIndex: Int) -> Int {
        guard slotCount > 0 else { return 0 }
        return rectIndex % slotCount
    }

    /// Hình học khay ảnh dùng chung 100% giữa Preview trực quan, Vision Smart Placement, bản in 300 DPI và Video Tua Nhanh.
    public func slotRects(in size: CGSize, marginScale: CGFloat = 1.0) -> [CGRect] {
        let w = size.width
        let h = size.height
        let mScale = max(0.75, min(1.35, marginScale))

        switch self {
        case .strip4x1:
            let padX = w * 0.068 * mScale
            let topPad = h * 0.032
            let footerH = h * 0.105
            let gapY = h * 0.014
            let slotW = w - padX * 2.0
            let availH = h - topPad - footerH - gapY * 3.0
            let slotH = availH / 4.0
            return (0..<4).map { i in
                CGRect(x: padX, y: topPad + CGFloat(i) * (slotH + gapY), width: slotW, height: slotH)
            }

        case .grid2x4:
            // Lưới 2 cột × 4 hàng (8 ảnh riêng biệt — kiểu Denim Photo Story chuẩn tiệm Hàn/VN)
            let padX = w * 0.045 * mScale
            let topPad = h * 0.034
            let footerH = h * 0.095
            let gapX = w * 0.022
            let gapY = h * 0.013
            let slotW = (w - padX * 2.0 - gapX) * 0.5
            let slotH = (h - topPad - footerH - gapY * 3.0) / 4.0
            var result: [CGRect] = []
            for r in 0..<4 {
                for c in 0..<2 {
                    result.append(CGRect(
                        x: padX + CGFloat(c) * (slotW + gapX),
                        y: topPad + CGFloat(r) * (slotH + gapY),
                        width: slotW,
                        height: slotH
                    ))
                }
            }
            return result

        case .twin2x4:
            // Hai dải 4×1 song song trên cùng 1 tờ in (để cắt đôi làm 2 dải giống hệt nhau)
            let halfW = w * 0.5
            let padX = halfW * 0.068 * mScale
            let topPad = h * 0.032
            let footerH = h * 0.105
            let gapY = h * 0.014
            let slotW = halfW - padX * 2.0
            let slotH = (h - topPad - footerH - gapY * 3.0) / 4.0
            var result: [CGRect] = []
            // Cột trái (indices 0..3)
            for i in 0..<4 {
                result.append(CGRect(x: padX, y: topPad + CGFloat(i) * (slotH + gapY), width: slotW, height: slotH))
            }
            // Cột phải (indices 4..7 ánh xạ về photoIndex 0..3)
            for i in 0..<4 {
                result.append(CGRect(x: halfW + padX, y: topPad + CGFloat(i) * (slotH + gapY), width: slotW, height: slotH))
            }
            return result

        case .strip3x1:
            let padX = w * 0.072 * mScale
            let topPad = h * 0.042
            let footerH = h * 0.115
            let gapY = h * 0.018
            let slotW = w - padX * 2.0
            let availH = h - topPad - footerH - gapY * 2.0
            let slotH = availH / 3.0
            return (0..<3).map { i in
                CGRect(x: padX, y: topPad + CGFloat(i) * (slotH + gapY), width: slotW, height: slotH)
            }

        case .grid2x2:
            let padX = w * 0.056 * mScale
            let topPad = h * 0.048
            let footerH = h * 0.130
            let gapX = w * 0.028
            let gapY = h * 0.020
            let slotW = (w - padX * 2.0 - gapX) * 0.5
            let slotH = (h - topPad - footerH - gapY) * 0.5
            var result: [CGRect] = []
            for r in 0..<2 {
                for c in 0..<2 {
                    result.append(CGRect(
                        x: padX + CGFloat(c) * (slotW + gapX),
                        y: topPad + CGFloat(r) * (slotH + gapY),
                        width: slotW,
                        height: slotH
                    ))
                }
            }
            return result

        case .couple2x1:
            let padX = w * 0.064 * mScale
            let topPad = h * 0.048
            let footerH = h * 0.140
            let gapY = h * 0.022
            let slotW = w - padX * 2.0
            let slotH = (h - topPad - footerH - gapY) * 0.5
            return (0..<2).map { i in
                CGRect(x: padX, y: topPad + CGFloat(i) * (slotH + gapY), width: slotW, height: slotH)
            }

        case .mini6Cut:
            let padX = w * 0.054 * mScale
            let topPad = h * 0.044
            let footerH = h * 0.115
            let gapX = w * 0.028
            let gapY = h * 0.018
            let slotW = (w - padX * 2.0 - gapX) * 0.5
            let slotH = (h - topPad - footerH - gapY * 2.0) / 3.0
            var result: [CGRect] = []
            for r in 0..<3 {
                for c in 0..<2 {
                    result.append(CGRect(
                        x: padX + CGFloat(c) * (slotW + gapX),
                        y: topPad + CGFloat(r) * (slotH + gapY),
                        width: slotW,
                        height: slotH
                    ))
                }
            }
            return result

        case .photoTime6Cut:
            // Chuẩn Photo Time 6CUTS Hàn Quốc: thanh tiêu đề đậm phía trên + 2 cột × 3 hàng sát mảnh hiện đại
            let padX = w * 0.044 * mScale
            let topHeaderH = h * 0.104
            let bottomPad = h * 0.044
            let gapX = w * 0.013
            let gapY = h * 0.009
            let slotW = (w - padX * 2.0 - gapX) * 0.5
            let slotH = (h - topHeaderH - bottomPad - gapY * 2.0) / 3.0
            var result: [CGRect] = []
            for r in 0..<3 {
                for c in 0..<2 {
                    result.append(CGRect(
                        x: padX + CGFloat(c) * (slotW + gapX),
                        y: topHeaderH + CGFloat(r) * (slotH + gapY),
                        width: slotW,
                        height: slotH
                    ))
                }
            }
            return result

        case .polaroidSingle:
            let padX = w * 0.068 * mScale
            let topPad = w * 0.068 * mScale
            let footerH = h * 0.215
            return [CGRect(x: padX, y: topPad, width: w - padX * 2.0, height: h - topPad - footerH)]

        case .polaroidClassic:
            // Chuẩn Polaroid vuông 960×960 trên khổ 1080×1300 kèm phần cằm ký tên >= 220px
            let padX = w * (60.0 / 1080.0) * mScale
            let topPad = w * (60.0 / 1080.0) * mScale
            let minChinH = h * (220.0 / 1300.0)
            let slotW = max(1.0, w - padX * 2.0)
            let slotH = min(slotW, max(1.0, h - topPad - minChinH))
            let centeredX = (w - slotH) * 0.5
            let side = min(slotW, slotH)
            return [CGRect(x: side < slotW ? centeredX : padX, y: topPad, width: side, height: side)]

        case .editorial3:
            // Bố cục tạp chí 3 khung (1200×1600): 1 ảnh chính ngang phía trên + 2 ảnh cân đối phía dưới + footer gọn
            let padX = w * 0.055 * mScale
            let topPad = h * 0.060
            let footerH = h * 0.115
            let gapX = w * 0.024
            let gapY = h * 0.018
            let contentW = max(1.0, w - padX * 2.0)
            let availH = max(1.0, h - topPad - footerH - gapY)
            let heroH = availH * 0.54
            let subH = max(1.0, availH - heroH)
            let subW = max(1.0, (contentW - gapX) * 0.5)
            let heroRect = CGRect(x: padX, y: topPad, width: contentW, height: heroH)
            let bottomY = topPad + heroH + gapY
            let leftRect = CGRect(x: padX, y: bottomY, width: subW, height: subH)
            let rightRect = CGRect(x: padX + subW + gapX, y: bottomY, width: subW, height: subH)
            return [heroRect, leftRect, rightRect]
        }
    }
}

// MARK: - Photobooth Frame Categories & 72 Authentic Editorial / Studio Frames
public enum PhotoboothFrameCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case all = "Tất cả"
    case koreanStudio = "Hàn & Studio"
    case coquetteCute = "Dễ thương"
    case y2kCyber = "Y2K & Nhạc"
    case retroFilm = "Phim & Cổ điển"
    case editorialTicket = "Vé & Tạp chí"

    public var id: String { rawValue }
}

public enum PhotoboothFrameStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    // 25 khung gốc
    case oldmoonWhite = "oldmoon_white"
    case photoismObsidian = "photoism_obsidian"
    case christmasCrimsonDoodle = "christmas_crimson_doodle"
    case vietnamSeptember2 = "vietnam_september_2"
    case boardingPass = "boarding_pass"
    case denimScrapbook = "denim_scrapbook"
    case starryVelvet = "starry_velvet"
    case coquettePinstripe = "coquette_pinstripe"
    case pinkPlushRibbon = "pink_plush_ribbon"
    case kodak35mmSprocket = "kodak_35mm"
    case matchaGarden = "matcha_garden"
    case y2kBrushedChrome = "y2k_chrome"
    case lavenderWatercolor = "lavender_watercolor"
    case vintageKraftPaper = "vintage_kraft"
    case dailyNewspaper = "daily_newspaper"
    case vintageCinemaTicket = "cinema_ticket"
    case thermalReceipt = "thermal_receipt"
    case cafeGingham = "cafe_gingham"
    case life4CutsCream = "life4cuts_cream"
    case haruSkyBlue = "haru_sky_blue"
    case butterCream = "butter_cream"
    case coquetteSilkRibbon = "coquette_ribbon"
    case berryNightFlash = "berry_night"
    case cocoaVintage = "cocoa_vintage"
    case sunsetSilk = "sunset_silk"
    case softPearl = "soft_pearl"
    // 25 khung mở rộng mới (Tổng cộng 50 khung đa dạng phong cách)
    case seoulSubwaySign = "seoul_subway"
    case y2kFlipPhone = "y2k_flip_phone"
    case musicPlayerCard = "music_player"
    case strawberryMilkCarton = "strawberry_milk"
    case checkerboardRetro = "checkerboard_retro"
    case polaroidGalleryNote = "gallery_note"
    case passportStamp = "passport_stamp"
    case cherryBlossomSpring = "cherry_blossom"
    case cyberMatrixNeon = "cyber_matrix"
    case frenchPatisserie = "french_patisserie"
    case matchaLatteMenu = "matcha_menu"
    case vintagePostcard = "vintage_postcard"
    case cassetteMixtape = "cassette_mixtape"
    case magazineCoverEditorial = "magazine_cover"
    case heartLaceRed = "heart_lace_red"
    case cloudsDaydream = "clouds_daydream"
    case monochromeGallery = "monochrome_gallery"
    case honeyButterBear = "honey_butter"
    case midnightDisco = "midnight_disco"
    case pistachioGelato = "pistachio_gelato"
    case oldBookPage = "old_book_page"
    case filmContactSheet = "film_contact_sheet"
    case peachSodaPop = "peach_soda_pop"
    case royalVelvetGold = "royal_velvet_gold"
    case minimalGridNotebook = "grid_notebook"
    // 6 khung Korean Studio Matte mới
    case seoulMilk = "seoul_milk"
    case seoulCloudBlue = "seoul_cloud_blue"
    case seoulButterCream = "seoul_butter_cream"
    case seoulSageMatte = "seoul_sage_matte"
    case seoulCocoaMatte = "seoul_cocoa_matte"
    case seoulGraphite = "seoul_graphite"
    // 12 khung Studio Textures vật liệu thật (StudioTextures/pb_studio_tex_*.jpg)
    case studioMarbleWhite = "studio_marble_white"
    case studioWashiCream = "studio_washi_cream"
    case studioThermalReceipt = "studio_thermal_receipt"
    case studioNewsprint = "studio_newsprint"
    case studioBrushedChrome = "studio_brushed_chrome"
    case studioHologramPearl = "studio_hologram_pearl"
    case studioVelvetNoir = "studio_velvet_noir"
    case studioGridBlueprint = "studio_grid_blueprint"
    case studioTerracottaPaper = "studio_terracotta_paper"
    case studioSilkRose = "studio_silk_rose"
    case studioFilmNegative = "studio_film_negative"
    case studioLinenSand = "studio_linen_sand"
    // 4 khung Editorial / Print Classics mới
    case editorialMonograph = "editorial_monograph"
    case cinemaAnamorphic = "cinema_anamorphic"
    case postcardAirMail = "postcard_airmail"
    case galleryExhibition = "gallery_exhibition"
    // 8 khung AI Studio Craft mới (CraftFrames/pb_craft_frame_*.jpg — chất liệu tinh tế, thân thiện, không AI hóa)
    case craftCocoaStars = "craft_cocoa_stars"
    case craftGinghamBlue = "craft_gingham_blue"
    case craftGinghamPink = "craft_gingham_pink"
    case craftGinghamButter = "craft_gingham_butter"
    case craftBlushSatin = "craft_blush_satin"
    case craftElevatorSteel = "craft_elevator_steel"
    case craftMidnightStars = "craft_midnight_stars"
    case craftCrimsonVelvet = "craft_crimson_velvet"
    case customAITexture = "custom_ai"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .oldmoonWhite: return "Trắng Oldmoon"
        case .photoismObsidian: return "Đen Life4Cuts"
        case .christmasCrimsonDoodle: return "Giáng Sinh Đỏ"
        case .vietnamSeptember2: return "Việt Nam 2/9"
        case .boardingPass: return "Vé Máy Bay"
        case .denimScrapbook: return "Denim Story"
        case .starryVelvet: return "Đêm Sao Velvet"
        case .coquettePinstripe: return "Sọc Ren Xanh"
        case .pinkPlushRibbon: return "Hồng Trái Tim"
        case .kodak35mmSprocket: return "Phim 35mm"
        case .matchaGarden: return "Lanh Matcha"
        case .y2kBrushedChrome: return "Bạc Foil Y2K"
        case .lavenderWatercolor: return "Mây Lavender"
        case .vintageKraftPaper: return "Giấy Kraft"
        case .dailyNewspaper: return "Báo Giấy"
        case .vintageCinemaTicket: return "Vé Rạp Phim"
        case .thermalReceipt: return "Hóa Đơn Nhiệt"
        case .cafeGingham: return "Caro Bánh"
        case .life4CutsCream: return "Kem Studio"
        case .haruSkyBlue: return "Xanh Haru"
        case .butterCream: return "Vàng Bơ"
        case .coquetteSilkRibbon: return "Hồng Lụa"
        case .berryNightFlash: return "Đỏ Rượu Đêm"
        case .cocoaVintage: return "Nâu Cacao"
        case .sunsetSilk: return "Hoàng Hôn"
        case .softPearl: return "Trắng Ngọc"
        case .seoulSubwaySign: return "Ga Tàu Seoul"
        case .y2kFlipPhone: return "Máy Gập Y2K"
        case .musicPlayerCard: return "Nhạc Vinyl"
        case .strawberryMilkCarton: return "Hộp Sữa Dâu"
        case .checkerboardRetro: return "Caro Đen Trắng"
        case .polaroidGalleryNote: return "Triển Lãm"
        case .passportStamp: return "Hộ Chiếu"
        case .cherryBlossomSpring: return "Hoa Anh Đào"
        case .cyberMatrixNeon: return "Cyber Neon"
        case .frenchPatisserie: return "Tiệm Bánh Paris"
        case .matchaLatteMenu: return "Menu Matcha"
        case .vintagePostcard: return "Bưu Thiếp Cổ"
        case .cassetteMixtape: return "Băng Cassette"
        case .magazineCoverEditorial: return "Bìa Tạp Chí"
        case .heartLaceRed: return "Ren Đỏ"
        case .cloudsDaydream: return "Trời Mây Trắng"
        case .monochromeGallery: return "Xám Kiến Trúc"
        case .honeyButterBear: return "Bơ Mật Ong"
        case .midnightDisco: return "Đêm Disco"
        case .pistachioGelato: return "Kem Pistachio"
        case .oldBookPage: return "Trang Sách Cổ"
        case .filmContactSheet: return "Bản In Phim"
        case .peachSodaPop: return "Soda Đào"
        case .royalVelvetGold: return "Nhung Hoàng Gia"
        case .minimalGridNotebook: return "Sổ Ô Ly Muji"
        case .seoulMilk: return "Sữa Seoul"
        case .seoulCloudBlue: return "Mây Xanh Seoul"
        case .seoulButterCream: return "Kem Bơ Seoul"
        case .seoulSageMatte: return "Xô Thơm Lì"
        case .seoulCocoaMatte: return "Cacao Lì"
        case .seoulGraphite: return "Than Chì Seoul"
        case .studioMarbleWhite: return "Đá Cẩm Thạch"
        case .studioWashiCream: return "Giấy Washi"
        case .studioThermalReceipt: return "Giấy In Nhiệt"
        case .studioNewsprint: return "Giấy Báo In"
        case .studioBrushedChrome: return "Nhôm Xước"
        case .studioHologramPearl: return "Ngọc Trai Holo"
        case .studioVelvetNoir: return "Nhung Đen"
        case .studioGridBlueprint: return "Giấy Kiến Trúc"
        case .studioTerracottaPaper: return "Giấy Đất Nung"
        case .studioSilkRose: return "Lụa Hồng Phấn"
        case .studioFilmNegative: return "Phim Âm Bản"
        case .studioLinenSand: return "Vải Lanh Cát"
        case .editorialMonograph: return "Tập Ảnh Studio"
        case .cinemaAnamorphic: return "Điện Ảnh 35mm"
        case .postcardAirMail: return "Thư Hàng Không"
        case .galleryExhibition: return "Phòng Tranh"
        case .craftCocoaStars: return "Sao Cacao"
        case .craftGinghamBlue: return "Caro Xanh Haru"
        case .craftGinghamPink: return "Caro Hồng Dâu"
        case .craftGinghamButter: return "Caro Kem Bơ"
        case .craftBlushSatin: return "Rèm Hồng Nhũ"
        case .craftElevatorSteel: return "Thang Máy Inox"
        case .craftMidnightStars: return "Đêm Sao Studio"
        case .craftCrimsonVelvet: return "Nhung Đỏ Rạp"
        case .customAITexture: return "AI Thiết Kế"
        }
    }

    public var category: PhotoboothFrameCategory {
        switch self {
        case .oldmoonWhite, .photoismObsidian, .life4CutsCream, .haruSkyBlue, .softPearl, .matchaGarden, .sunsetSilk, .seoulSubwaySign, .monochromeGallery, .minimalGridNotebook,
             .seoulMilk, .seoulCloudBlue, .seoulButterCream, .seoulSageMatte, .seoulCocoaMatte, .seoulGraphite,
             .studioMarbleWhite, .studioWashiCream, .studioVelvetNoir, .studioLinenSand,
             .craftCocoaStars, .craftGinghamBlue, .craftGinghamButter, .craftElevatorSteel, .craftMidnightStars, .customAITexture:
            return .koreanStudio
        case .coquettePinstripe, .pinkPlushRibbon, .lavenderWatercolor, .cafeGingham, .butterCream, .coquetteSilkRibbon, .strawberryMilkCarton, .cherryBlossomSpring, .heartLaceRed, .cloudsDaydream, .honeyButterBear, .pistachioGelato, .peachSodaPop,
             .studioSilkRose, .craftGinghamPink, .craftBlushSatin, .christmasCrimsonDoodle:
            return .coquetteCute
        case .denimScrapbook, .starryVelvet, .y2kBrushedChrome, .y2kFlipPhone, .musicPlayerCard, .checkerboardRetro, .cyberMatrixNeon, .cassetteMixtape, .midnightDisco,
             .studioBrushedChrome, .studioHologramPearl:
            return .y2kCyber
        case .kodak35mmSprocket, .vintageKraftPaper, .berryNightFlash, .cocoaVintage, .oldBookPage, .filmContactSheet, .royalVelvetGold, .frenchPatisserie,
             .studioTerracottaPaper, .studioFilmNegative, .cinemaAnamorphic, .craftCrimsonVelvet:
            return .retroFilm
        case .boardingPass, .dailyNewspaper, .vintageCinemaTicket, .thermalReceipt, .polaroidGalleryNote, .passportStamp, .matchaLatteMenu, .vintagePostcard, .magazineCoverEditorial,
             .studioThermalReceipt, .studioNewsprint, .studioGridBlueprint, .editorialMonograph, .postcardAirMail, .galleryExhibition, .vietnamSeptember2:
            return .editorialTicket
        }
    }

    public var bundledTextureFilename: String? {
        switch self {
        case .denimScrapbook: return "pb_tex_denim.jpg"
        case .coquettePinstripe: return "pb_tex_pinstripe.jpg"
        case .starryVelvet: return "pb_tex_starry.jpg"
        case .pinkPlushRibbon: return "pb_tex_pink_hearts.jpg"
        case .matchaGarden: return "pb_tex_matcha_linen.jpg"
        case .y2kBrushedChrome: return "pb_tex_silver_foil.jpg"
        case .lavenderWatercolor: return "pb_tex_lavender_wash.jpg"
        case .vintageKraftPaper: return "pb_tex_kraft_cream.jpg"
        case .studioMarbleWhite: return "StudioTextures/pb_studio_tex_marble_white.jpg"
        case .studioWashiCream: return "StudioTextures/pb_studio_tex_washi_cream.jpg"
        case .studioThermalReceipt: return "StudioTextures/pb_studio_tex_thermal_receipt.jpg"
        case .studioNewsprint: return "StudioTextures/pb_studio_tex_newsprint.jpg"
        case .studioBrushedChrome: return "StudioTextures/pb_studio_tex_brushed_chrome.jpg"
        case .studioHologramPearl: return "StudioTextures/pb_studio_tex_hologram_pearl.jpg"
        case .studioVelvetNoir: return "StudioTextures/pb_studio_tex_velvet_noir.jpg"
        case .studioGridBlueprint: return "StudioTextures/pb_studio_tex_grid_blueprint.jpg"
        case .studioTerracottaPaper: return "StudioTextures/pb_studio_tex_terracotta_paper.jpg"
        case .studioSilkRose: return "StudioTextures/pb_studio_tex_silk_rose.jpg"
        case .studioFilmNegative: return "StudioTextures/pb_studio_tex_film_negative.jpg"
        case .studioLinenSand: return "StudioTextures/pb_studio_tex_linen_sand.jpg"
        case .craftCocoaStars: return "CraftFrames/pb_craft_frame_cocoa_stars.jpg"
        case .craftGinghamBlue: return "CraftFrames/pb_craft_frame_gingham_blue.jpg"
        case .craftGinghamPink: return "CraftFrames/pb_craft_frame_gingham_pink.jpg"
        case .craftGinghamButter: return "CraftFrames/pb_craft_frame_gingham_butter.jpg"
        case .craftBlushSatin: return "CraftFrames/pb_craft_frame_blush_satin.jpg"
        case .craftElevatorSteel: return "CraftFrames/pb_craft_frame_elevator_steel.jpg"
        case .craftMidnightStars: return "CraftFrames/pb_craft_frame_midnight_stars.jpg"
        case .craftCrimsonVelvet: return "CraftFrames/pb_craft_frame_crimson_velvet.jpg"
        case .christmasCrimsonDoodle: return "CraftFrames/pb_craft_frame_christmas_red.jpg"
        case .vietnamSeptember2: return "CraftFrames/pb_craft_frame_vietnam_kraft.jpg"
        default: return nil
        }
    }

    public var usesLightInk: Bool {
        switch self {
        case .photoismObsidian, .christmasCrimsonDoodle, .boardingPass, .starryVelvet, .kodak35mmSprocket, .berryNightFlash, .cocoaVintage, .denimScrapbook,
             .musicPlayerCard, .passportStamp, .cyberMatrixNeon, .heartLaceRed, .monochromeGallery, .midnightDisco, .filmContactSheet, .royalVelvetGold,
             .seoulCocoaMatte, .seoulGraphite, .studioVelvetNoir, .studioFilmNegative, .cinemaAnamorphic,
             .craftCocoaStars, .craftMidnightStars, .craftCrimsonVelvet:
            return true
        default:
            return false
        }
    }

    /// Mọi khung in đều hỗ trợ thêm mã QR Studio ở chân trang hoặc góc trên.
    /// Thuộc tính này giữ tương thích ngược cho nhóm khung phong cách vé / hóa đơn / báo in.
    public var supportsIntrinsicQRStamp: Bool {
        switch self {
        case .boardingPass, .thermalReceipt, .studioThermalReceipt, .vintageCinemaTicket,
             .dailyNewspaper, .studioNewsprint, .editorialMonograph, .galleryExhibition, .postcardAirMail:
            return true
        default:
            return false
        }
    }

    /// Tông mực đậm tối ưu tương phản (> 14:1 trên nền thẻ QR sáng) hòa hợp với bảng màu từng khung in.
    public var qrInkRGB: (r: CGFloat, g: CGFloat, b: CGFloat) {
        switch self {
        case .denimScrapbook, .starryVelvet, .coquettePinstripe, .haruSkyBlue,
             .seoulCloudBlue, .cloudsDaydream, .studioGridBlueprint, .craftGinghamBlue,
             .craftMidnightStars, .seoulSubwaySign, .y2kBrushedChrome, .y2kFlipPhone,
             .craftElevatorSteel, .studioBrushedChrome:
            return (0.07, 0.11, 0.21) // Deep Studio Navy
        case .pinkPlushRibbon, .cafeGingham, .coquetteSilkRibbon, .berryNightFlash,
             .strawberryMilkCarton, .cherryBlossomSpring, .frenchPatisserie, .heartLaceRed,
             .peachSodaPop, .studioSilkRose, .craftGinghamPink, .craftBlushSatin,
             .craftCrimsonVelvet, .christmasCrimsonDoodle, .vintageCinemaTicket:
            return (0.20, 0.08, 0.12) // Deep Berry Burgundy
        case .matchaGarden, .matchaLatteMenu, .pistachioGelato, .seoulSageMatte:
            return (0.08, 0.17, 0.12) // Deep Forest Ink
        case .vintageKraftPaper, .life4CutsCream, .butterCream, .cocoaVintage,
             .sunsetSilk, .honeyButterBear, .oldBookPage, .seoulButterCream,
             .seoulCocoaMatte, .studioWashiCream, .studioTerracottaPaper, .studioLinenSand,
             .royalVelvetGold, .craftCocoaStars, .craftGinghamButter,
             .postcardAirMail, .vintagePostcard, .vietnamSeptember2:
            return (0.16, 0.11, 0.09) // Deep Espresso Ink
        case .lavenderWatercolor, .midnightDisco, .studioHologramPearl:
            return (0.14, 0.09, 0.22) // Deep Plum Indigo
        default:
            return (0.06, 0.06, 0.08) // Crisp Studio Obsidian
        }
    }

    public var swatchColors: [Color] {
        switch self {
        case .oldmoonWhite: return [Color(red: 0.99, green: 0.99, blue: 0.99), Color(red: 0.94, green: 0.94, blue: 0.94)]
        case .photoismObsidian: return [Color(red: 0.06, green: 0.06, blue: 0.07), Color(red: 0.14, green: 0.14, blue: 0.16)]
        case .christmasCrimsonDoodle: return [Color(red: 0.67, green: 0.11, blue: 0.14), Color(red: 0.54, green: 0.08, blue: 0.10)]
        case .vietnamSeptember2: return [Color(red: 0.91, green: 0.86, blue: 0.76), Color(red: 0.78, green: 0.14, blue: 0.17)]
        case .boardingPass: return [Color(red: 0.14, green: 0.15, blue: 0.18), Color(red: 0.24, green: 0.26, blue: 0.30)]
        case .denimScrapbook: return [Color(red: 0.45, green: 0.58, blue: 0.72), Color(red: 0.28, green: 0.40, blue: 0.54)]
        case .starryVelvet: return [Color(red: 0.06, green: 0.09, blue: 0.20), Color(red: 0.14, green: 0.19, blue: 0.35)]
        case .coquettePinstripe: return [Color(red: 0.84, green: 0.91, blue: 0.96), Color(red: 0.97, green: 0.96, blue: 0.92)]
        case .pinkPlushRibbon: return [Color(red: 0.99, green: 0.87, blue: 0.90), Color(red: 0.95, green: 0.77, blue: 0.83)]
        case .kodak35mmSprocket: return [Color(red: 0.06, green: 0.06, blue: 0.06), Color(red: 0.88, green: 0.62, blue: 0.22)]
        case .matchaGarden: return [Color(red: 0.78, green: 0.84, blue: 0.70), Color(red: 0.64, green: 0.72, blue: 0.56)]
        case .y2kBrushedChrome: return [Color(red: 0.82, green: 0.84, blue: 0.88), Color(red: 0.58, green: 0.61, blue: 0.66)]
        case .lavenderWatercolor: return [Color(red: 0.88, green: 0.85, blue: 0.97), Color(red: 0.80, green: 0.86, blue: 0.98)]
        case .vintageKraftPaper: return [Color(red: 0.95, green: 0.91, blue: 0.83), Color(red: 0.87, green: 0.81, blue: 0.70)]
        case .dailyNewspaper: return [Color(red: 0.92, green: 0.89, blue: 0.83), Color(red: 0.28, green: 0.26, blue: 0.24)]
        case .vintageCinemaTicket: return [Color(red: 0.94, green: 0.88, blue: 0.76), Color(red: 0.64, green: 0.22, blue: 0.20)]
        case .thermalReceipt: return [Color(red: 0.98, green: 0.98, blue: 0.97), Color(red: 0.20, green: 0.22, blue: 0.24)]
        case .cafeGingham: return [Color(red: 0.98, green: 0.95, blue: 0.94), Color(red: 0.86, green: 0.42, blue: 0.44)]
        case .life4CutsCream: return [Color(red: 0.97, green: 0.95, blue: 0.91), Color(red: 0.90, green: 0.87, blue: 0.82)]
        case .haruSkyBlue: return [Color(red: 0.82, green: 0.90, blue: 0.97), Color(red: 0.68, green: 0.82, blue: 0.94)]
        case .butterCream: return [Color(red: 0.98, green: 0.93, blue: 0.72), Color(red: 0.95, green: 0.87, blue: 0.60)]
        case .coquetteSilkRibbon: return [Color(red: 0.98, green: 0.88, blue: 0.90), Color(red: 0.92, green: 0.74, blue: 0.79)]
        case .berryNightFlash: return [Color(red: 0.24, green: 0.05, blue: 0.09), Color(red: 0.48, green: 0.10, blue: 0.16)]
        case .cocoaVintage: return [Color(red: 0.24, green: 0.17, blue: 0.14), Color(red: 0.36, green: 0.26, blue: 0.21)]
        case .sunsetSilk: return [Color(red: 0.98, green: 0.82, blue: 0.70), Color(red: 0.94, green: 0.62, blue: 0.56)]
        case .softPearl: return [Color(red: 0.99, green: 0.99, blue: 0.99), Color(red: 0.93, green: 0.93, blue: 0.95)]
        case .seoulSubwaySign: return [Color(red: 0.95, green: 0.97, blue: 0.95), Color(red: 0.18, green: 0.64, blue: 0.36)]
        case .y2kFlipPhone: return [Color(red: 0.86, green: 0.89, blue: 0.94), Color(red: 0.62, green: 0.71, blue: 0.85)]
        case .musicPlayerCard: return [Color(red: 0.10, green: 0.11, blue: 0.15), Color(red: 0.20, green: 0.24, blue: 0.32)]
        case .strawberryMilkCarton: return [Color(red: 0.99, green: 0.91, blue: 0.93), Color(red: 0.95, green: 0.55, blue: 0.67)]
        case .checkerboardRetro: return [Color(red: 0.96, green: 0.95, blue: 0.92), Color(red: 0.15, green: 0.15, blue: 0.16)]
        case .polaroidGalleryNote: return [Color(red: 0.97, green: 0.96, blue: 0.93), Color(red: 0.84, green: 0.82, blue: 0.77)]
        case .passportStamp: return [Color(red: 0.10, green: 0.16, blue: 0.28), Color(red: 0.78, green: 0.65, blue: 0.38)]
        case .cherryBlossomSpring: return [Color(red: 0.99, green: 0.92, blue: 0.95), Color(red: 0.95, green: 0.78, blue: 0.85)]
        case .cyberMatrixNeon: return [Color(red: 0.05, green: 0.08, blue: 0.12), Color(red: 0.16, green: 0.78, blue: 0.86)]
        case .frenchPatisserie: return [Color(red: 0.98, green: 0.95, blue: 0.88), Color(red: 0.82, green: 0.68, blue: 0.42)]
        case .matchaLatteMenu: return [Color(red: 0.94, green: 0.96, blue: 0.90), Color(red: 0.48, green: 0.64, blue: 0.42)]
        case .vintagePostcard: return [Color(red: 0.96, green: 0.93, blue: 0.86), Color(red: 0.75, green: 0.26, blue: 0.26)]
        case .cassetteMixtape: return [Color(red: 0.95, green: 0.92, blue: 0.85), Color(red: 0.88, green: 0.46, blue: 0.24)]
        case .magazineCoverEditorial: return [Color(red: 0.98, green: 0.97, blue: 0.96), Color(red: 0.14, green: 0.14, blue: 0.15)]
        case .heartLaceRed: return [Color(red: 0.56, green: 0.09, blue: 0.15), Color(red: 0.38, green: 0.05, blue: 0.09)]
        case .cloudsDaydream: return [Color(red: 0.80, green: 0.91, blue: 0.99), Color(red: 0.95, green: 0.98, blue: 1.00)]
        case .monochromeGallery: return [Color(red: 0.16, green: 0.16, blue: 0.17), Color(red: 0.09, green: 0.09, blue: 0.10)]
        case .honeyButterBear: return [Color(red: 0.99, green: 0.93, blue: 0.75), Color(red: 0.88, green: 0.65, blue: 0.32)]
        case .midnightDisco: return [Color(red: 0.09, green: 0.08, blue: 0.18), Color(red: 0.46, green: 0.44, blue: 0.64)]
        case .pistachioGelato: return [Color(red: 0.86, green: 0.94, blue: 0.82), Color(red: 0.68, green: 0.84, blue: 0.64)]
        case .oldBookPage: return [Color(red: 0.93, green: 0.88, blue: 0.78), Color(red: 0.76, green: 0.68, blue: 0.55)]
        case .filmContactSheet: return [Color(red: 0.08, green: 0.08, blue: 0.08), Color(red: 0.78, green: 0.22, blue: 0.20)]
        case .peachSodaPop: return [Color(red: 0.99, green: 0.88, blue: 0.82), Color(red: 0.97, green: 0.68, blue: 0.62)]
        case .royalVelvetGold: return [Color(red: 0.32, green: 0.06, blue: 0.11), Color(red: 0.82, green: 0.67, blue: 0.34)]
        case .minimalGridNotebook: return [Color(red: 0.98, green: 0.98, blue: 0.96), Color(red: 0.82, green: 0.85, blue: 0.88)]
        case .seoulMilk: return [Color(red: 0.98, green: 0.97, blue: 0.95), Color(red: 0.94, green: 0.92, blue: 0.89)]
        case .seoulCloudBlue: return [Color(red: 0.87, green: 0.91, blue: 0.94), Color(red: 0.80, green: 0.86, blue: 0.91)]
        case .seoulButterCream: return [Color(red: 0.97, green: 0.94, blue: 0.84), Color(red: 0.93, green: 0.88, blue: 0.74)]
        case .seoulSageMatte: return [Color(red: 0.86, green: 0.89, blue: 0.84), Color(red: 0.79, green: 0.83, blue: 0.76)]
        case .seoulCocoaMatte: return [Color(red: 0.24, green: 0.19, blue: 0.17), Color(red: 0.18, green: 0.14, blue: 0.12)]
        case .seoulGraphite: return [Color(red: 0.14, green: 0.14, blue: 0.16), Color(red: 0.09, green: 0.10, blue: 0.11)]
        case .studioMarbleWhite: return [Color(red: 0.96, green: 0.96, blue: 0.95), Color(red: 0.87, green: 0.87, blue: 0.86)]
        case .studioWashiCream: return [Color(red: 0.96, green: 0.94, blue: 0.89), Color(red: 0.90, green: 0.87, blue: 0.81)]
        case .studioThermalReceipt: return [Color(red: 0.97, green: 0.96, blue: 0.95), Color(red: 0.22, green: 0.22, blue: 0.24)]
        case .studioNewsprint: return [Color(red: 0.94, green: 0.92, blue: 0.88), Color(red: 0.24, green: 0.22, blue: 0.20)]
        case .studioBrushedChrome: return [Color(red: 0.79, green: 0.81, blue: 0.84), Color(red: 0.62, green: 0.65, blue: 0.69)]
        case .studioHologramPearl: return [Color(red: 0.92, green: 0.90, blue: 0.95), Color(red: 0.89, green: 0.94, blue: 0.96)]
        case .studioVelvetNoir: return [Color(red: 0.08, green: 0.08, blue: 0.09), Color(red: 0.16, green: 0.16, blue: 0.18)]
        case .studioGridBlueprint: return [Color(red: 0.95, green: 0.95, blue: 0.93), Color(red: 0.78, green: 0.82, blue: 0.86)]
        case .studioTerracottaPaper: return [Color(red: 0.85, green: 0.61, blue: 0.52), Color(red: 0.74, green: 0.49, blue: 0.40)]
        case .studioSilkRose: return [Color(red: 0.95, green: 0.87, blue: 0.89), Color(red: 0.90, green: 0.78, blue: 0.82)]
        case .studioFilmNegative: return [Color(red: 0.10, green: 0.09, blue: 0.08), Color(red: 0.85, green: 0.63, blue: 0.26)]
        case .studioLinenSand: return [Color(red: 0.91, green: 0.87, blue: 0.82), Color(red: 0.82, green: 0.78, blue: 0.72)]
        case .editorialMonograph: return [Color(red: 0.97, green: 0.96, blue: 0.94), Color(red: 0.15, green: 0.15, blue: 0.16)]
        case .cinemaAnamorphic: return [Color(red: 0.07, green: 0.07, blue: 0.08), Color(red: 0.84, green: 0.68, blue: 0.36)]
        case .postcardAirMail: return [Color(red: 0.96, green: 0.94, blue: 0.90), Color(red: 0.25, green: 0.39, blue: 0.60)]
        case .galleryExhibition: return [Color(red: 0.96, green: 0.96, blue: 0.95), Color(red: 0.82, green: 0.82, blue: 0.80)]
        case .craftCocoaStars: return [Color(red: 0.45, green: 0.35, blue: 0.29), Color(red: 0.29, green: 0.21, blue: 0.17)]
        case .craftGinghamBlue: return [Color(red: 0.72, green: 0.85, blue: 0.95), Color(red: 0.96, green: 0.95, blue: 0.91)]
        case .craftGinghamPink: return [Color(red: 0.94, green: 0.72, blue: 0.79), Color(red: 0.97, green: 0.95, blue: 0.92)]
        case .craftGinghamButter: return [Color(red: 0.95, green: 0.86, blue: 0.58), Color(red: 0.97, green: 0.96, blue: 0.91)]
        case .craftBlushSatin: return [Color(red: 0.96, green: 0.84, blue: 0.87), Color(red: 0.90, green: 0.74, blue: 0.78)]
        case .craftElevatorSteel: return [Color(red: 0.77, green: 0.79, blue: 0.82), Color(red: 0.52, green: 0.55, blue: 0.59)]
        case .craftMidnightStars: return [Color(red: 0.08, green: 0.10, blue: 0.13), Color(red: 0.18, green: 0.20, blue: 0.24)]
        case .craftCrimsonVelvet: return [Color(red: 0.38, green: 0.06, blue: 0.10), Color(red: 0.18, green: 0.02, blue: 0.04)]
        case .customAITexture: return [Color(red: 0.90, green: 0.75, blue: 0.44), Color(red: 0.54, green: 0.42, blue: 0.88)]
        }
    }
}

public enum PhotoboothPaperFinish: String, CaseIterable, Identifiable, Codable, Sendable {
    case mattePaper = "matte"
    case glossyBooth = "glossy"
    case filmGrain = "grain"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mattePaper: return "Giấy lì"
        case .glossyBooth: return "Bóng kính"
        case .filmGrain: return "Hạt phim"
        }
    }
}

public enum PhotoboothTimerOption: Int, CaseIterable, Identifiable, Codable, Sendable {
    case manual = 0
    case sec3 = 3
    case sec6 = 6
    case sec8 = 8
    case sec10 = 10

    public var id: Int { rawValue }

    public var badgeTitle: String {
        switch self {
        case .manual: return "Tay"
        case .sec3: return "3s"
        case .sec6: return "6s"
        case .sec8: return "8s"
        case .sec10: return "10s"
        }
    }
}

// MARK: - Gemini Photo AI Booth Presets & Built-In System Prompt Guardrail Engine

/// 10 mẫu Sticker AI 1 chạm (dùng sẵn System Prompt chuẩn Gemini Photo để người dùng không cần tự gõ câu lệnh phức tạp).
public enum PhotoboothAIStickerPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case catRibbon = "cat_ribbon"
    case cyberGlasses = "cyber_glasses"
    case teddyHeart = "teddy_heart"
    case princessCrown = "princess_crown"
    case matchaBoba = "matcha_boba"
    case bunnyPlushEars = "bunny_ears"
    case vintageCamera = "vintage_camera"
    case pinkTulips = "pink_tulips"
    case retroHeadphones = "retro_headphones"
    case chromeStarbow = "chrome_starbow"

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .catRibbon: return "Mèo trắng nơ hồng"
        case .cyberGlasses: return "Kính râm bạc Y2K"
        case .teddyHeart: return "Gấu bông ôm tim"
        case .princessCrown: return "Vương miện pha lê"
        case .matchaBoba: return "Trà sữa Matcha"
        case .bunnyPlushEars: return "Tai thỏ bông"
        case .vintageCamera: return "Máy ảnh phim cổ"
        case .pinkTulips: return "Bó hoa Tulip hồng"
        case .retroHeadphones: return "Tai nghe bạc Y2K"
        case .chromeStarbow: return "Nơ bạc ánh kim"
        }
    }

    public var anchorZone: PhotoboothStickerAnchorZone {
        switch self {
        case .catRibbon, .teddyHeart, .pinkTulips: return .shoulderBack
        case .cyberGlasses: return .eyeBridge
        case .princessCrown, .bunnyPlushEars, .retroHeadphones: return .headCrown
        case .chromeStarbow: return .hairTemple
        case .matchaBoba, .vintageCamera: return .safeCorner
        }
    }

    public var studioSubjectSpecification: String {
        switch self {
        case .catRibbon:
            return "a single adorable fluffy white kitten wearing a pastel pink satin bow tie, Korean photobooth prop style"
        case .cyberGlasses:
            return "a single sleek Y2K metallic chrome oval sunglasses prop with subtle silver reflection"
        case .teddyHeart:
            return "a single soft cream plush teddy bear holding a pastel pink fabric heart"
        case .princessCrown:
            return "a single delicate silver tiara crown with tiny clear crystal pearls"
        case .matchaBoba:
            return "a single aesthetic iced matcha latte cup with tapioca pearls and a cute striped straw"
        case .bunnyPlushEars:
            return "a single pair of fluffy white and blush pink plush bunny ears headband prop"
        case .vintageCamera:
            return "a single classic silver and black 35mm rangefinder film camera icon prop"
        case .pinkTulips:
            return "a single small bouquet of fresh pastel pink tulips wrapped in cream kraft paper with a satin ribbon"
        case .retroHeadphones:
            return "a single pair of retro Y2K silver metallic over-ear headphones"
        case .chromeStarbow:
            return "a single glossy silver metallic Y2K ribbon bow with a tiny four-point sparkle charm"
        }
    }
}

/// 10 mẫu Nền Khung In AI 1 chạm (System Prompt khóa chặt bề mặt giấy/vải phẳng, không chữ rác, không vẽ ô giả).
public enum PhotoboothAIFramePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case coquetteSilkLace = "coquette_silk_lace"
    case seoulMinimalLinen = "seoul_minimal_linen"
    case y2kDenimPatch = "y2k_denim_patch"
    case midnightStarVelvet = "midnight_star_velvet"
    case matchaBotanical = "matcha_botanical"
    case pastelGinghamNote = "pastel_gingham_note"
    case vintageNewsprint = "vintage_newsprint"
    case holoSilverFoil = "holo_silver_foil"
    case cherryBlossomWash = "cherry_blossom_wash"
    case burgundyStudioVelvet = "burgundy_studio_velvet"

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .coquetteSilkLace: return "Lụa hồng viền ren"
        case .seoulMinimalLinen: return "Vải lanh kem Hàn"
        case .y2kDenimPatch: return "Denim bạc Y2K"
        case .midnightStarVelvet: return "Nhung đêm sao bạc"
        case .matchaBotanical: return "Giấy trà xanh hoa nhí"
        case .pastelGinghamNote: return "Caro pastel bơ"
        case .vintageNewsprint: return "Giấy cổ điển ấm"
        case .holoSilverFoil: return "Bạc ánh kim Holo"
        case .cherryBlossomWash: return "Màu nước anh đào"
        case .burgundyStudioVelvet: return "Nhung đỏ Studio"
        }
    }

    public var surfaceSpecification: String {
        switch self {
        case .coquetteSilkLace:
            return "soft blush pink coquette brushed cotton paper with subtle tonal micro-ribbons and delicate ivory lace texture"
        case .seoulMinimalLinen:
            return "warm Korean photo studio ivory museum linen paper with fine woven organic fiber grain"
        case .y2kDenimPatch:
            return "authentic light-wash blue denim fabric texture with subtle diagonal twill weave and faint silver thread sheen"
        case .midnightStarVelvet:
            return "deep midnight navy velvet paper with tiny understated silver foil micro-star flecks"
        case .matchaBotanical:
            return "soft sage matcha green handmade deckle paper with subtle pressed botanical leaf fibers"
        case .pastelGinghamNote:
            return "warm butter-cream and pastel apricot micro-gingham woven picnic stationery pattern"
        case .vintageNewsprint:
            return "warm archival cream cotton parchment paper with subtle vintage letterpress paper grain"
        case .holoSilverFoil:
            return "brushed Y2K metallic silver Pearl matte foil cardstock with soft pearlescent gradient"
        case .cherryBlossomWash:
            return "airy sakura blush watercolor wash on cold-press cotton art paper with soft pastel cloud transitions"
        case .burgundyStudioVelvet:
            return "deep burgundy wine velvet matte studio cardstock with fine warm undertone"
        }
    }
}

public enum PhotoboothAIStylePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case koreanStudio = "korean_studio"
    case fujifilmJapanese = "fujifilm_japanese"
    case y2kDirectFlash = "y2k_direct_flash"
    case anime90s = "anime_90s"
    case pastelPorcelain = "pastel_porcelain"
    case watercolorEditorial = "watercolor"
    case magazineVogue = "magazine_vogue"
    case cyberNeonBooth = "cyber_neon_booth"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .koreanStudio: return "Studio Hàn (Life4Cuts)"
        case .fujifilmJapanese: return "Phim Nhật (Fujifilm)"
        case .y2kDirectFlash: return "Flash Y2K Cổ Điển"
        case .anime90s: return "Anime Thập Niên 90"
        case .pastelPorcelain: return "Sứ Pastel Trong Trẻo"
        case .watercolorEditorial: return "Màu Nước Nghệ Thuật"
        case .magazineVogue: return "Tạp Chí Đen Trắng"
        case .cyberNeonBooth: return "Cyber Neon Seoul"
        }
    }

    public var promptInstruction: String {
        switch self {
        case .koreanStudio:
            return "Enhance into an authentic Seoul Life4Cuts / Photoism high-end photo booth portrait with flattering diffused softbox beauty lighting, natural luminous porcelain skin texture, clean studio backdrop, and crisp catchlights in the eyes."
        case .fujifilmJapanese:
            return "Grade and refine into an authentic Japanese Fujifilm Pro 400H medium-format film portrait with airy pastel cyan-green highlights, delicate organic silver halide grain, and gentle warm skin tones."
        case .y2kDirectFlash:
            return "Restyle as a nostalgic early-2000s Y2K compact CCD camera direct-flash party booth photo with crisp specular highlights, rich contrast, and warm retro color science."
        case .anime90s:
            return "Redraw as a clean 1990s retro hand-painted Japanese cel anime portrait with soft film grain and warm highlights, while keeping every person's exact pose, glasses, hairstyle, expression, and outfit."
        case .pastelPorcelain:
            return "Transform into a dreamy soft pastel Korean editorial illustration portrait with silky lighting and harmonious pastel tones, strictly preserving facial likeness."
        case .watercolorEditorial:
            return "Transform into a delicate fine-art fashion editorial watercolor and ink portrait on cold-press cream paper, preserving exact facial likeness and pose."
        case .magazineVogue:
            return "Elevate into a timeless high-fashion monochrome silver-gelatin studio portrait with sculptural key lighting and rich tonal gradation, preserving exact facial identity."
        case .cyberNeonBooth:
            return "Relight as a stylish Hongdae futuristic neon photo booth portrait with soft cyan and magenta rim lighting on the hair and shoulders while keeping skin tones clean and natural."
        }
    }
}

/// Bộ chuẩn hóa System Prompt tự động cho Gemini Photo:
/// - Tự động dịch & làm giàu mọi từ khóa tiếng Việt ngắn/lộn xộn của người dùng thành câu lệnh chuẩn Studio.
/// - Áp hàng rào âm bản (Negative Guardrails) nghiêm ngặt để Gemini Photo không bao giờ vẽ chữ sai, watermark, hay làm biến dạng khuôn mặt.
public enum PhotoboothAISystemPromptEngine {
    private static let vietnameseKeywordDictionary: [(String, String)] = [
        ("mèo", "cute fluffy kitten"),
        ("chó", "cute puppy"),
        ("thỏ", "fluffy bunny rabbit"),
        ("gấu", "soft plush teddy bear"),
        ("nơ", "satin ribbon bow"),
        ("kính", "stylish Y2K sunglasses"),
        ("vương miện", "delicate crystal tiara crown"),
        ("hoa", "fresh pastel flower bouquet"),
        ("tulip", "pastel tulip flowers"),
        ("anh đào", "sakura cherry blossom"),
        ("trà sữa", "aesthetic boba milk tea cup"),
        ("matcha", "iced matcha latte"),
        ("cà phê", "iced latte coffee cup"),
        ("bánh", "pastel strawberry shortcake"),
        (" dâu", "sweet red strawberry"),
        ("cherry", "glossy twin cherries"),
        ("tim", "glossy pastel heart charm"),
        ("sao", "metallic chrome four-point star"),
        ("mây", "fluffy daydream cloud"),
        ("máy ảnh", "vintage 35mm film camera"),
        ("tai nghe", "retro Y2K silver headphones"),
        ("bướm", "holographic silver butterfly"),
        ("hồng", "soft blush pastel pink"),
        ("xanh", "airy pastel sky blue"),
        ("tím", "dreamy pastel lavender"),
        ("vàng", "warm butter cream yellow"),
        ("đen", "sleek matte obsidian black"),
        ("trắng", "clean pearl white"),
        ("bạc", "brushed metallic chrome silver"),
        ("đỏ", "deep cherry velvet red"),
        ("cổ điển", "vintage retro archival style"),
        ("dễ thương", "adorable Korean coquette aesthetic"),
        ("hàn quốc", "clean Seoul Life4Cuts photo studio style"),
        ("lấp lánh", "subtle sparkling crystal accents"),
        ("ren", "delicate ivory lace trim"),
        ("caro", "pastel gingham check pattern"),
        ("nhung", "rich matte velvet texture"),
        ("vải", "fine woven studio linen texture"),
        ("giấy", "tactile matte cotton print paper")
    ]

    /// Chuẩn hóa chuỗi người dùng nhập (loại bỏ ký tự nhiễu, tự động bổ sung ngữ nghĩa tiếng Anh nếu người dùng gõ tiếng Việt ngắn).
    public static func normalizeUserConcept(_ rawInput: String, fallbackConcept: String) -> String {
        let cleaned = rawInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        guard !cleaned.isEmpty else { return fallbackConcept }

        let lower = cleaned.lowercased()
        var mappedHints: [String] = []
        for (vi, en) in vietnameseKeywordDictionary where lower.contains(vi) {
            mappedHints.append(en)
        }
        let clippedUser = String(cleaned.prefix(90))
        if mappedHints.isEmpty {
            return clippedUser
        }
        return "\(clippedUser) (\(mappedHints.prefix(4).joined(separator: ", ")))"
    }

    /// System Prompt chuẩn Gemini Photo cho tạo Sticker tách nền Die-Cut.
    public static func composeStickerSystemPrompt(
        userInput: String,
        preset: PhotoboothAIStickerPreset? = nil
    ) -> String {
        let baseConcept: String
        if let preset, userInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            baseConcept = preset.studioSubjectSpecification
        } else {
            let fallback = preset?.studioSubjectSpecification ?? PhotoboothAIStickerPreset.catRibbon.studioSubjectSpecification
            baseConcept = normalizeUserConcept(userInput, fallbackConcept: fallback)
        }
        return """
        [SYSTEM INSTRUCTION — GEMINI PHOTO DIE-CUT STICKER STUDIO]:
        Generate ONE single centered die-cut photobooth prop sticker of: \(baseConcept).
        Visual Rules:
        1. Style: High-craft tactile Korean Life4Cuts / Photoism vinyl sticker prop with clean silhouette, soft studio lighting, and charming physical detail.
        2. Background: Pure flat solid #FFFFFF white background with at least 18% empty white padding around all sides so foreground masking is 100% clean.
        3. Strict Negative Guardrails: STRICTLY NO text, NO letters, NO numbers, NO watermarks, NO logos, NO human faces, NO multiple scattered items, NO background room or table, NO cropped edges.
        """
    }

    /// System Prompt chuẩn Gemini Photo cho tạo Nền Khung In 300 DPI.
    public static func composeFrameSystemPrompt(
        userInput: String,
        preset: PhotoboothAIFramePreset? = nil,
        harmonyDescription: String
    ) -> String {
        let baseSurface: String
        if let preset, userInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            baseSurface = preset.surfaceSpecification
        } else {
            let fallback = preset?.surfaceSpecification ?? PhotoboothAIFramePreset.seoulMinimalLinen.surfaceSpecification
            baseSurface = normalizeUserConcept(userInput, fallbackConcept: fallback)
        }
        return """
        [SYSTEM INSTRUCTION — GEMINI PHOTO PRINT BORDER SURFACE STUDIO]:
        Generate a seamless top-down flat-lay physical print paper or fabric background texture: \(baseSurface), harmonized with subtle tones near \(harmonyDescription).
        Visual Rules:
        1. Style: Authentic Korean photobooth print border surface, uniform edge-to-edge flat lighting, subtle tactile paper/fabric grain suitable for framing portraits.
        2. Strict Negative Guardrails: STRICTLY NO photo frames, NO empty cutout boxes, NO rectangles, NO text, NO typography, NO letters, NO numbers, NO people, NO faces, NO watermarks, NO 3D perspective angle.
        """
    }

    /// System Prompt chuẩn Gemini Photo cho chuyển đổi Chân Dung Booth (giữ nguyên danh tính khuôn mặt 100%).
    public static func composePortraitSystemPrompt(style: PhotoboothAIStylePreset) -> String {
        return """
        [SYSTEM INSTRUCTION — GEMINI PHOTO BOOTH PORTRAIT ENGINE]:
        Task: \(style.promptInstruction)
        Identity & Geometry Guardrails:
        1. Strictly preserve the exact number of people, their facial identity, facial proportions, eye direction, eyeglasses, hair silhouette, hand gestures, and framing.
        2. Keep skin tones flattering and clean; never distort fingers, eyes, or teeth.
        3. STRICTLY DO NOT add any text, captions, dates, frames, borders, or watermarks onto the photo.
        """
    }
}

// MARK: - Photobooth Sticker & Slot Data Models

public enum PhotoboothAssetCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case coquette = "Dễ thương"
    case y2k = "Y2K & Phim"
    case onlinePacks = "Online"
    case myStickers = "Tự tách & AI"

    public var id: String { rawValue }
}

public enum PhotoboothOnlinePackCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case y2kCyber = "Y2K & Cyber"
    case bowsPastel = "Nơ & Pastel"
    case filmCinema = "Phim & Rạp"
    case cafeSweet = "Cà phê & Bánh"
    case sparkleMagic = "Lấp lánh"
    case petsTravel = "Mèo & Du lịch"

    public var id: String { rawValue }
}

public enum PhotoboothAssetSource: Codable, Equatable, Sendable {
    case bundled(filename: String)
    case online(urlString: String)
    case localFile(filename: String)
}

/// Vùng neo thông minh cho từng loại sticker (Vision phát hiện khuôn mặt & góc trống, KHÔNG dán bừa che mặt).
public enum PhotoboothStickerAnchorZone: String, Codable, Equatable, Sendable {
    case headCrown
    case eyeBridge
    case hairTemple
    case cheekAccent
    case shoulderBack
    case safeCorner
}

/// Điểm neo chuẩn theo mốc khuôn mặt (Vision 2D landmarks) cho phụ kiện khóa chính xác không phá vỡ switch hiện có.
public enum PhotoboothFacePropAnchor: String, CaseIterable, Codable, Equatable, Sendable {
    case crownTop
    case eyesCenter
    case cheekLeft
    case cheekRight
    case hairTemple
    case shoulderEdge
    case safeCorner
}

// MARK: - Post-Capture Take Pool, Quality Scoring, Studio Backdrop & Color Look Models

/// Chế độ chụp dư (over-capture) để chọn những tấm đẹp nhất sau phiên chụp.
public enum PhotoboothCapturePoolMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case exact = "exact"
    case plusTwo = "plus_two"
    case doublePool = "double_pool"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .exact: return "Đúng khung"
        case .plusTwo: return "+2 ảnh chọn"
        case .doublePool: return "Gấp đôi"
        }
    }

    public func targetTakeCount(for layout: PhotoboothLayout) -> Int {
        switch self {
        case .exact:
            return layout.slotCount
        case .plusTwo:
            return layout.slotCount + 2
        case .doublePool:
            return min(10, max(layout.slotCount + 2, layout.slotCount * 2))
        }
    }
}

/// Điểm đánh giá chất lượng on-device (độ nét, mở mắt, chất lượng khuôn mặt) hỗ trợ gợi ý chọn ảnh.
public struct PhotoboothTakeQualityScore: Sendable, Equatable, Codable {
    public let overallScore: Float
    public let faceQuality: Float
    public let sharpnessScore: Float
    public let eyeOpennessScore: Float
    public let smileScore: Float
    public let faceCount: Int
    public let isBlinkSuspected: Bool
    public let isBlurrySuspected: Bool
    public let hintLabel: String?

    public init(
        overallScore: Float,
        faceQuality: Float = 0.0,
        sharpnessScore: Float = 0.0,
        eyeOpennessScore: Float = 1.0,
        smileScore: Float = 0.0,
        faceCount: Int = 0,
        isBlinkSuspected: Bool = false,
        isBlurrySuspected: Bool = false,
        hintLabel: String? = nil
    ) {
        self.overallScore = min(1.0, max(0.0, overallScore))
        self.faceQuality = min(1.0, max(0.0, faceQuality))
        self.sharpnessScore = min(1.0, max(0.0, sharpnessScore))
        self.eyeOpennessScore = min(1.0, max(0.0, eyeOpennessScore))
        self.smileScore = min(1.0, max(0.0, smileScore))
        self.faceCount = max(0, faceCount)
        self.isBlinkSuspected = isBlinkSuspected
        self.isBlurrySuspected = isBlurrySuspected
        self.hintLabel = hintLabel
    }
}

/// Phân nhóm phông nền Studio (Buồng chụp có chất liệu thật vs Phông trơn studio).
public enum PhotoboothBackdropCategory: String, CaseIterable, Identifiable, Sendable {
    case all = "Tất cả"
    case studioScene = "Buồng chụp"
    case seamlessTone = "Phông trơn"

    public var id: String { rawValue }
}

/// Phông nền Studio Hàn tách chủ thể realtime & ảnh tĩnh độ phân giải cao (không phá hủy ảnh gốc).
public enum PhotoboothStudioBackdrop: String, CaseIterable, Identifiable, Codable, Sendable {
    case original = "original"
    // 9 buồng chụp Photobooth thật (AI Studio Backdrops: StudioBackdrops/pb_bg_*.jpg)
    case boothCocoaStars = "booth_cocoa_stars"
    case boothMidnightStars = "booth_midnight_stars"
    case boothBlushShimmer = "booth_blush_shimmer"
    case boothElevatorSteel = "booth_elevator_steel"
    case boothCrimsonVelvet = "booth_crimson_velvet"
    case boothHaruSky = "booth_haru_sky"
    case boothNavyVelvet = "booth_navy_velvet"
    case boothCreamLinen = "booth_cream_linen"
    case boothCobaltStudio = "booth_cobalt_studio"
    // 7 phông trơn Studio mịn ánh đèn softbox
    case studioPorcelain = "studio_porcelain"
    case studioCream = "studio_cream"
    case studioBlush = "studio_blush"
    case studioSky = "studio_sky"
    case studioCoolGray = "studio_cool_gray"
    case studioMocha = "studio_mocha"
    case studioCharcoal = "studio_charcoal"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: return "Nền gốc"
        case .boothCocoaStars: return "Sao Cacao"
        case .boothMidnightStars: return "Đêm Sao"
        case .boothBlushShimmer: return "Rèm Hồng Nhũ"
        case .boothElevatorSteel: return "Thang Máy Inox"
        case .boothCrimsonVelvet: return "Nhung Đỏ"
        case .boothHaruSky: return "Xanh Haru"
        case .boothNavyVelvet: return "Nhung Xanh"
        case .boothCreamLinen: return "Rèm Linen"
        case .boothCobaltStudio: return "Xanh Cobalt"
        case .studioPorcelain: return "Trắng sứ"
        case .studioCream: return "Kem ấm"
        case .studioBlush: return "Hồng phấn"
        case .studioSky: return "Xanh pastel"
        case .studioCoolGray: return "Xám studio"
        case .studioMocha: return "Nâu mocha"
        case .studioCharcoal: return "Than chì"
        }
    }

    public var category: PhotoboothBackdropCategory {
        switch self {
        case .original:
            return .all
        case .boothCocoaStars, .boothMidnightStars, .boothBlushShimmer, .boothElevatorSteel,
             .boothCrimsonVelvet, .boothHaruSky, .boothNavyVelvet, .boothCreamLinen, .boothCobaltStudio:
            return .studioScene
        case .studioPorcelain, .studioCream, .studioBlush, .studioSky, .studioCoolGray, .studioMocha, .studioCharcoal:
            return .seamlessTone
        }
    }

    /// Tệp phông nền buồng chụp độ phân giải cao trong `PhotoboothAssets/StudioBackdrops/`.
    public var bundledImageFilename: String? {
        switch self {
        case .boothCocoaStars: return "StudioBackdrops/pb_bg_cocoa_stars.jpg"
        case .boothMidnightStars: return "StudioBackdrops/pb_bg_midnight_stars.jpg"
        case .boothBlushShimmer: return "StudioBackdrops/pb_bg_blush_shimmer.jpg"
        case .boothElevatorSteel: return "StudioBackdrops/pb_bg_elevator_steel.jpg"
        case .boothCrimsonVelvet: return "StudioBackdrops/pb_bg_crimson_curtain.jpg"
        case .boothHaruSky: return "StudioBackdrops/pb_bg_haru_sky.jpg"
        case .boothNavyVelvet: return "StudioBackdrops/pb_bg_navy_velvet.jpg"
        case .boothCreamLinen: return "StudioBackdrops/pb_bg_cream_linen.jpg"
        case .boothCobaltStudio: return "StudioBackdrops/pb_bg_cobalt_studio.jpg"
        default: return nil
        }
    }

    public var swatchHex: String {
        switch self {
        case .original: return "#1C1C1E"
        case .boothCocoaStars: return "#5E4538"
        case .boothMidnightStars: return "#15191F"
        case .boothBlushShimmer: return "#F1CFD5"
        case .boothElevatorSteel: return "#AEB3B9"
        case .boothCrimsonVelvet: return "#5B0E17"
        case .boothHaruSky: return "#BEDCE8"
        case .boothNavyVelvet: return "#0F1E33"
        case .boothCreamLinen: return "#E3DAC8"
        case .boothCobaltStudio: return "#1C479E"
        case .studioPorcelain: return "#F5F3EE"
        case .studioCream: return "#F1E8D8"
        case .studioBlush: return "#F3DFE4"
        case .studioSky: return "#DCE8F2"
        case .studioCoolGray: return "#D6D9DF"
        case .studioMocha: return "#7A6256"
        case .studioCharcoal: return "#25262A"
        }
    }

    public var backdropRGB: (CGFloat, CGFloat, CGFloat)? {
        switch self {
        case .original: return nil
        case .boothCocoaStars: return (0.369, 0.271, 0.220)
        case .boothMidnightStars: return (0.082, 0.098, 0.122)
        case .boothBlushShimmer: return (0.945, 0.812, 0.835)
        case .boothElevatorSteel: return (0.682, 0.702, 0.725)
        case .boothCrimsonVelvet: return (0.357, 0.055, 0.090)
        case .boothHaruSky: return (0.745, 0.863, 0.910)
        case .boothNavyVelvet: return (0.059, 0.118, 0.200)
        case .boothCreamLinen: return (0.890, 0.855, 0.784)
        case .boothCobaltStudio: return (0.110, 0.278, 0.620)
        case .studioPorcelain: return (0.961, 0.953, 0.933)
        case .studioCream: return (0.945, 0.910, 0.847)
        case .studioBlush: return (0.953, 0.875, 0.894)
        case .studioSky: return (0.863, 0.910, 0.949)
        case .studioCoolGray: return (0.839, 0.851, 0.875)
        case .studioMocha: return (0.478, 0.384, 0.337)
        case .studioCharcoal: return (0.145, 0.149, 0.165)
        }
    }

    public var keyLightIntensity: CGFloat {
        switch self {
        case .original: return 0.0
        case .boothCocoaStars: return 0.14
        case .boothMidnightStars: return 0.12
        case .boothBlushShimmer: return 0.10
        case .boothElevatorSteel: return 0.10
        case .boothCrimsonVelvet: return 0.14
        case .boothHaruSky: return 0.12
        case .boothNavyVelvet: return 0.14
        case .boothCreamLinen: return 0.10
        case .boothCobaltStudio: return 0.14
        case .studioPorcelain: return 0.22
        case .studioCream: return 0.24
        case .studioBlush: return 0.20
        case .studioSky: return 0.20
        case .studioCoolGray: return 0.25
        case .studioMocha: return 0.30
        case .studioCharcoal: return 0.34
        }
    }

    /// Cường độ hòa sáng viền nhẹ (Studio Light Wrap) giúp tóc & vai hòa tự nhiên vào ánh đèn buồng chụp.
    public var lightWrapStrength: Float {
        switch self {
        case .original: return 0.0
        case .boothMidnightStars, .boothCrimsonVelvet, .boothNavyVelvet, .studioCharcoal:
            return 0.08
        case .boothCocoaStars, .boothCobaltStudio, .studioMocha:
            return 0.11
        default:
            return 0.14
        }
    }

    public var swatchColor: Color {
        if let rgb = backdropRGB {
            return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
        }
        return Color(red: 0.11, green: 0.11, blue: 0.12)
    }
}

/// Bộ màu phim & studio on-device (CoreImage) áp mượt lên toàn bộ dải ảnh với thanh cường độ 0...1.
public enum PhotoboothColorLook: String, CaseIterable, Identifiable, Codable, Sendable {
    case original = "original"
    case seoulClear = "seoul_clear"
    case filmCream = "film_cream"
    case classicChrome = "classic_chrome"
    case coolTokyo = "cool_tokyo"
    case warmSunset = "warm_sunset"
    case softPeach = "soft_peach"
    case bwEditorial = "bw_editorial"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: return "Gốc"
        case .seoulClear: return "Sáng trong"
        case .filmCream: return "Phim kem"
        case .classicChrome: return "Cổ điển"
        case .coolTokyo: return "Xanh lạnh"
        case .warmSunset: return "Ấm chiều"
        case .softPeach: return "Hồng đào"
        case .bwEditorial: return "Đen trắng"
        }
    }

    public var swatchHex: String {
        switch self {
        case .original: return "#8E8E93"
        case .seoulClear: return "#F2EDE8"
        case .filmCream: return "#E9DEC8"
        case .classicChrome: return "#7C8B8A"
        case .coolTokyo: return "#A7C4D4"
        case .warmSunset: return "#E3A780"
        case .softPeach: return "#EFC2BA"
        case .bwEditorial: return "#3A3A3C"
        }
    }

    public var swatchColor: Color {
        switch self {
        case .original: return Color(red: 0.56, green: 0.56, blue: 0.58)
        case .seoulClear: return Color(red: 0.95, green: 0.93, blue: 0.91)
        case .filmCream: return Color(red: 0.91, green: 0.87, blue: 0.78)
        case .classicChrome: return Color(red: 0.49, green: 0.55, blue: 0.54)
        case .coolTokyo: return Color(red: 0.65, green: 0.77, blue: 0.83)
        case .warmSunset: return Color(red: 0.89, green: 0.65, blue: 0.50)
        case .softPeach: return Color(red: 0.94, green: 0.76, blue: 0.73)
        case .bwEditorial: return Color(red: 0.23, green: 0.23, blue: 0.24)
        }
    }
}

/// Một lượt ảnh chụp thô trong kho chọn (Take Pool), hỗ trợ chọn ảnh đẹp, đổi phông nền & căn khung không phá hủy.
public struct PhotoboothCaptureTake: Identifiable, Sendable {
    public let id: UUID
    public var image: CGImage
    public var originalImage: CGImage
    public var aiStyledImage: CGImage?
    public var isAIStyleActive: Bool
    public var backdropImage: CGImage?
    public var studioBackdrop: PhotoboothStudioBackdrop
    public var isMirrored: Bool
    public var capturedAt: Date
    public var quality: PhotoboothTakeQualityScore?
    public var cropOffsetX: CGFloat
    public var cropOffsetY: CGFloat
    public var zoomScale: CGFloat

    public init(
        id: UUID = UUID(),
        image: CGImage,
        originalImage: CGImage? = nil,
        aiStyledImage: CGImage? = nil,
        isAIStyleActive: Bool = false,
        backdropImage: CGImage? = nil,
        studioBackdrop: PhotoboothStudioBackdrop = .original,
        isMirrored: Bool = false,
        capturedAt: Date = Date(),
        quality: PhotoboothTakeQualityScore? = nil,
        cropOffsetX: CGFloat = 0,
        cropOffsetY: CGFloat = 0,
        zoomScale: CGFloat = 1.0
    ) {
        self.id = id
        self.image = image
        self.originalImage = originalImage ?? image
        self.aiStyledImage = aiStyledImage
        self.isAIStyleActive = isAIStyleActive
        self.backdropImage = backdropImage
        self.studioBackdrop = studioBackdrop
        self.isMirrored = isMirrored
        self.capturedAt = capturedAt
        self.quality = quality
        self.cropOffsetX = min(1.0, max(-1.0, cropOffsetX))
        self.cropOffsetY = min(1.0, max(-1.0, cropOffsetY))
        self.zoomScale = min(2.0, max(1.0, zoomScale))
    }

    public var displayImage: CGImage {
        if isAIStyleActive, let aiStyledImage {
            return aiStyledImage
        }
        if studioBackdrop != .original, let backdropImage {
            return backdropImage
        }
        return image
    }

    public func toSlotPhoto() -> PhotoboothSlotPhoto {
        PhotoboothSlotPhoto(
            id: id,
            takeID: id,
            image: image,
            originalImage: originalImage,
            aiStyledImage: aiStyledImage,
            isAIStyleActive: isAIStyleActive,
            backdropImage: backdropImage,
            studioBackdrop: studioBackdrop,
            isMirrored: isMirrored,
            cropOffsetX: cropOffsetX,
            cropOffsetY: cropOffsetY,
            zoomScale: zoomScale,
            quality: quality
        )
    }
}

/// Chủ đề tự động dán sticker thông minh 1 chạm theo nhận diện khuôn mặt & không gian trống.
public enum PhotoboothAutoDecorateStyle: String, CaseIterable, Identifiable, Sendable {
    case smartAdaptive = "Tự động theo mặt"
    case coquette = "Coquette"
    case y2kRetro = "Y2K Retro"
    case minimalCafe = "Tối giản Cafe"

    public var id: String { rawValue }
}

/// Phong cách xuất video tua nhanh hậu trường Photobooth (chuẩn đăng TikTok / IG Reels 9:16).
public enum PhotoboothTimelapseStyle: String, CaseIterable, Identifiable, Sendable {
    case movingStrip = "Khung động (Life4Cuts)"
    case btsReelsReveal = "Hậu trường + Lật ảnh"
    case boomerang = "Boomerang (Lặp mượt)"

    public var id: String { rawValue }
}

/// Tốc độ tua cho video hậu trường Photobooth (1.25x · 1.5x · 2x).
public enum PhotoboothTimelapseSpeed: Double, CaseIterable, Identifiable, Sendable {
    case x1_25 = 1.25
    case x1_5 = 1.5
    case x2 = 2.0

    public var id: Double { rawValue }

    public var label: String {
        switch self {
        case .x1_25: return "1.25x"
        case .x1_5: return "1.5x"
        case .x2: return "2x"
        }
    }
}

/// Khung hình nén JPEG nhẹ ghi lại tự động trong quá trình tạo dáng chụp Photobooth.
public struct PhotoboothTimelapseClipFrame: Sendable {
    public let slotIndex: Int
    public let takeID: UUID?
    public let timestamp: TimeInterval
    public let jpegData: Data

    public init(slotIndex: Int, timestamp: TimeInterval, jpegData: Data, takeID: UUID? = nil) {
        self.slotIndex = slotIndex
        self.takeID = takeID
        self.timestamp = timestamp
        self.jpegData = jpegData
    }
}

public struct PhotoboothStickerAsset: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var category: PhotoboothAssetCategory
    public var onlinePack: PhotoboothOnlinePackCategory?
    public var source: PhotoboothAssetSource
    public var anchorZone: PhotoboothStickerAnchorZone
    public var isAIGenerated: Bool

    public init(
        id: String,
        title: String,
        category: PhotoboothAssetCategory,
        onlinePack: PhotoboothOnlinePackCategory? = nil,
        source: PhotoboothAssetSource,
        anchorZone: PhotoboothStickerAnchorZone = .safeCorner,
        isAIGenerated: Bool = false
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.onlinePack = onlinePack
        self.source = source
        self.anchorZone = anchorZone
        self.isAIGenerated = isAIGenerated
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, category, onlinePack, source, anchorZone, isAIGenerated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.category = try c.decode(PhotoboothAssetCategory.self, forKey: .category)
        self.onlinePack = try c.decodeIfPresent(PhotoboothOnlinePackCategory.self, forKey: .onlinePack)
        self.source = try c.decode(PhotoboothAssetSource.self, forKey: .source)
        self.anchorZone = try c.decodeIfPresent(PhotoboothStickerAnchorZone.self, forKey: .anchorZone) ?? .safeCorner
        self.isAIGenerated = try c.decodeIfPresent(Bool.self, forKey: .isAIGenerated) ?? false
    }
}

public struct PlacedPhotoboothSticker: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var assetID: String
    public var assetSource: PhotoboothAssetSource
    public var normalizedX: CGFloat
    public var normalizedY: CGFloat
    public var scale: CGFloat
    public var rotationDegrees: Double
    public var opacity: Double

    public init(
        id: UUID = UUID(),
        assetID: String,
        assetSource: PhotoboothAssetSource,
        normalizedX: CGFloat = 0.5,
        normalizedY: CGFloat = 0.5,
        scale: CGFloat = 0.19,
        rotationDegrees: Double = 0.0,
        opacity: Double = 1.0
    ) {
        self.id = id
        self.assetID = assetID
        self.assetSource = assetSource
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.scale = scale
        self.rotationDegrees = rotationDegrees
        self.opacity = opacity
    }
}

public struct PhotoboothSlotPhoto: Identifiable, Sendable {
    public let id: UUID
    public var takeID: UUID?
    public var image: CGImage
    public var originalImage: CGImage
    public var aiStyledImage: CGImage?
    public var isAIStyleActive: Bool
    public var backdropImage: CGImage?
    public var studioBackdrop: PhotoboothStudioBackdrop
    public var isMirrored: Bool
    public var cropOffsetX: CGFloat
    public var cropOffsetY: CGFloat
    public var zoomScale: CGFloat
    public var quality: PhotoboothTakeQualityScore?

    public init(
        id: UUID = UUID(),
        takeID: UUID? = nil,
        image: CGImage,
        originalImage: CGImage? = nil,
        aiStyledImage: CGImage? = nil,
        isAIStyleActive: Bool = false,
        backdropImage: CGImage? = nil,
        studioBackdrop: PhotoboothStudioBackdrop = .original,
        isMirrored: Bool = false,
        cropOffsetX: CGFloat = 0,
        cropOffsetY: CGFloat = 0,
        zoomScale: CGFloat = 1.0,
        quality: PhotoboothTakeQualityScore? = nil
    ) {
        self.id = id
        self.takeID = takeID
        self.image = image
        self.originalImage = originalImage ?? image
        self.aiStyledImage = aiStyledImage
        self.isAIStyleActive = isAIStyleActive
        self.backdropImage = backdropImage
        self.studioBackdrop = studioBackdrop
        self.isMirrored = isMirrored
        self.cropOffsetX = min(1.0, max(-1.0, cropOffsetX))
        self.cropOffsetY = min(1.0, max(-1.0, cropOffsetY))
        self.zoomScale = min(2.0, max(1.0, zoomScale))
        self.quality = quality
    }

    public var displayImage: CGImage {
        if isAIStyleActive, let aiStyledImage {
            return aiStyledImage
        }
        if studioBackdrop != .original, let backdropImage {
            return backdropImage
        }
        return image
    }
}

// MARK: - Photobooth Physical Device Orientation (Landscape Capture Only in Photobooth)
public enum PhotoboothPhysicalOrientation: String, Equatable, Codable, Sendable {
    case portrait
    case landscapeLeft
    case landscapeRight
    case portraitUpsideDown

    public var isLandscape: Bool {
        self == .landscapeLeft || self == .landscapeRight
    }

    public var uiRotationDegrees: Double {
        switch self {
        case .portrait: return 0
        case .landscapeLeft: return 90
        case .landscapeRight: return -90
        case .portraitUpsideDown: return 180
        }
    }

    public func captureVideoRotationAngle(isFrontCamera: Bool) -> CGFloat {
        switch self {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft: return isFrontCamera ? 180 : 0
        case .landscapeRight: return isFrontCamera ? 0 : 180
        }
    }

    public var visionOrientationFromPortraitBuffer: CGImagePropertyOrientation {
        switch self {
        case .portrait: return .up
        case .landscapeLeft: return .left
        case .landscapeRight: return .right
        case .portraitUpsideDown: return .down
        }
    }

    public var inverseToPortraitBuffer: CGImagePropertyOrientation {
        switch self {
        case .portrait: return .up
        case .landscapeLeft: return .right
        case .landscapeRight: return .left
        case .portraitUpsideDown: return .down
        }
    }

    public static func resolveFromGravity(
        gx: Double,
        gy: Double,
        gz: Double,
        previous: PhotoboothPhysicalOrientation
    ) -> PhotoboothPhysicalOrientation {
        if abs(gz) > 0.84 { return previous }
        let planar = hypot(gx, gy)
        guard planar > 0.25 else { return previous }
        let absX = abs(gx) / planar
        let absY = abs(gy) / planar
        let enterThreshold = 0.78
        let stayThreshold = 0.52
        if previous.isLandscape {
            if absY > enterThreshold {
                return gy > 0 ? .portraitUpsideDown : .portrait
            }
            if absX > stayThreshold {
                return gx < 0 ? .landscapeLeft : .landscapeRight
            }
            return previous
        } else {
            if absX > enterThreshold {
                return gx < 0 ? .landscapeLeft : .landscapeRight
            }
            if absY > stayThreshold {
                return gy > 0 ? .portraitUpsideDown : .portrait
            }
            return previous
        }
    }
}

// MARK: - Studio QR Visual Style & Placement (Applies to All Frames & All 11 Layouts)
public enum PhotoboothQRStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case studioRounded = "studio_rounded"
    case liquidPill = "liquid_pill"
    case softDots = "soft_dots"
    case framedCard = "framed_card"
    case classicSharp = "classic_sharp"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .studioRounded: return "Chấm tròn"
        case .liquidPill: return "Mạch mượt"
        case .softDots: return "Hạt mịn"
        case .framedCard: return "Tem Studio"
        case .classicSharp: return "Cổ điển"
        }
    }
}

public enum PhotoboothQRPosition: String, CaseIterable, Identifiable, Codable, Sendable {
    case footerRight = "footer_right"
    case footerLeft = "footer_left"
    case topCorner = "top_corner"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .footerRight: return "Chân phải"
        case .footerLeft: return "Chân trái"
        case .topCorner: return "Góc trên"
        }
    }
}

public struct PhotoboothStripConfig: Equatable, Codable, Sendable {
    public var layout: PhotoboothLayout = .strip4x1
    public var frameStyle: PhotoboothFrameStyle = .oldmoonWhite
    public var customAITextureFilename: String? = nil
    public var customBackgroundHex: String? = nil
    /// Vuông sắc cạnh 90 độ chuẩn máy in Photobooth thật (mặc định 0.0 — không bo góc).
    public var slotCornerRadiusRatio: CGFloat = 0.0
    public var marginScale: CGFloat = 1.0
    public var showDateStamp: Bool = true
    public var customCaption: String = "ALIGN STUDIO"
    public var paperFinish: PhotoboothPaperFinish = .mattePaper
    public var colorLook: PhotoboothColorLook = .original
    public var colorLookIntensity: Double = 0.85
    public var showQRStamp: Bool = false
    public var qrPayload: String = ""
    public var qrStyle: PhotoboothQRStyle = .studioRounded
    public var qrPosition: PhotoboothQRPosition = .footerRight
    public var footerSubtitle: String = ""

    public init(
        layout: PhotoboothLayout = .strip4x1,
        frameStyle: PhotoboothFrameStyle = .oldmoonWhite,
        customAITextureFilename: String? = nil,
        customBackgroundHex: String? = nil,
        slotCornerRadiusRatio: CGFloat = 0.0,
        marginScale: CGFloat = 1.0,
        showDateStamp: Bool = true,
        customCaption: String = "ALIGN STUDIO",
        paperFinish: PhotoboothPaperFinish = .mattePaper,
        colorLook: PhotoboothColorLook = .original,
        colorLookIntensity: Double = 0.85,
        showQRStamp: Bool = false,
        qrPayload: String = "",
        qrStyle: PhotoboothQRStyle = .studioRounded,
        qrPosition: PhotoboothQRPosition = .footerRight,
        footerSubtitle: String = ""
    ) {
        self.layout = layout
        self.frameStyle = frameStyle
        self.customAITextureFilename = customAITextureFilename
        self.customBackgroundHex = customBackgroundHex
        self.slotCornerRadiusRatio = slotCornerRadiusRatio
        self.marginScale = marginScale
        self.showDateStamp = showDateStamp
        self.customCaption = customCaption
        self.paperFinish = paperFinish
        self.colorLook = colorLook
        self.colorLookIntensity = min(1.0, max(0.0, colorLookIntensity))
        self.showQRStamp = showQRStamp
        self.qrPayload = qrPayload
        self.qrStyle = qrStyle
        self.qrPosition = qrPosition
        self.footerSubtitle = footerSubtitle
    }

    private enum CodingKeys: String, CodingKey {
        case layout, frameStyle, customAITextureFilename, customBackgroundHex
        case slotCornerRadiusRatio, marginScale, showDateStamp, customCaption, paperFinish
        case colorLook, colorLookIntensity, showQRStamp, qrPayload, qrStyle, qrPosition, footerSubtitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.layout = try c.decodeIfPresent(PhotoboothLayout.self, forKey: .layout) ?? .strip4x1
        self.frameStyle = try c.decodeIfPresent(PhotoboothFrameStyle.self, forKey: .frameStyle) ?? .oldmoonWhite
        self.customAITextureFilename = try c.decodeIfPresent(String.self, forKey: .customAITextureFilename)
        self.customBackgroundHex = try c.decodeIfPresent(String.self, forKey: .customBackgroundHex)
        self.slotCornerRadiusRatio = try c.decodeIfPresent(CGFloat.self, forKey: .slotCornerRadiusRatio) ?? 0.0
        self.marginScale = try c.decodeIfPresent(CGFloat.self, forKey: .marginScale) ?? 1.0
        self.showDateStamp = try c.decodeIfPresent(Bool.self, forKey: .showDateStamp) ?? true
        self.customCaption = try c.decodeIfPresent(String.self, forKey: .customCaption) ?? "ALIGN STUDIO"
        self.paperFinish = try c.decodeIfPresent(PhotoboothPaperFinish.self, forKey: .paperFinish) ?? .mattePaper
        self.colorLook = try c.decodeIfPresent(PhotoboothColorLook.self, forKey: .colorLook) ?? .original
        let rawIntensity = try c.decodeIfPresent(Double.self, forKey: .colorLookIntensity) ?? 0.85
        self.colorLookIntensity = min(1.0, max(0.0, rawIntensity))
        self.showQRStamp = try c.decodeIfPresent(Bool.self, forKey: .showQRStamp) ?? false
        self.qrPayload = try c.decodeIfPresent(String.self, forKey: .qrPayload) ?? ""
        self.qrStyle = try c.decodeIfPresent(PhotoboothQRStyle.self, forKey: .qrStyle) ?? .studioRounded
        self.qrPosition = try c.decodeIfPresent(PhotoboothQRPosition.self, forKey: .qrPosition) ?? .footerRight
        self.footerSubtitle = try c.decodeIfPresent(String.self, forKey: .footerSubtitle) ?? ""
    }
}

public enum PhotoboothPrintPaperSize: String, CaseIterable, Identifiable, Codable, Sendable {
    case photo4x6 = "4x6"
    case a4Sheet = "a4"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .photo4x6: return "4×6\" (10×15 cm)"
        case .a4Sheet: return "A4 (21×29.7 cm)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .photo4x6: return "4×6\""
        case .a4Sheet: return "A4"
        }
    }

    public var shortFileTag: String {
        switch self {
        case .photo4x6: return "4x6_300DPI"
        case .a4Sheet: return "A4_300DPI"
        }
    }

    public var pixelSize300DPI: CGSize {
        switch self {
        case .photo4x6: return CGSize(width: 1200, height: 1800)
        case .a4Sheet: return CGSize(width: 2480, height: 3508)
        }
    }
}

public struct PhotoboothPrintSheetPlan: Equatable, Sendable {
    public let paper: PhotoboothPrintPaperSize
    public let sheetSizePx: CGSize
    public let columns: Int
    public let rows: Int
    public let cellRects: [CGRect]

    public var copyCount: Int { cellRects.count }

    public static func make(
        stripAspectRatio: CGFloat,
        layout: PhotoboothLayout,
        paper: PhotoboothPrintPaperSize,
        includeSafeMargin: Bool
    ) -> PhotoboothPrintSheetPlan {
        let safeAspect = max(0.2, min(4.0, stripAspectRatio))
        let sheet = paper.pixelSize300DPI
        let (cols, rows): (Int, Int) = {
            switch paper {
            case .photo4x6:
                switch layout {
                case .strip4x1, .strip3x1, .strip2x1:
                    return (2, 1)
                default:
                    return (1, 1)
                }
            case .a4Sheet:
                switch layout {
                case .strip4x1:
                    return (4, 2)
                case .strip3x1, .strip2x1:
                    return (3, 2)
                default:
                    return (2, 2)
                }
            }
        }()

        let outerMargin: CGFloat = {
            guard includeSafeMargin else { return 0.0 }
            return paper == .photo4x6 ? 36.0 : 60.0
        }()

        let gap: CGFloat = {
            guard cols * rows > 1 else { return 0.0 }
            if paper == .photo4x6 && cols == 2 && rows == 1 {
                return includeSafeMargin ? 24.0 : 0.0
            }
            return includeSafeMargin ? 28.0 : 12.0
        }()

        let availW = max(64.0, sheet.width - outerMargin * 2.0 - gap * CGFloat(cols - 1))
        let availH = max(64.0, sheet.height - outerMargin * 2.0 - gap * CGFloat(rows - 1))
        let cellMaxW = availW / CGFloat(cols)
        let cellMaxH = availH / CGFloat(rows)

        let drawW = min(cellMaxW, cellMaxH * safeAspect)
        let drawH = drawW / safeAspect

        let blockW = CGFloat(cols) * drawW + CGFloat(cols - 1) * gap
        let blockH = CGFloat(rows) * drawH + CGFloat(rows - 1) * gap
        let startX = (sheet.width - blockW) * 0.5
        let startY = (sheet.height - blockH) * 0.5

        var rects: [CGRect] = []
        rects.reserveCapacity(cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                let x = startX + CGFloat(c) * (drawW + gap)
                let y = startY + CGFloat(r) * (drawH + gap)
                rects.append(CGRect(x: x, y: y, width: drawW, height: drawH))
            }
        }

        return PhotoboothPrintSheetPlan(
            paper: paper,
            sheetSizePx: sheet,
            columns: cols,
            rows: rows,
            cellRects: rects
        )
    }
}
