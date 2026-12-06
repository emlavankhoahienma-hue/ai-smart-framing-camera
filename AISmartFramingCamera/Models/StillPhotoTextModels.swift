import CoreGraphics
import Foundation

// MARK: - Normalized OCR Geometry (Top-Left Origin [0, 1] x [0, 1])

public struct StillPhotoTextQuad: Equatable, Sendable {
    public var topLeft: CGPoint
    public var topRight: CGPoint
    public var bottomRight: CGPoint
    public var bottomLeft: CGPoint

    public init(
        topLeft: CGPoint,
        topRight: CGPoint,
        bottomRight: CGPoint,
        bottomLeft: CGPoint
    ) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    public init(rect: CGRect) {
        self.topLeft = CGPoint(x: rect.minX, y: rect.minY)
        self.topRight = CGPoint(x: rect.maxX, y: rect.minY)
        self.bottomRight = CGPoint(x: rect.maxX, y: rect.maxY)
        self.bottomLeft = CGPoint(x: rect.minX, y: rect.maxY)
    }

    public var boundingBox: CGRect {
        let minX = min(min(topLeft.x, topRight.x), min(bottomRight.x, bottomLeft.x))
        let maxX = max(max(topLeft.x, topRight.x), max(bottomRight.x, bottomLeft.x))
        let minY = min(min(topLeft.y, topRight.y), min(bottomRight.y, bottomLeft.y))
        let maxY = max(max(topLeft.y, topRight.y), max(bottomRight.y, bottomLeft.y))
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    public var center: CGPoint {
        CGPoint(
            x: (topLeft.x + topRight.x + bottomRight.x + bottomLeft.x) * 0.25,
            y: (topLeft.y + topRight.y + bottomRight.y + bottomLeft.y) * 0.25
        )
    }

    /// Approximate upright height of the quad along its left/right edges.
    public var edgeHeight: CGFloat {
        let leftH = hypot(bottomLeft.x - topLeft.x, bottomLeft.y - topLeft.y)
        let rightH = hypot(bottomRight.x - topRight.x, bottomRight.y - topRight.y)
        return (leftH + rightH) * 0.5
    }

    /// Approximate baseline width along top/bottom edges.
    public var edgeWidth: CGFloat {
        let topW = hypot(topRight.x - topLeft.x, topRight.y - topLeft.y)
        let botW = hypot(bottomRight.x - bottomLeft.x, bottomRight.y - bottomLeft.y)
        return (topW + botW) * 0.5
    }

    /// Reading baseline angle in radians (`0` = perfectly horizontal left-to-right).
    public var baselineAngleRadians: CGFloat {
        let dx = ((topRight.x - topLeft.x) + (bottomRight.x - bottomLeft.x)) * 0.5
        let dy = ((topRight.y - topLeft.y) + (bottomRight.y - bottomLeft.y)) * 0.5
        guard hypot(dx, dy) > 1e-5 else { return 0 }
        return atan2(dy, dx)
    }

    public func distance(to point: CGPoint) -> CGFloat {
        let box = boundingBox
        let dx = max(box.minX - point.x, 0, point.x - box.maxX)
        let dy = max(box.minY - point.y, 0, point.y - box.maxY)
        return hypot(dx, dy)
    }

    public func contains(_ point: CGPoint, padding: CGFloat = 0) -> Bool {
        let box = boundingBox.insetBy(dx: -padding, dy: -padding)
        return box.contains(point)
    }
}

// MARK: - OCR Document Hierarchy

public enum StillPhotoTextSource: String, Equatable, Sendable {
    case visionStandard
    case visionHighRes48MP
    case vietOCRNeural
}

public struct StillPhotoTextWord: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var lineIndex: Int
    public var wordIndexInLine: Int
    public var globalIndex: Int
    public var text: String
    public var quad: StillPhotoTextQuad
    public var confidence: Float

    public init(
        id: UUID = UUID(),
        lineIndex: Int,
        wordIndexInLine: Int,
        globalIndex: Int,
        text: String,
        quad: StillPhotoTextQuad,
        confidence: Float
    ) {
        self.id = id
        self.lineIndex = lineIndex
        self.wordIndexInLine = wordIndexInLine
        self.globalIndex = globalIndex
        self.text = text
        self.quad = quad
        self.confidence = confidence
    }
}

public struct StillPhotoTextLine: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var lineIndex: Int
    public var blockIndex: Int
    public var text: String
    public var quad: StillPhotoTextQuad
    public var words: [StillPhotoTextWord]
    public var confidence: Float
    public var source: StillPhotoTextSource
    public var wasDarkModeInverted: Bool
    public var vietnamesePlausibility: Float
    /// True when this line sits on the same visual row as the previous line (tabular bill/receipt column).
    public var joinsPreviousRowWithTab: Bool

    public init(
        id: UUID = UUID(),
        lineIndex: Int,
        blockIndex: Int,
        text: String,
        quad: StillPhotoTextQuad,
        words: [StillPhotoTextWord],
        confidence: Float,
        source: StillPhotoTextSource,
        wasDarkModeInverted: Bool = false,
        vietnamesePlausibility: Float = 1.0,
        joinsPreviousRowWithTab: Bool = false
    ) {
        self.id = id
        self.lineIndex = lineIndex
        self.blockIndex = blockIndex
        self.text = text
        self.quad = quad
        self.words = words
        self.confidence = confidence
        self.source = source
        self.wasDarkModeInverted = wasDarkModeInverted
        self.vietnamesePlausibility = vietnamesePlausibility
        self.joinsPreviousRowWithTab = joinsPreviousRowWithTab
    }
}

public struct StillPhotoTextBlock: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var blockIndex: Int
    public var lineIndices: [Int]
    public var boundingBox: CGRect
    public var text: String
    public var isTabular: Bool

    public init(
        id: UUID = UUID(),
        blockIndex: Int,
        lineIndices: [Int],
        boundingBox: CGRect,
        text: String,
        isTabular: Bool
    ) {
        self.id = id
        self.blockIndex = blockIndex
        self.lineIndices = lineIndices
        self.boundingBox = boundingBox
        self.text = text
        self.isTabular = isTabular
    }
}

public struct StillPhotoSmartTextEntity: Identifiable, Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case phoneNumber
        case email
        case url
        case address
        case coordinates
        case dateTime
        case wifiPassword
        case bankAccount
        case trackingCode
        case citizenID
        case taxID
        case currencyVND

        public var symbolName: String {
            switch self {
            case .phoneNumber: return "phone.fill"
            case .email: return "envelope.fill"
            case .url: return "safari.fill"
            case .address: return "mappin.and.ellipse"
            case .coordinates: return "location.fill"
            case .dateTime: return "calendar"
            case .wifiPassword: return "wifi"
            case .bankAccount: return "creditcard.fill"
            case .trackingCode: return "shippingbox.fill"
            case .citizenID: return "person.text.rectangle.fill"
            case .taxID: return "building.2.fill"
            case .currencyVND: return "dongsign.circle.fill"
            }
        }

        public var badgeTitle: String {
            switch self {
            case .phoneNumber: return "SĐT"
            case .email: return "Email"
            case .url: return "Link"
            case .address: return "Địa chỉ"
            case .coordinates: return "Tọa độ"
            case .dateTime: return "Lịch hẹn"
            case .wifiPassword: return "Wi-Fi"
            case .bankAccount: return "STK"
            case .trackingCode: return "Vận đơn"
            case .citizenID: return "CCCD"
            case .taxID: return "MST"
            case .currencyVND: return "Số tiền"
            }
        }

        /// True when single tap launches an external iOS app or native system sheet (Phone, Mail, Safari, Maps, Calendar).
        public var isDirectLaunchAction: Bool {
            switch self {
            case .phoneNumber, .email, .url, .address, .coordinates, .dateTime, .trackingCode:
                return true
            case .wifiPassword, .bankAccount, .citizenID, .taxID, .currencyVND:
                return false
            }
        }

        /// Compact trailing cue symbol so users immediately tell "open app" vs "add calendar" vs "copy".
        public var primaryActionCueSymbol: String {
            switch self {
            case .phoneNumber: return "phone.arrow.up.right.fill"
            case .email, .url, .address, .coordinates, .trackingCode: return "arrow.up.right"
            case .dateTime: return "calendar.badge.plus"
            case .wifiPassword, .bankAccount, .citizenID, .taxID, .currencyVND: return "doc.on.doc"
            }
        }

        /// Concise Vietnamese verb label shown in the Inspector card action badge.
        public var primaryActionShortTitle: String {
            switch self {
            case .phoneNumber: return "Gọi"
            case .email: return "Mail"
            case .url: return "Mở"
            case .address, .coordinates: return "Bản đồ"
            case .dateTime: return "Lịch"
            case .trackingCode: return "Tra cứu"
            case .wifiPassword, .bankAccount, .citizenID, .taxID, .currencyVND: return "Chép"
            }
        }
    }

    public enum PhoneCategory: String, Equatable, Sendable {
        case vietnamMobile
        case vietnamLandline
        case vietnamHotline
        case international
    }

    public let id: UUID
    public let kind: Kind
    public let displayLabel: String
    public let copyValue: String
    public let subtitle: String?
    /// Pure digits for currency (e.g. "1250000") or bank account numbers.
    public let rawNumericValue: String?
    /// Auxiliary structured metadata (Wi-Fi SSID, carrier name, PhoneCategory rawValue, etc.).
    public let secondaryValue: String?
    public let latitude: Double?
    public let longitude: Double?
    /// Unix epoch timestamp (seconds since 1970) in user's local calendar for `.dateTime` entities.
    public let eventTimestamp: TimeInterval?
    public let eventHasExplicitTime: Bool

    public init(
        id: UUID = UUID(),
        kind: Kind,
        displayLabel: String,
        copyValue: String,
        subtitle: String? = nil,
        rawNumericValue: String? = nil,
        secondaryValue: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        eventTimestamp: TimeInterval? = nil,
        eventHasExplicitTime: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.displayLabel = displayLabel
        self.copyValue = copyValue
        self.subtitle = subtitle
        self.rawNumericValue = rawNumericValue
        self.secondaryValue = secondaryValue
        self.latitude = latitude
        self.longitude = longitude
        self.eventTimestamp = eventTimestamp
        self.eventHasExplicitTime = eventHasExplicitTime
    }

    public var phoneCategory: PhoneCategory? {
        guard kind == .phoneNumber else { return nil }
        if let raw = secondaryValue, let parsed = PhoneCategory(rawValue: raw) {
            return parsed
        }
        return StillPhotoSmartEntityRouter.classifyPhone(copyValue)
    }
}

public struct StillPhotoContactDraft: Identifiable, Equatable, Sendable {
    public let phoneNumbers: [String]
    public let emails: [String]
    public let urls: [String]
    public let addresses: [String]

    public var id: String {
        [
            phoneNumbers.joined(separator: ","),
            emails.joined(separator: ","),
            urls.joined(separator: ","),
            addresses.joined(separator: ",")
        ].joined(separator: "|")
    }

    public var isEmpty: Bool {
        phoneNumbers.isEmpty && emails.isEmpty && urls.isEmpty && addresses.isEmpty
    }

    /// Total populated contact fields (used to surface a quick "Lưu danh bạ" shortcut on multi-field business cards).
    public var fieldCount: Int {
        phoneNumbers.count + emails.count + urls.count + addresses.count
    }

    public init(
        phoneNumbers: [String] = [],
        emails: [String] = [],
        urls: [String] = [],
        addresses: [String] = []
    ) {
        self.phoneNumbers = phoneNumbers
        self.emails = emails
        self.urls = urls
        self.addresses = addresses
    }
}

public struct StillPhotoCalendarEventDraft: Identifiable, Equatable, Sendable {
    public let title: String
    public let startTimestamp: TimeInterval
    public let durationSeconds: TimeInterval
    public let isAllDay: Bool
    public let location: String?
    public let notes: String?

    public var id: String {
        "\(Int(startTimestamp))|\(isAllDay ? 1 : 0)|\(title)|\(location ?? "")"
    }

    public init(
        title: String,
        startTimestamp: TimeInterval,
        durationSeconds: TimeInterval,
        isAllDay: Bool,
        location: String? = nil,
        notes: String? = nil
    ) {
        self.title = title
        self.startTimestamp = startTimestamp
        self.durationSeconds = durationSeconds
        self.isAllDay = isAllDay
        self.location = location
        self.notes = notes
    }
}

public struct StillPhotoSmartEntityAction: Identifiable, Equatable, Sendable {
    public enum Execution: Equatable, Sendable {
        /// Launch an external iOS app or Universal Link, trying fallback URLs in order before copying cleanly if unavailable.
        case openURL(primary: URL, fallbacks: [URL] = [], copyFallbackValue: String, unavailableNotice: String)
        /// Copy a value to UIPasteboard with a clear user-facing confirmation toast.
        case copy(value: String, toastMessage: String)
        /// Present native iOS Contacts sheet (CNContactViewController) pre-filled from OCR entities.
        case saveContact(StillPhotoContactDraft)
        /// Present native iOS Calendar editor (EKEventEditViewController) pre-filled from OCR date/time + address.
        case addCalendarEvent(StillPhotoCalendarEventDraft)
    }

    public let id: String
    public let title: String
    public let systemImage: String
    public let isPrimary: Bool
    /// When true, the UI may hide this optional third-party app menu item if `canOpenURL(primary)` is false.
    public let requiresAppAvailabilityCheck: Bool
    public let execution: Execution

    public init(
        id: String,
        title: String,
        systemImage: String,
        isPrimary: Bool = false,
        requiresAppAvailabilityCheck: Bool = false,
        execution: Execution
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.isPrimary = isPrimary
        self.requiresAppAvailabilityCheck = requiresAppAvailabilityCheck
        self.execution = execution
    }
}

public struct StillPhotoTextSelectionRange: Equatable, Sendable {
    public var startWordIndex: Int
    public var endWordIndex: Int

    public init(startWordIndex: Int, endWordIndex: Int) {
        if startWordIndex <= endWordIndex {
            self.startWordIndex = startWordIndex
            self.endWordIndex = endWordIndex
        } else {
            self.startWordIndex = endWordIndex
            self.endWordIndex = startWordIndex
        }
    }

    public var closedRange: ClosedRange<Int> {
        startWordIndex...endWordIndex
    }

    public var wordCount: Int {
        max(0, endWordIndex - startWordIndex + 1)
    }
}

public struct StillPhotoTextDocument: Equatable, Sendable {
    public let blocks: [StillPhotoTextBlock]
    public let lines: [StillPhotoTextLine]
    public let allWords: [StillPhotoTextWord]
    public let fullText: String
    public let smartEntities: [StillPhotoSmartTextEntity]
    public let processingMilliseconds: Double
    public let usedHighResRescueCount: Int
    public let usedVietOCRRescueCount: Int

    public init(
        blocks: [StillPhotoTextBlock],
        lines: [StillPhotoTextLine],
        allWords: [StillPhotoTextWord],
        fullText: String,
        smartEntities: [StillPhotoSmartTextEntity],
        processingMilliseconds: Double,
        usedHighResRescueCount: Int,
        usedVietOCRRescueCount: Int
    ) {
        self.blocks = blocks
        self.lines = lines
        self.allWords = allWords
        self.fullText = fullText
        self.smartEntities = smartEntities
        self.processingMilliseconds = processingMilliseconds
        self.usedHighResRescueCount = usedHighResRescueCount
        self.usedVietOCRRescueCount = usedVietOCRRescueCount
    }

    public var isEmpty: Bool {
        allWords.isEmpty
    }

    public func fullSelectionRange() -> StillPhotoTextSelectionRange? {
        guard !allWords.isEmpty else { return nil }
        return StillPhotoTextSelectionRange(startWordIndex: 0, endWordIndex: allWords.count - 1)
    }

    public func wordIndex(nearestTo normalizedPoint: CGPoint, maxDistance: CGFloat = 0.08) -> Int? {
        guard !allWords.isEmpty else { return nil }
        // 1. Exact containment hit first (prefer smallest box if overlapping)
        var bestContainedIdx: Int?
        var bestContainedArea: CGFloat = .greatestFiniteMagnitude
        for word in allWords {
            if word.quad.contains(normalizedPoint, padding: 0.004) {
                let area = word.quad.boundingBox.width * word.quad.boundingBox.height
                if area < bestContainedArea {
                    bestContainedArea = area
                    bestContainedIdx = word.globalIndex
                }
            }
        }
        if let idx = bestContainedIdx {
            return idx
        }

        // 2. Nearest bounding-box distance within tolerance
        var bestIdx: Int?
        var bestDist = maxDistance
        for word in allWords {
            let d = word.quad.distance(to: normalizedPoint)
            if d < bestDist {
                bestDist = d
                bestIdx = word.globalIndex
            }
        }
        return bestIdx
    }

    public func lineSelectionRange(containingWordIndex wordIdx: Int) -> StillPhotoTextSelectionRange? {
        guard wordIdx >= 0, wordIdx < allWords.count else { return nil }
        let targetLine = allWords[wordIdx].lineIndex
        guard targetLine >= 0, targetLine < lines.count else { return nil }
        let lineWords = lines[targetLine].words
        guard let first = lineWords.first?.globalIndex, let last = lineWords.last?.globalIndex else {
            return StillPhotoTextSelectionRange(startWordIndex: wordIdx, endWordIndex: wordIdx)
        }
        return StillPhotoTextSelectionRange(startWordIndex: first, endWordIndex: last)
    }

    public func blockSelectionRange(containingWordIndex wordIdx: Int) -> StillPhotoTextSelectionRange? {
        guard wordIdx >= 0, wordIdx < allWords.count else { return nil }
        let lineIdx = allWords[wordIdx].lineIndex
        guard lineIdx >= 0, lineIdx < lines.count else { return nil }
        let blockIdx = lines[lineIdx].blockIndex
        guard blockIdx >= 0, blockIdx < blocks.count else {
            return lineSelectionRange(containingWordIndex: wordIdx)
        }
        let blockLines = blocks[blockIdx].lineIndices
        var minWord = Int.max
        var maxWord = Int.min
        for lIdx in blockLines where lIdx >= 0 && lIdx < lines.count {
            if let f = lines[lIdx].words.first?.globalIndex { minWord = min(minWord, f) }
            if let l = lines[lIdx].words.last?.globalIndex { maxWord = max(maxWord, l) }
        }
        guard minWord <= maxWord else { return nil }
        return StillPhotoTextSelectionRange(startWordIndex: minWord, endWordIndex: maxWord)
    }

    public func selectedText(for range: StillPhotoTextSelectionRange) -> String {
        guard !allWords.isEmpty else { return "" }
        let lo = max(0, min(range.startWordIndex, allWords.count - 1))
        let hi = max(lo, min(range.endWordIndex, allWords.count - 1))
        var out = ""
        out.reserveCapacity((hi - lo + 1) * 6)

        var prevLineIdx: Int?
        var prevBlockIdx: Int?
        for idx in lo...hi {
            let word = allWords[idx]
            let lineIdx = word.lineIndex
            let blockIdx = (lineIdx >= 0 && lineIdx < lines.count) ? lines[lineIdx].blockIndex : 0
            if let pLine = prevLineIdx {
                if lineIdx == pLine {
                    out.append(" ")
                } else if let pBlock = prevBlockIdx, blockIdx != pBlock {
                    out.append("\n\n")
                } else if lineIdx >= 0 && lineIdx < lines.count && lines[lineIdx].joinsPreviousRowWithTab {
                    out.append("\t")
                } else {
                    out.append("\n")
                }
            }
            out.append(word.text)
            prevLineIdx = lineIdx
            prevBlockIdx = blockIdx
        }
        return VietnamesePhoneticsAnalyzer.normalizeNFC(out)
    }
}

// MARK: - Vietnamese Phonotactic & Orthographic Rescorer

public enum VietnamesePhoneticsAnalyzer {

    public enum Tone: Int, Sendable {
        case ngang = 0  // no mark
        case huyen = 1  // grave
        case sac = 2    // acute
        case hoi = 3    // hook above
        case nga = 4    // tilde
        case nang = 5   // dot below
    }

    public struct SyllableCheck: Equatable, Sendable {
        public let isValidVietnamese: Bool
        public let hasVietnameseSpecificMarks: Bool
        public let violatesObstruentToneRule: Bool
        public let hasMultipleTones: Bool
        public let isLikelyEnglishOrCode: Bool
    }

    public struct LineAssessment: Equatable, Sendable {
        public let plausibilityScore: Float
        public let vietnameseWordCount: Int
        public let impossibleVietnameseCount: Int
        public let suspiciousUnaccentedCount: Int
        public let isCodeOrNumericDominant: Bool
        public let needsNeuralRescue: Bool
    }

    public struct CandidateInput: Sendable {
        public let text: String
        public let confidence: Float
        public let source: StillPhotoTextSource

        public init(text: String, confidence: Float, source: StillPhotoTextSource) {
            self.text = text
            self.confidence = confidence
            self.source = source
        }
    }

    // Mapping each Vietnamese vowel character to (baseQuality, tone)
    // baseQuality uses: a, ă, â, e, ê, i, o, ô, ơ, u, ư, y
    private static let vowelTable: [Character: (base: Character, tone: Tone, isSpecific: Bool)] = {
        var map: [Character: (Character, Tone, Bool)] = [:]
        let rows: [(Character, [Character], Bool)] = [
            ("a", ["a", "à", "á", "ả", "ã", "ạ"], false),
            ("ă", ["ă", "ằ", "ắ", "ẳ", "ẵ", "ặ"], true),
            ("â", ["â", "ầ", "ấ", "ẩ", "ẫ", "ậ"], true),
            ("e", ["e", "è", "é", "ẻ", "ẽ", "ẹ"], false),
            ("ê", ["ê", "ề", "ế", "ể", "ễ", "ệ"], true),
            ("i", ["i", "ì", "í", "ỉ", "ĩ", "ị"], false),
            ("o", ["o", "ò", "ó", "ỏ", "õ", "ọ"], false),
            ("ô", ["ô", "ồ", "ố", "ổ", "ỗ", "ộ"], true),
            ("ơ", ["ơ", "ờ", "ớ", "ở", "ỡ", "ợ"], true),
            ("u", ["u", "ù", "ú", "ủ", "ũ", "ụ"], false),
            ("ư", ["ư", "ừ", "ứ", "ử", "ữ", "ự"], true),
            ("y", ["y", "ỳ", "ý", "ỷ", "ỹ", "ỵ"], false),
        ]
        let tones: [Tone] = [.ngang, .huyen, .sac, .hoi, .nga, .nang]
        for (base, chars, specificBase) in rows {
            for (idx, ch) in chars.enumerated() {
                let isSpec = specificBase || idx != 0
                map[ch] = (base, tones[idx], isSpec)
            }
        }
        return map
    }()

    private static let validOnsets: Set<String> = [
        "", "b", "c", "ch", "d", "đ", "g", "gh", "gi", "h", "k", "kh",
        "l", "m", "n", "ng", "ngh", "nh", "p", "ph", "qu", "r", "s",
        "t", "th", "tr", "v", "x"
    ]

    private static let validCodas: Set<String> = [
        "", "c", "ch", "m", "n", "ng", "nh", "p", "t"
    ]

    private static let obstruentCodas: Set<String> = ["c", "ch", "p", "t"]

    private static let validVowelNuclei: Set<String> = [
        // Single vowels
        "a", "ă", "â", "e", "ê", "i", "o", "ô", "ơ", "u", "ư", "y",
        // Diphthongs
        "ai", "ao", "au", "ay", "âu", "ây", "eo", "êu", "ia", "iê", "iu",
        "oa", "oă", "oe", "oi", "oo", "ôi", "ơi", "ua", "uâ", "uê", "ui",
        "uô", "uơ", "uy", "ưa", "ưi", "ươ", "ưu", "yê",
        // Triphthongs
        "iêu", "oai", "oao", "oay", "oeo", "uai", "uao", "uay", "uây",
        "uôi", "uya", "uyê", "uyu", "ươi", "ươu", "yêu"
    ]

    // High-frequency Vietnamese syllables that are VERY commonly stripped of diacritics by Vision
    // when text is blurry/tilted, yet are NOT common English words.
    private static let commonStrippedVietnameseStems: Set<String> = [
        "khong", "duoc", "nguoi", "viet", "thanh", "nhung", "chuyen", "khoan",
        "ngay", "thang", "tien", "hoan", "chinh", "phuong", "truong", "duong",
        "quan", "huyen", "tinh", "cong", "nghe", "giao", "dich", "ngan", "hang",
        "khach", "dien", "thoai", "thong", "nhan", "gui", "soan", "thao", "hieu",
        "quoc", "nuoc", "tieng", "nhieu", "trong", "ngoai", "trung", "cuoc",
        "muon", "luon", "buoc", "duoi", "tren", "giua", "thoi", "gian", "diem",
        "kiem", "tieu", "dieu", "chieu", "nhiem", "nghiem", "chua", "vua", "nua"
    ]

    public static func normalizeNFC(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
    }

    public static func cleanLineWhitespace(_ text: String) -> String {
        let nfc = normalizeNFC(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nfc.isEmpty else { return "" }
        var result = ""
        result.reserveCapacity(nfc.count)
        var prevWasSpace = false
        for ch in nfc {
            if ch.isWhitespace {
                if !prevWasSpace {
                    result.append(" ")
                    prevWasSpace = true
                }
            } else {
                result.append(ch)
                prevWasSpace = false
            }
        }
        return result
    }

    public static func checkSyllable(_ rawToken: String) -> SyllableCheck {
        let nfc = normalizeNFC(rawToken)
        let stripped = nfc.trimmingCharacters(in: CharacterSet.letters.inverted).lowercased()
        guard !stripped.isEmpty else {
            return SyllableCheck(
                isValidVietnamese: false,
                hasVietnameseSpecificMarks: false,
                violatesObstruentToneRule: false,
                hasMultipleTones: false,
                isLikelyEnglishOrCode: true
            )
        }

        // Digits or mixed symbols inside token => numeric/code (e.g. "INV-2026", "v1.0", "19036888")
        if rawToken.contains(where: { $0.isNumber || $0 == "@" || $0 == "/" || $0 == "_" }) {
            return SyllableCheck(
                isValidVietnamese: false,
                hasVietnameseSpecificMarks: false,
                violatesObstruentToneRule: false,
                hasMultipleTones: false,
                isLikelyEnglishOrCode: true
            )
        }

        let chars = Array(stripped)
        if chars.count > 7 {
            return SyllableCheck(
                isValidVietnamese: false,
                hasVietnameseSpecificMarks: chars.contains(where: { $0 == "đ" || (vowelTable[$0]?.isSpecific ?? false) }),
                violatesObstruentToneRule: false,
                hasMultipleTones: false,
                isLikelyEnglishOrCode: true
            )
        }

        var hasSpec = false
        for ch in chars {
            if ch == "f" || ch == "j" || ch == "w" || ch == "z" {
                return SyllableCheck(
                    isValidVietnamese: false,
                    hasVietnameseSpecificMarks: false,
                    violatesObstruentToneRule: false,
                    hasMultipleTones: false,
                    isLikelyEnglishOrCode: true
                )
            }
            if ch == "đ" || (vowelTable[ch]?.isSpecific ?? false) {
                hasSpec = true
            }
        }

        // Special-case "gi" + vowel ("gì", "giá", "giờ", "giữa") and "qu" + vowel ("quá", "quên")
        var idx = 0
        var onset = ""
        if chars.count >= 2 && chars[0] == "q" && chars[1] == "u" {
            onset = "qu"
            idx = 2
        } else if chars.count >= 2 && chars[0] == "g" && (vowelTable[chars[1]]?.base == "i") {
            if chars.count == 2 || (chars.count >= 3 && vowelTable[chars[2]] == nil) {
                // "gì", "gìn", "gỉ" => onset "g", vowel "i"
                onset = "g"
                idx = 1
            } else {
                // "giá", "giường", "giờ" => onset "gi", remaining starts with vowel
                onset = "gi"
                idx = 2
            }
        } else {
            while idx < chars.count && vowelTable[chars[idx]] == nil {
                onset.append(chars[idx])
                idx += 1
            }
        }

        guard validOnsets.contains(onset) else {
            return SyllableCheck(
                isValidVietnamese: false,
                hasVietnameseSpecificMarks: hasSpec,
                violatesObstruentToneRule: false,
                hasMultipleTones: false,
                isLikelyEnglishOrCode: !hasSpec
            )
        }

        // Consume vowel nucleus
        var baseNucleus = ""
        var toneCount = 0
        var detectedTone: Tone = .ngang
        var firstBaseVowel: Character?

        while idx < chars.count, let info = vowelTable[chars[idx]] {
            if firstBaseVowel == nil { firstBaseVowel = info.base }
            baseNucleus.append(info.base)
            if info.tone != .ngang {
                toneCount += 1
                detectedTone = info.tone
            }
            idx += 1
        }

        if baseNucleus.isEmpty {
            return SyllableCheck(
                isValidVietnamese: false,
                hasVietnameseSpecificMarks: hasSpec,
                violatesObstruentToneRule: false,
                hasMultipleTones: false,
                isLikelyEnglishOrCode: !hasSpec
            )
        }

        if toneCount > 1 {
            return SyllableCheck(
                isValidVietnamese: false,
                hasVietnameseSpecificMarks: true,
                violatesObstruentToneRule: false,
                hasMultipleTones: true,
                isLikelyEnglishOrCode: false
            )
        }

        // Orthographic onset-vowel rules
        if let fv = firstBaseVowel {
            let isFront = (fv == "i" || fv == "e" || fv == "ê" || fv == "y")
            if (onset == "k" || onset == "gh" || onset == "ngh") && !isFront {
                return SyllableCheck(
                    isValidVietnamese: false,
                    hasVietnameseSpecificMarks: hasSpec,
                    violatesObstruentToneRule: false,
                    hasMultipleTones: false,
                    isLikelyEnglishOrCode: !hasSpec
                )
            }
            if (onset == "c" || onset == "ng") && (fv == "i" || fv == "e" || fv == "ê") {
                return SyllableCheck(
                    isValidVietnamese: false,
                    hasVietnameseSpecificMarks: hasSpec,
                    violatesObstruentToneRule: false,
                    hasMultipleTones: false,
                    isLikelyEnglishOrCode: !hasSpec
                )
            }
            if onset == "g" && (fv == "e" || fv == "ê") {
                return SyllableCheck(
                    isValidVietnamese: false,
                    hasVietnameseSpecificMarks: hasSpec,
                    violatesObstruentToneRule: false,
                    hasMultipleTones: false,
                    isLikelyEnglishOrCode: !hasSpec
                )
            }
        }

        // Consume coda
        let coda = String(chars[idx...])
        guard validCodas.contains(coda) else {
            return SyllableCheck(
                isValidVietnamese: false,
                hasVietnameseSpecificMarks: hasSpec,
                violatesObstruentToneRule: false,
                hasMultipleTones: false,
                isLikelyEnglishOrCode: !hasSpec
            )
        }

        guard validVowelNuclei.contains(baseNucleus) else {
            return SyllableCheck(
                isValidVietnamese: false,
                hasVietnameseSpecificMarks: hasSpec,
                violatesObstruentToneRule: false,
                hasMultipleTones: false,
                isLikelyEnglishOrCode: !hasSpec
            )
        }

        // Closed obstruent coda law: -c, -ch, -p, -t ONLY allow sắc (acute) or nặng (dot-below)!
        if obstruentCodas.contains(coda) && (detectedTone != .sac && detectedTone != .nang) {
            return SyllableCheck(
                isValidVietnamese: false,
                hasVietnameseSpecificMarks: hasSpec,
                violatesObstruentToneRule: true,
                hasMultipleTones: false,
                isLikelyEnglishOrCode: !hasSpec
            )
        }

        return SyllableCheck(
            isValidVietnamese: true,
            hasVietnameseSpecificMarks: hasSpec,
            violatesObstruentToneRule: false,
            hasMultipleTones: false,
            isLikelyEnglishOrCode: false
        )
    }

    public static func assessLine(_ rawText: String, ocrConfidence: Float) -> LineAssessment {
        let text = cleanLineWhitespace(rawText)
        guard !text.isEmpty else {
            return LineAssessment(
                plausibilityScore: 0,
                vietnameseWordCount: 0,
                impossibleVietnameseCount: 0,
                suspiciousUnaccentedCount: 0,
                isCodeOrNumericDominant: true,
                needsNeuralRescue: false
            )
        }

        let tokens = text.split(separator: " ").map(String.init)
        var vnValidCount = 0
        var vnSpecificCount = 0
        var impossibleCount = 0
        var suspiciousUnaccented = 0
        var codeOrNumericCount = 0
        var letterWordCount = 0

        for tok in tokens {
            let trimmed = tok.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            if trimmed.isEmpty { continue }

            let digitCount = trimmed.filter(\.isNumber).count
            if digitCount > 0 || tok.contains("@") || tok.contains("://") || tok.contains("www.") {
                codeOrNumericCount += 1
                continue
            }

            letterWordCount += 1
            let check = checkSyllable(tok)
            if check.hasVietnameseSpecificMarks {
                vnSpecificCount += 1
            }
            if check.isValidVietnamese {
                vnValidCount += 1
            } else if check.hasMultipleTones || (check.hasVietnameseSpecificMarks && !check.isLikelyEnglishOrCode) || (check.violatesObstruentToneRule && check.hasVietnameseSpecificMarks) {
                impossibleCount += 1
            }

            let lower = trimmed.lowercased()
            if !check.hasVietnameseSpecificMarks && commonStrippedVietnameseStems.contains(lower) {
                suspiciousUnaccented += 1
            }
        }

        let totalActive = max(1, letterWordCount + codeOrNumericCount)
        let isCodeDominant = Float(codeOrNumericCount) / Float(totalActive) >= 0.55

        // Compute plausibility in [0, 1]
        var plausibility: Float = 1.0
        if letterWordCount > 0 {
            if vnSpecificCount > 0 || suspiciousUnaccented > 0 {
                // Line has Vietnamese context
                let validFrac = Float(vnValidCount) / Float(letterWordCount)
                let badPenalty = Float(impossibleCount) * 0.28
                let unaccentedPenalty = (vnSpecificCount > 0 ? Float(suspiciousUnaccented) * 0.14 : Float(suspiciousUnaccented) * 0.10)
                plausibility = max(0.05, min(1.0, 0.55 + 0.45 * validFrac - badPenalty - unaccentedPenalty))
            } else {
                // Pure English / ASCII sentence: don't penalize valid English!
                plausibility = 0.92
            }
        }

        // Trigger selective rescue when confidence is weak, phonotactics failed, or Vietnamese accents look dropped
        let needsRescue: Bool
        if isCodeDominant {
            needsRescue = ocrConfidence < 0.78
        } else {
            needsRescue = ocrConfidence < 0.84
                || impossibleCount > 0
                || (vnSpecificCount > 0 && suspiciousUnaccented > 0)
                || (suspiciousUnaccented >= 2)
        }

        return LineAssessment(
            plausibilityScore: plausibility,
            vietnameseWordCount: vnValidCount,
            impossibleVietnameseCount: impossibleCount,
            suspiciousUnaccentedCount: suspiciousUnaccented,
            isCodeOrNumericDominant: isCodeDominant,
            needsNeuralRescue: needsRescue
        )
    }

    /// Arbitrates between Vision Pass A, Vision 48MP Optical Pass B, and VietOCR Neural Pass C.
    public static func chooseBestCandidate(from candidates: [CandidateInput]) -> CandidateInput? {
        let nonEmpty = candidates.compactMap { cand -> CandidateInput? in
            let cleaned = cleanLineWhitespace(cand.text)
            guard !cleaned.isEmpty else { return nil }
            return CandidateInput(text: cleaned, confidence: cand.confidence, source: cand.source)
        }
        guard let first = nonEmpty.first else { return nil }
        if nonEmpty.count == 1 { return first }

        // Detect if a high-confidence Vision pass found a clean numeric/code/URL/email line
        let visionBest = nonEmpty
            .filter { $0.source != .vietOCRNeural }
            .max(by: { $0.confidence < $1.confidence })

        var bestCandidate = first
        var bestComposite: Float = -.greatestFiniteMagnitude

        for cand in nonEmpty {
            let assessment = assessLine(cand.text, ocrConfidence: cand.confidence)
            var score = cand.confidence * 0.52 + assessment.plausibilityScore * 0.48

            // Penalize phonological impossibilities strongly
            score -= Float(assessment.impossibleVietnameseCount) * 0.22
            score -= Float(assessment.suspiciousUnaccentedCount) * 0.08

            // Slight bonus for 48MP optically restored Vision pass when clean
            if cand.source == .visionHighRes48MP {
                score += 0.03
            }

            // VietOCR specializes in Vietnamese diacritics & handwriting,
            // but guard against hallucination on pure English/code lines when Vision is already >= 0.90.
            if cand.source == .vietOCRNeural {
                if assessment.vietnameseWordCount > 0 && assessment.impossibleVietnameseCount == 0 {
                    score += 0.05
                }
                if let vb = visionBest {
                    let vbAssess = assessLine(vb.text, ocrConfidence: vb.confidence)
                    if vbAssess.isCodeOrNumericDominant && vb.confidence >= 0.85 {
                        score -= 0.18
                    }
                    // Reject wildly truncated or hallucinated length mismatch
                    let lenRatio = Float(cand.text.count) / Float(max(1, vb.text.count))
                    if lenRatio < 0.45 || lenRatio > 2.2 {
                        score -= 0.25
                    }
                }
            }

            if score > bestComposite {
                bestComposite = score
                bestCandidate = cand
            }
        }

        return bestCandidate
    }
}

// MARK: - Geometric Deskew + Recursive XY-Cut + Bill/Receipt Layout Reconstructor

public enum StillPhotoTextLayoutEngine {

    public struct RawLineInput: Sendable {
        public let text: String
        public let quad: StillPhotoTextQuad
        public let words: [(text: String, quad: StillPhotoTextQuad, confidence: Float)]
        public let confidence: Float
        public let source: StillPhotoTextSource
        public let wasDarkModeInverted: Bool

        public init(
            text: String,
            quad: StillPhotoTextQuad,
            words: [(text: String, quad: StillPhotoTextQuad, confidence: Float)],
            confidence: Float,
            source: StillPhotoTextSource,
            wasDarkModeInverted: Bool = false
        ) {
            self.text = text
            self.quad = quad
            self.words = words
            self.confidence = confidence
            self.source = source
            self.wasDarkModeInverted = wasDarkModeInverted
        }
    }

    private struct ProjectedLine {
        let originalIndex: Int
        let raw: RawLineInput
        let rxMin: CGFloat
        let rxMax: CGFloat
        let ryMin: CGFloat
        let ryMax: CGFloat
        let rCenterX: CGFloat
        let rCenterY: CGFloat
        let height: CGFloat
    }

    public static func buildDocument(
        from rawLines: [RawLineInput],
        processingMilliseconds: Double,
        usedHighResRescueCount: Int,
        usedVietOCRRescueCount: Int
    ) -> StillPhotoTextDocument {
        let validInputs = rawLines.compactMap { item -> RawLineInput? in
            let cleaned = VietnamesePhoneticsAnalyzer.cleanLineWhitespace(item.text)
            guard !cleaned.isEmpty else { return nil }
            let resolvedWords: [(String, StillPhotoTextQuad, Float)]
            if item.words.isEmpty {
                resolvedWords = synthesizeWords(for: cleaned, in: item.quad, confidence: item.confidence)
            } else {
                resolvedWords = item.words.compactMap { w in
                    let wt = VietnamesePhoneticsAnalyzer.cleanLineWhitespace(w.text)
                    guard !wt.isEmpty else { return nil }
                    return (wt, w.quad, w.confidence)
                }
            }
            guard !resolvedWords.isEmpty else { return nil }
            return RawLineInput(
                text: cleaned,
                quad: item.quad,
                words: resolvedWords,
                confidence: item.confidence,
                source: item.source,
                wasDarkModeInverted: item.wasDarkModeInverted
            )
        }

        guard !validInputs.isEmpty else {
            return StillPhotoTextDocument(
                blocks: [],
                lines: [],
                allWords: [],
                fullText: "",
                smartEntities: [],
                processingMilliseconds: processingMilliseconds,
                usedHighResRescueCount: usedHighResRescueCount,
                usedVietOCRRescueCount: usedVietOCRRescueCount
            )
        }

        // 1. Estimate median page skew angle (clamped to +-35 degrees)
        let angles = validInputs
            .filter { $0.quad.edgeWidth > 0.04 }
            .map { $0.quad.baselineAngleRadians }
            .sorted()
        let medianAngle: CGFloat
        if angles.isEmpty {
            medianAngle = 0
        } else {
            let rawMed = angles[angles.count / 2]
            let maxRad: CGFloat = 35.0 * .pi / 180.0
            medianAngle = max(-maxRad, min(maxRad, rawMed))
        }

        let cosA = cos(-medianAngle)
        let sinA = sin(-medianAngle)

        let projected: [ProjectedLine] = validInputs.enumerated().map { idx, item in
            let corners = [item.quad.topLeft, item.quad.topRight, item.quad.bottomRight, item.quad.bottomLeft]
            let rotated = corners.map { p -> CGPoint in
                let dx = p.x - 0.5
                let dy = p.y - 0.5
                return CGPoint(
                    x: dx * cosA - dy * sinA + 0.5,
                    y: dx * sinA + dy * cosA + 0.5
                )
            }
            let minX = rotated.map(\.x).min() ?? 0
            let maxX = rotated.map(\.x).max() ?? 0
            let minY = rotated.map(\.y).min() ?? 0
            let maxY = rotated.map(\.y).max() ?? 0
            let h = max(item.quad.edgeHeight, maxY - minY, 0.008)
            return ProjectedLine(
                originalIndex: idx,
                raw: item,
                rxMin: minX,
                rxMax: maxX,
                ryMin: minY,
                ryMax: maxY,
                rCenterX: (minX + maxX) * 0.5,
                rCenterY: (minY + maxY) * 0.5,
                height: h
            )
        }

        // 2. Recursive XY-Cut for true multi-column documents (newspapers, books, dual-column forms)
        //    vs. same-row tabular pairing (receipts, invoices, menus).
        let columnClusters = partitionColumnsXYCut(projected, depth: 0)

        var orderedLines: [StillPhotoTextLine] = []
        var allWords: [StillPhotoTextWord] = []
        var blocks: [StillPhotoTextBlock] = []
        var globalWordCursor = 0
        var blockCursor = 0

        for cluster in columnClusters {
            let sortedRows = sortClusterIntoReadingRows(cluster)
            let medianH = computeMedianHeight(cluster)
            var currentBlockLineIndices: [Int] = []
            var currentBlockRect = CGRect.null
            var currentBlockHasTab = false
            var prevRowBottomY: CGFloat?
            var prevRowLeftX: CGFloat?

            func flushCurrentBlock() {
                guard !currentBlockLineIndices.isEmpty else { return }
                var blockText = ""
                for (i, lIdx) in currentBlockLineIndices.enumerated() {
                    if i > 0 {
                        blockText.append(orderedLines[lIdx].joinsPreviousRowWithTab ? "\t" : "\n")
                    }
                    blockText.append(orderedLines[lIdx].text)
                }
                blocks.append(StillPhotoTextBlock(
                    blockIndex: blockCursor,
                    lineIndices: currentBlockLineIndices,
                    boundingBox: currentBlockRect.isNull ? .zero : currentBlockRect,
                    text: blockText,
                    isTabular: currentBlockHasTab
                ))
                blockCursor += 1
                currentBlockLineIndices = []
                currentBlockRect = .null
                currentBlockHasTab = false
            }

            for row in sortedRows {
                let rowTopY = row.map(\.ryMin).min() ?? 0
                let rowBotY = row.map(\.ryMax).max() ?? 0
                let rowLeftX = row.map(\.rxMin).min() ?? 0

                if let prevBot = prevRowBottomY {
                    let verticalGap = rowTopY - prevBot
                    let indentJump = abs(rowLeftX - (prevRowLeftX ?? rowLeftX))
                    let startsNewParagraph = verticalGap > max(medianH * 1.45, 0.022)
                        || (verticalGap > medianH * 0.75 && indentJump > 0.14)
                    if startsNewParagraph {
                        flushCurrentBlock()
                    }
                }

                for (colIdx, item) in row.enumerated() {
                    let joinsPrev = colIdx > 0
                    if joinsPrev { currentBlockHasTab = true }
                    let lineIdx = orderedLines.count

                    var builtWords: [StillPhotoTextWord] = []
                    builtWords.reserveCapacity(item.raw.words.count)
                    for (wIdx, w) in item.raw.words.enumerated() {
                        let word = StillPhotoTextWord(
                            lineIndex: lineIdx,
                            wordIndexInLine: wIdx,
                            globalIndex: globalWordCursor,
                            text: w.text,
                            quad: w.quad,
                            confidence: w.confidence
                        )
                        builtWords.append(word)
                        allWords.append(word)
                        globalWordCursor += 1
                    }

                    let assessment = VietnamesePhoneticsAnalyzer.assessLine(item.raw.text, ocrConfidence: item.raw.confidence)
                    let line = StillPhotoTextLine(
                        lineIndex: lineIdx,
                        blockIndex: blockCursor,
                        text: item.raw.text,
                        quad: item.raw.quad,
                        words: builtWords,
                        confidence: item.raw.confidence,
                        source: item.raw.source,
                        wasDarkModeInverted: item.raw.wasDarkModeInverted,
                        vietnamesePlausibility: assessment.plausibilityScore,
                        joinsPreviousRowWithTab: joinsPrev
                    )
                    orderedLines.append(line)
                    currentBlockLineIndices.append(lineIdx)
                    currentBlockRect = currentBlockRect.union(item.raw.quad.boundingBox)
                }

                prevRowBottomY = rowBotY
                prevRowLeftX = rowLeftX
            }

            flushCurrentBlock()
        }

        let fullText = VietnamesePhoneticsAnalyzer.normalizeNFC(
            blocks.map(\.text).joined(separator: "\n\n")
        )
        let entities = VietnameseSmartEntityExtractor.extract(from: fullText)

        return StillPhotoTextDocument(
            blocks: blocks,
            lines: orderedLines,
            allWords: allWords,
            fullText: fullText,
            smartEntities: entities,
            processingMilliseconds: processingMilliseconds,
            usedHighResRescueCount: usedHighResRescueCount,
            usedVietOCRRescueCount: usedVietOCRRescueCount
        )
    }

    private static func computeMedianHeight(_ items: [ProjectedLine]) -> CGFloat {
        let hs = items.map(\.height).sorted()
        guard !hs.isEmpty else { return 0.02 }
        return hs[hs.count / 2]
    }

    /// Recursively splits multi-column blocks ONLY when a genuine newspaper/book column gutter exists
    /// (not a 2-column price receipt where items on the left pair 1-to-1 with prices on the right!).
    private static func partitionColumnsXYCut(_ items: [ProjectedLine], depth: Int) -> [[ProjectedLine]] {
        guard depth < 3, items.count >= 6 else { return [items] }

        // Build X-coverage intervals sorted by rxMin
        let sortedX = items.sorted { $0.rxMin < $1.rxMin }
        var mergedIntervals: [(CGFloat, CGFloat)] = []
        for item in sortedX {
            if let last = mergedIntervals.last, item.rxMin <= last.1 + 0.008 {
                mergedIntervals[mergedIntervals.count - 1] = (last.0, max(last.1, item.rxMax))
            } else {
                mergedIntervals.append((item.rxMin, item.rxMax))
            }
        }

        guard mergedIntervals.count >= 2 else { return [items] }

        // Find widest clean vertical gutter separating substantial text columns
        var bestSplitX: CGFloat?
        var bestGap: CGFloat = 0.038 // Minimum ~3.8% page-width clean gutter
        for i in 0..<(mergedIntervals.count - 1) {
            let gap = mergedIntervals[i + 1].0 - mergedIntervals[i].1
            if gap > bestGap {
                let splitX = (mergedIntervals[i].1 + mergedIntervals[i + 1].0) * 0.5
                let leftSide = items.filter { $0.rCenterX < splitX }
                let rightSide = items.filter { $0.rCenterX >= splitX }

                // Require >= 3 lines on BOTH sides so a single page number or short label doesn't split
                guard leftSide.count >= 3, rightSide.count >= 3 else { continue }

                // Guard against splitting a receipt/invoice/table:
                // If right-side items are mostly short price/number cells aligned 1-to-1 with left rows,
                // treat as a tabular layout rather than independent newspaper columns!
                let rightNumericCount = rightSide.filter { item in
                    let digits = item.raw.text.filter(\.isNumber).count
                    return digits >= 2 && item.raw.text.count <= 18
                }.count
                let rightLooksLikePriceColumn = Float(rightNumericCount) / Float(rightSide.count) >= 0.60

                let leftSpanY = (leftSide.map(\.ryMax).max() ?? 0) - (leftSide.map(\.ryMin).min() ?? 0)
                let rightSpanY = (rightSide.map(\.ryMax).max() ?? 0) - (rightSide.map(\.ryMin).min() ?? 0)
                let bothHaveProseWidth = (leftSide.map { $0.rxMax - $0.rxMin }.max() ?? 0) >= 0.22
                    && (rightSide.map { $0.rxMax - $0.rxMin }.max() ?? 0) >= 0.22

                if !rightLooksLikePriceColumn && bothHaveProseWidth && leftSpanY > 0.12 && rightSpanY > 0.12 {
                    bestGap = gap
                    bestSplitX = splitX
                }
            }
        }

        guard let splitX = bestSplitX else { return [items] }
        let left = items.filter { $0.rCenterX < splitX }
        let right = items.filter { $0.rCenterX >= splitX }
        return partitionColumnsXYCut(left, depth: depth + 1) + partitionColumnsXYCut(right, depth: depth + 1)
    }

    private static func sortClusterIntoReadingRows(_ items: [ProjectedLine]) -> [[ProjectedLine]] {
        let sortedByY = items.sorted { a, b in
            if abs(a.rCenterY - b.rCenterY) > 0.002 {
                return a.rCenterY < b.rCenterY
            }
            return a.rxMin < b.rxMin
        }

        var rows: [[ProjectedLine]] = []
        for item in sortedByY {
            if let lastRow = rows.last {
                let rowMeanY = lastRow.map(\.rCenterY).reduce(0, +) / CGFloat(lastRow.count)
                let rowMinH = min(lastRow.map(\.height).min() ?? item.height, item.height)
                let sameBaseline = abs(item.rCenterY - rowMeanY) <= max(rowMinH * 0.55, 0.008)
                let overlapsExistingX = lastRow.contains { existing in
                    min(existing.rxMax, item.rxMax) - max(existing.rxMin, item.rxMin) > 0.01
                }
                if sameBaseline && !overlapsExistingX {
                    rows[rows.count - 1].append(item)
                    continue
                }
            }
            rows.append([item])
        }

        return rows.map { row in
            row.sorted { $0.rxMin < $1.rxMin }
        }
    }

    /// Synthesizes proportional per-word quads along a line quad when a neural recognizer
    /// (like VietOCR) replaces line text and word boxes must be projected onto the baseline.
    public static func synthesizeWords(
        for text: String,
        in lineQuad: StillPhotoTextQuad,
        confidence: Float
    ) -> [(text: String, quad: StillPhotoTextQuad, confidence: Float)] {
        let tokens = text.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return [] }
        if tokens.count == 1 {
            return [(tokens[0], lineQuad, confidence)]
        }

        let totalChars = max(1, tokens.reduce(0) { $0 + $1.count } + (tokens.count - 1))
        var cursor = 0
        var out: [(String, StillPhotoTextQuad, Float)] = []
        out.reserveCapacity(tokens.count)

        func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }

        for tok in tokens {
            let t0 = CGFloat(cursor) / CGFloat(totalChars)
            let t1 = CGFloat(cursor + tok.count) / CGFloat(totalChars)
            let q = StillPhotoTextQuad(
                topLeft: lerp(lineQuad.topLeft, lineQuad.topRight, t0),
                topRight: lerp(lineQuad.topLeft, lineQuad.topRight, t1),
                bottomRight: lerp(lineQuad.bottomLeft, lineQuad.bottomRight, t1),
                bottomLeft: lerp(lineQuad.bottomLeft, lineQuad.bottomRight, t0)
            )
            out.append((tok, q, confidence))
            cursor += tok.count + 1
        }
        return out
    }
}

// MARK: - Native iOS Action Router for OCR Smart Entities (Pure Foundation, CI-Testable)

public enum StillPhotoSmartEntityRouter {

    private static let strictQueryAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    /// Strict RFC 3986 query-value percent encoding (encodes `+`, `&`, `=`, spaces, and Vietnamese diacritics safely).
    public static func encodeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: strictQueryAllowed) ?? value
    }

    public static func sanitizeDialString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        for (idx, ch) in trimmed.enumerated() {
            if ch == "+" && idx == 0 {
                result.append(ch)
            } else if ch.isASCII && ch.isNumber {
                result.append(ch)
            }
        }
        return result
    }

    public static func classifyPhone(_ raw: String) -> StillPhotoSmartTextEntity.PhoneCategory {
        let sanitized = sanitizeDialString(raw)
        if sanitized.hasPrefix("+") {
            let digits = String(sanitized.dropFirst())
            if digits.hasPrefix("84") {
                let local = "0" + digits.dropFirst(2)
                return classifyLocalVietnamPhone(local)
            }
            return .international
        }
        return classifyLocalVietnamPhone(sanitized)
    }

    private static func classifyLocalVietnamPhone(_ digits: String) -> StillPhotoSmartTextEntity.PhoneCategory {
        if (digits.hasPrefix("1800") || digits.hasPrefix("1900")) && (digits.count == 8 || digits.count == 10) {
            return .vietnamHotline
        }
        if digits.hasPrefix("02") && digits.count == 11 {
            return .vietnamLandline
        }
        if digits.count == 10, let second = digits.dropFirst().first, "35789".contains(second), digits.hasPrefix("0") {
            return .vietnamMobile
        }
        return .international
    }

    public static func phoneDialURL(for raw: String) -> URL? {
        let sanitized = sanitizeDialString(raw)
        let digitCount = sanitized.filter(\.isNumber).count
        guard digitCount >= 7 else { return nil }
        return URL(string: "tel:\(sanitized)")
    }

    public static func smsURL(for raw: String) -> URL? {
        let sanitized = sanitizeDialString(raw)
        let digitCount = sanitized.filter(\.isNumber).count
        guard digitCount >= 7 else { return nil }
        return URL(string: "sms:\(sanitized)")
    }

    public static func faceTimeAudioURL(for raw: String) -> URL? {
        let sanitized = sanitizeDialString(raw)
        let digitCount = sanitized.filter(\.isNumber).count
        guard digitCount >= 7 else { return nil }
        return URL(string: "facetime-audio:\(sanitized)")
    }

    /// Official Zalo Universal Link (`https://zalo.me/84xxxxxxxxx`) — strictly for Vietnamese 10-digit mobile numbers.
    public static func zaloURL(for raw: String) -> URL? {
        let sanitized = sanitizeDialString(raw)
        let localDigits: String
        if sanitized.hasPrefix("+84") {
            localDigits = "0" + sanitized.dropFirst(3)
        } else if sanitized.hasPrefix("84") && sanitized.count == 11 {
            localDigits = "0" + sanitized.dropFirst(2)
        } else {
            localDigits = sanitized
        }
        guard classifyLocalVietnamPhone(localDigits) == .vietnamMobile else { return nil }
        let internationalVN = "84" + localDigits.dropFirst()
        return URL(string: "https://zalo.me/\(internationalVN)")
    }

    public static func mailtoURL(for email: String) -> URL? {
        let cleaned = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.contains("@") else { return nil }
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = cleaned
        return comps.url
    }

    /// Official Gmail iOS compose scheme (`googlegmail:///co?to=...`, three slashes).
    public static func gmailComposeURL(for email: String) -> URL? {
        let cleaned = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.contains("@") else { return nil }
        return URL(string: "googlegmail:///co?to=\(encodeQueryValue(cleaned))")
    }

    /// Official Microsoft Outlook iOS compose scheme (`ms-outlook://compose?to=...`).
    public static func outlookComposeURL(for email: String) -> URL? {
        let cleaned = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.contains("@") else { return nil }
        return URL(string: "ms-outlook://compose?to=\(encodeQueryValue(cleaned))")
    }

    /// Official Readdle Spark iOS compose scheme (`readdle-spark://compose?recipient=...`).
    public static func sparkComposeURL(for email: String) -> URL? {
        let cleaned = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.contains("@") else { return nil }
        return URL(string: "readdle-spark://compose?recipient=\(encodeQueryValue(cleaned))")
    }

    public static func appleMapsSearchURL(for address: String) -> URL? {
        let cleaned = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return URL(string: "https://maps.apple.com/?q=\(encodeQueryValue(cleaned))")
    }

    public static func appleMapsDirectionsURL(for address: String) -> URL? {
        let cleaned = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return URL(string: "https://maps.apple.com/?daddr=\(encodeQueryValue(cleaned))")
    }

    public static func googleMapsAppSearchURL(for address: String) -> URL? {
        let cleaned = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return URL(string: "comgooglemaps://?q=\(encodeQueryValue(cleaned))")
    }

    public static func googleMapsWebSearchURL(for address: String) -> URL? {
        let cleaned = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return URL(string: "https://www.google.com/maps/search/?api=1&query=\(encodeQueryValue(cleaned))")
    }

    public static func appleMapsCoordinatesURL(latitude: Double, longitude: Double) -> URL? {
        let coord = String(format: "%.6f,%.6f", latitude, longitude)
        return URL(string: "https://maps.apple.com/?ll=\(coord)&q=\(coord)")
    }

    public static func appleMapsCoordinatesDirectionsURL(latitude: Double, longitude: Double) -> URL? {
        let coord = String(format: "%.6f,%.6f", latitude, longitude)
        return URL(string: "https://maps.apple.com/?daddr=\(coord)")
    }

    public static func googleMapsCoordinatesAppURL(latitude: Double, longitude: Double) -> URL? {
        let coord = String(format: "%.6f,%.6f", latitude, longitude)
        return URL(string: "comgooglemaps://?center=\(coord)&q=\(coord)&zoom=16")
    }

    public static func googleMapsCoordinatesWebURL(latitude: Double, longitude: Double) -> URL? {
        let coord = String(format: "%.6f,%.6f", latitude, longitude)
        return URL(string: "https://www.google.com/maps/search/?api=1&query=\(coord)")
    }

    public static func normalizedWebURL(for raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme: String
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            withScheme = trimmed
        } else {
            withScheme = "https://\(trimmed)"
        }
        if let direct = URL(string: withScheme), direct.host?.isEmpty == false {
            return direct
        }
        if let encoded = withScheme.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
           let fallback = URL(string: encoded), fallback.host?.isEmpty == false {
            return fallback
        }
        return nil
    }

    public static func webSearchURL(for query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: "https://www.google.com/search?q=\(encodeQueryValue(trimmed))")
    }

    /// Builds a unified Contact draft combining the focused entity first with all sibling contact entities in the photo.
    public static func contactDraft(
        focusedOn entity: StillPhotoSmartTextEntity? = nil,
        in document: StillPhotoTextDocument? = nil
    ) -> StillPhotoContactDraft {
        let pool = document?.smartEntities ?? (entity.map { [$0] } ?? [])
        var phones: [String] = []
        var emails: [String] = []
        var urls: [String] = []
        var addresses: [String] = []

        func appendUnique(_ value: String, into list: inout [String]) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !list.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
            list.append(trimmed)
        }

        // Put focused entity first so it becomes the primary field in CNContactViewController
        if let focused = entity {
            switch focused.kind {
            case .phoneNumber: appendUnique(focused.copyValue, into: &phones)
            case .email: appendUnique(focused.copyValue, into: &emails)
            case .url:
                if let url = normalizedWebURL(for: focused.copyValue) {
                    appendUnique(url.absoluteString, into: &urls)
                }
            case .address: appendUnique(focused.copyValue, into: &addresses)
            default: break
            }
        }

        for item in pool {
            switch item.kind {
            case .phoneNumber:
                appendUnique(item.copyValue, into: &phones)
            case .email:
                appendUnique(item.copyValue, into: &emails)
            case .url:
                if let url = normalizedWebURL(for: item.copyValue) {
                    appendUnique(url.absoluteString, into: &urls)
                }
            case .address:
                appendUnique(item.copyValue, into: &addresses)
            default:
                break
            }
        }

        return StillPhotoContactDraft(
            phoneNumbers: phones,
            emails: emails,
            urls: urls,
            addresses: addresses
        )
    }

    public static func calendarEventDraft(
        for entity: StillPhotoSmartTextEntity,
        in document: StillPhotoTextDocument? = nil
    ) -> StillPhotoCalendarEventDraft? {
        guard entity.kind == .dateTime, let ts = entity.eventTimestamp else { return nil }
        let title = (entity.secondaryValue?.isEmpty == false) ? entity.secondaryValue! : "Sự kiện từ ảnh"
        let location = document?.smartEntities.first(where: { $0.kind == .address })?.copyValue
        let notesExcerpt: String?
        if let full = document?.fullText, !full.isEmpty {
            notesExcerpt = String(full.prefix(240))
        } else {
            notesExcerpt = nil
        }
        return StillPhotoCalendarEventDraft(
            title: title,
            startTimestamp: ts,
            durationSeconds: entity.eventHasExplicitTime ? 3600 : 86400,
            isAllDay: !entity.eventHasExplicitTime,
            location: location,
            notes: notesExcerpt
        )
    }

    public static func primaryAction(
        for entity: StillPhotoSmartTextEntity,
        in document: StillPhotoTextDocument? = nil
    ) -> StillPhotoSmartEntityAction {
        let actions = allActions(for: entity, in: document)
        return actions.first ?? StillPhotoSmartEntityAction(
            id: "copy-\(entity.kind.rawValue)",
            title: "Sao chép",
            systemImage: "doc.on.doc",
            isPrimary: true,
            execution: .copy(
                value: entity.copyValue,
                toastMessage: "Đã sao chép \(entity.subtitle ?? entity.kind.badgeTitle): \(entity.copyValue)"
            )
        )
    }

    public static func allActions(
        for entity: StillPhotoSmartTextEntity,
        in document: StillPhotoTextDocument? = nil
    ) -> [StillPhotoSmartEntityAction] {
        var actions: [StillPhotoSmartEntityAction] = []
        let label = entity.subtitle ?? entity.kind.badgeTitle

        switch entity.kind {
        case .phoneNumber:
            let category = entity.phoneCategory ?? classifyPhone(entity.copyValue)
            if let telURL = phoneDialURL(for: entity.copyValue) {
                actions.append(StillPhotoSmartEntityAction(
                    id: "phone-call",
                    title: "Gọi điện",
                    systemImage: "phone.fill",
                    isPrimary: true,
                    execution: .openURL(
                        primary: telURL,
                        fallbacks: [],
                        copyFallbackValue: entity.copyValue,
                        unavailableNotice: "Thiết bị không hỗ trợ gọi — đã sao chép \(entity.copyValue)"
                    )
                ))
            }
            if category == .vietnamMobile || category == .international {
                if let sms = smsURL(for: entity.copyValue) {
                    actions.append(StillPhotoSmartEntityAction(
                        id: "phone-sms",
                        title: "Nhắn tin SMS",
                        systemImage: "message.fill",
                        execution: .openURL(
                            primary: sms,
                            fallbacks: [],
                            copyFallbackValue: entity.copyValue,
                            unavailableNotice: "Không thể mở Tin nhắn — đã sao chép \(entity.copyValue)"
                        )
                    ))
                }
                if let zalo = zaloURL(for: entity.copyValue) {
                    actions.append(StillPhotoSmartEntityAction(
                        id: "phone-zalo",
                        title: "Nhắn Zalo",
                        systemImage: "bubble.left.and.bubble.right.fill",
                        execution: .openURL(
                            primary: zalo,
                            fallbacks: [],
                            copyFallbackValue: entity.copyValue,
                            unavailableNotice: "Không thể mở Zalo — đã sao chép \(entity.copyValue)"
                        )
                    ))
                }
                if let ft = faceTimeAudioURL(for: entity.copyValue) {
                    actions.append(StillPhotoSmartEntityAction(
                        id: "phone-facetime",
                        title: "Gọi FaceTime",
                        systemImage: "phone.badge.waveform.fill",
                        requiresAppAvailabilityCheck: true,
                        execution: .openURL(
                            primary: ft,
                            fallbacks: [],
                            copyFallbackValue: entity.copyValue,
                            unavailableNotice: "FaceTime không khả dụng — đã sao chép \(entity.copyValue)"
                        )
                    ))
                }
            }
            let draft = contactDraft(focusedOn: entity, in: document)
            if !draft.isEmpty {
                actions.append(StillPhotoSmartEntityAction(
                    id: "phone-save-contact",
                    title: "Lưu vào Danh bạ",
                    systemImage: "person.crop.circle.badge.plus",
                    execution: .saveContact(draft)
                ))
            }
            actions.append(StillPhotoSmartEntityAction(
                id: "phone-copy",
                title: "Sao chép SĐT",
                systemImage: "doc.on.doc",
                execution: .copy(
                    value: entity.copyValue,
                    toastMessage: "Đã sao chép \(label): \(entity.copyValue)"
                )
            ))

        case .email:
            let gmail = gmailComposeURL(for: entity.copyValue)
            let outlook = outlookComposeURL(for: entity.copyValue)
            let spark = sparkComposeURL(for: entity.copyValue)
            let mailFallbacks = [gmail, outlook, spark].compactMap { $0 }

            if let mailto = mailtoURL(for: entity.copyValue) {
                actions.append(StillPhotoSmartEntityAction(
                    id: "email-mailto",
                    title: "Gửi Email (Mail)",
                    systemImage: "envelope.fill",
                    isPrimary: true,
                    execution: .openURL(
                        primary: mailto,
                        fallbacks: mailFallbacks,
                        copyFallbackValue: entity.copyValue,
                        unavailableNotice: "Chưa có ứng dụng Mail — đã sao chép \(entity.copyValue)"
                    )
                ))
            }
            if let gmail {
                actions.append(StillPhotoSmartEntityAction(
                    id: "email-gmail",
                    title: "Soạn bằng Gmail",
                    systemImage: "paperplane.fill",
                    requiresAppAvailabilityCheck: true,
                    execution: .openURL(
                        primary: gmail,
                        fallbacks: [],
                        copyFallbackValue: entity.copyValue,
                        unavailableNotice: "Chưa cài Gmail — đã sao chép \(entity.copyValue)"
                    )
                ))
            }
            if let outlook {
                actions.append(StillPhotoSmartEntityAction(
                    id: "email-outlook",
                    title: "Soạn bằng Outlook",
                    systemImage: "tray.full.fill",
                    requiresAppAvailabilityCheck: true,
                    execution: .openURL(
                        primary: outlook,
                        fallbacks: [],
                        copyFallbackValue: entity.copyValue,
                        unavailableNotice: "Chưa cài Outlook — đã sao chép \(entity.copyValue)"
                    )
                ))
            }
            let draft = contactDraft(focusedOn: entity, in: document)
            if !draft.isEmpty {
                actions.append(StillPhotoSmartEntityAction(
                    id: "email-save-contact",
                    title: "Lưu vào Danh bạ",
                    systemImage: "person.crop.circle.badge.plus",
                    execution: .saveContact(draft)
                ))
            }
            actions.append(StillPhotoSmartEntityAction(
                id: "email-copy",
                title: "Sao chép Email",
                systemImage: "doc.on.doc",
                execution: .copy(
                    value: entity.copyValue,
                    toastMessage: "Đã sao chép Email: \(entity.copyValue)"
                )
            ))

        case .url:
            if let url = normalizedWebURL(for: entity.copyValue) {
                let openTitle = entity.subtitle != nil ? "Mở \(entity.subtitle!)" : "Mở liên kết"
                actions.append(StillPhotoSmartEntityAction(
                    id: "url-open",
                    title: openTitle,
                    systemImage: "safari.fill",
                    isPrimary: true,
                    execution: .openURL(
                        primary: url,
                        fallbacks: [],
                        copyFallbackValue: entity.copyValue,
                        unavailableNotice: "Không thể mở liên kết — đã sao chép URL"
                    )
                ))
            }
            actions.append(StillPhotoSmartEntityAction(
                id: "url-copy",
                title: "Sao chép liên kết",
                systemImage: "doc.on.doc",
                execution: .copy(
                    value: entity.copyValue,
                    toastMessage: "Đã sao chép liên kết: \(entity.displayLabel)"
                )
            ))

        case .address:
            if let appleMaps = appleMapsSearchURL(for: entity.copyValue) {
                actions.append(StillPhotoSmartEntityAction(
                    id: "address-apple-maps",
                    title: "Mở Apple Maps",
                    systemImage: "map.fill",
                    isPrimary: true,
                    execution: .openURL(
                        primary: appleMaps,
                        fallbacks: [googleMapsWebSearchURL(for: entity.copyValue)].compactMap { $0 },
                        copyFallbackValue: entity.copyValue,
                        unavailableNotice: "Không thể mở Bản đồ — đã sao chép địa chỉ"
                    )
                ))
            }
            if let directions = appleMapsDirectionsURL(for: entity.copyValue) {
                actions.append(StillPhotoSmartEntityAction(
                    id: "address-directions",
                    title: "Chỉ đường",
                    systemImage: "arrow.triangle.turn.up.right.diamond.fill",
                    execution: .openURL(
                        primary: directions,
                        fallbacks: [],
                        copyFallbackValue: entity.copyValue,
                        unavailableNotice: "Không thể mở chỉ đường — đã sao chép địa chỉ"
                    )
                ))
            }
            if let gmapsApp = googleMapsAppSearchURL(for: entity.copyValue) {
                let gmapsWeb = googleMapsWebSearchURL(for: entity.copyValue)
                actions.append(StillPhotoSmartEntityAction(
                    id: "address-google-maps",
                    title: "Mở Google Maps",
                    systemImage: "location.magnifyingglass",
                    execution: .openURL(
                        primary: gmapsApp,
                        fallbacks: [gmapsWeb].compactMap { $0 },
                        copyFallbackValue: entity.copyValue,
                        unavailableNotice: "Không thể mở Google Maps — đã sao chép địa chỉ"
                    )
                ))
            }
            let draft = contactDraft(focusedOn: entity, in: document)
            if !draft.isEmpty {
                actions.append(StillPhotoSmartEntityAction(
                    id: "address-save-contact",
                    title: "Lưu vào Danh bạ",
                    systemImage: "person.crop.circle.badge.plus",
                    execution: .saveContact(draft)
                ))
            }
            actions.append(StillPhotoSmartEntityAction(
                id: "address-copy",
                title: "Sao chép địa chỉ",
                systemImage: "doc.on.doc",
                execution: .copy(
                    value: entity.copyValue,
                    toastMessage: "Đã sao chép địa chỉ"
                )
            ))

        case .coordinates:
            if let lat = entity.latitude, let lon = entity.longitude {
                if let applePin = appleMapsCoordinatesURL(latitude: lat, longitude: lon) {
                    actions.append(StillPhotoSmartEntityAction(
                        id: "coord-apple-maps",
                        title: "Mở Apple Maps",
                        systemImage: "map.fill",
                        isPrimary: true,
                        execution: .openURL(
                            primary: applePin,
                            fallbacks: [googleMapsCoordinatesWebURL(latitude: lat, longitude: lon)].compactMap { $0 },
                            copyFallbackValue: entity.copyValue,
                            unavailableNotice: "Không thể mở Bản đồ — đã sao chép tọa độ"
                        )
                    ))
                }
                if let dir = appleMapsCoordinatesDirectionsURL(latitude: lat, longitude: lon) {
                    actions.append(StillPhotoSmartEntityAction(
                        id: "coord-directions",
                        title: "Chỉ đường tới đây",
                        systemImage: "arrow.triangle.turn.up.right.diamond.fill",
                        execution: .openURL(
                            primary: dir,
                            fallbacks: [],
                            copyFallbackValue: entity.copyValue,
                            unavailableNotice: "Không thể mở chỉ đường — đã sao chép tọa độ"
                        )
                    ))
                }
                if let gmapsApp = googleMapsCoordinatesAppURL(latitude: lat, longitude: lon) {
                    actions.append(StillPhotoSmartEntityAction(
                        id: "coord-google-maps",
                        title: "Mở Google Maps",
                        systemImage: "location.magnifyingglass",
                        execution: .openURL(
                            primary: gmapsApp,
                            fallbacks: [googleMapsCoordinatesWebURL(latitude: lat, longitude: lon)].compactMap { $0 },
                            copyFallbackValue: entity.copyValue,
                            unavailableNotice: "Không thể mở Google Maps — đã sao chép tọa độ"
                        )
                    ))
                }
            }
            actions.append(StillPhotoSmartEntityAction(
                id: "coord-copy",
                title: "Sao chép tọa độ",
                systemImage: "doc.on.doc",
                isPrimary: actions.isEmpty,
                execution: .copy(
                    value: entity.copyValue,
                    toastMessage: "Đã sao chép tọa độ: \(entity.copyValue)"
                )
            ))

        case .dateTime:
            if let eventDraft = calendarEventDraft(for: entity, in: document) {
                actions.append(StillPhotoSmartEntityAction(
                    id: "date-add-calendar",
                    title: "Thêm vào Lịch",
                    systemImage: "calendar.badge.plus",
                    isPrimary: true,
                    execution: .addCalendarEvent(eventDraft)
                ))
            }
            actions.append(StillPhotoSmartEntityAction(
                id: "date-copy",
                title: "Sao chép ngày giờ",
                systemImage: "doc.on.doc",
                isPrimary: actions.isEmpty,
                execution: .copy(
                    value: entity.copyValue,
                    toastMessage: "Đã sao chép lịch hẹn: \(entity.copyValue)"
                )
            ))

        case .wifiPassword:
            actions.append(StillPhotoSmartEntityAction(
                id: "wifi-copy-pass",
                title: "Sao chép mật khẩu Wi-Fi",
                systemImage: "key.fill",
                isPrimary: true,
                execution: .copy(
                    value: entity.copyValue,
                    toastMessage: "Đã sao chép mật khẩu Wi-Fi: \(entity.copyValue)"
                )
            ))
            if let ssid = entity.secondaryValue, !ssid.isEmpty {
                actions.append(StillPhotoSmartEntityAction(
                    id: "wifi-copy-ssid",
                    title: "Sao chép tên Wi-Fi (\(ssid))",
                    systemImage: "wifi",
                    execution: .copy(
                        value: ssid,
                        toastMessage: "Đã sao chép tên Wi-Fi: \(ssid)"
                    )
                ))
            }

        case .bankAccount:
            actions.append(StillPhotoSmartEntityAction(
                id: "bank-copy-stk",
                title: "Sao chép STK",
                systemImage: "doc.on.doc",
                isPrimary: true,
                execution: .copy(
                    value: entity.copyValue,
                    toastMessage: "Đã sao chép STK \(label): \(entity.copyValue)"
                )
            ))
            if let bank = entity.subtitle, !bank.isEmpty {
                let combined = "\(bank) - \(entity.copyValue)"
                actions.append(StillPhotoSmartEntityAction(
                    id: "bank-copy-full",
                    title: "Sao chép STK & Ngân hàng",
                    systemImage: "building.columns.fill",
                    execution: .copy(
                        value: combined,
                        toastMessage: "Đã sao chép: \(combined)"
                    )
                ))
            }
            if let amount = document?.smartEntities.first(where: { $0.kind == .currencyVND }) {
                let transferText = "\(label) · STK: \(entity.copyValue) · Số tiền: \(amount.displayLabel)"
                actions.append(StillPhotoSmartEntityAction(
                    id: "bank-copy-transfer",
                    title: "Sao chép STK + Số tiền",
                    systemImage: "arrow.left.arrow.right",
                    execution: .copy(
                        value: transferText,
                        toastMessage: "Đã sao chép thông tin chuyển khoản"
                    )
                ))
            }

        case .trackingCode:
            let carrierPrefix = (entity.secondaryValue?.isEmpty == false) ? "\(entity.secondaryValue!) " : ""
            if let trackURL = webSearchURL(for: "tra cuu van don \(carrierPrefix)\(entity.copyValue)") {
                actions.append(StillPhotoSmartEntityAction(
                    id: "tracking-lookup",
                    title: "Tra cứu vận đơn",
                    systemImage: "magnifyingglass",
                    isPrimary: true,
                    execution: .openURL(
                        primary: trackURL,
                        fallbacks: [],
                        copyFallbackValue: entity.copyValue,
                        unavailableNotice: "Không thể mở Safari — đã sao chép mã vận đơn"
                    )
                ))
            }
            actions.append(StillPhotoSmartEntityAction(
                id: "tracking-copy",
                title: "Sao chép mã vận đơn",
                systemImage: "doc.on.doc",
                isPrimary: actions.isEmpty,
                execution: .copy(
                    value: entity.copyValue,
                    toastMessage: "Đã sao chép mã vận đơn: \(entity.copyValue)"
                )
            ))

        case .citizenID:
            actions.append(StillPhotoSmartEntityAction(
                id: "cccd-copy",
                title: "Sao chép số CCCD",
                systemImage: "doc.on.doc",
                isPrimary: true,
                execution: .copy(
                    value: entity.copyValue,
                    toastMessage: "Đã sao chép CCCD: \(entity.copyValue)"
                )
            ))

        case .taxID:
            actions.append(StillPhotoSmartEntityAction(
                id: "mst-copy",
                title: "Sao chép MST",
                systemImage: "doc.on.doc",
                isPrimary: true,
                execution: .copy(
                    value: entity.copyValue,
                    toastMessage: "Đã sao chép MST: \(entity.copyValue)"
                )
            ))
            if let lookupURL = webSearchURL(for: "ma so thue \(entity.copyValue)") {
                actions.append(StillPhotoSmartEntityAction(
                    id: "mst-lookup",
                    title: "Tra cứu doanh nghiệp",
                    systemImage: "magnifyingglass",
                    execution: .openURL(
                        primary: lookupURL,
                        fallbacks: [],
                        copyFallbackValue: entity.copyValue,
                        unavailableNotice: "Không thể mở Safari — đã sao chép MST"
                    )
                ))
            }

        case .currencyVND:
            actions.append(StillPhotoSmartEntityAction(
                id: "vnd-copy-formatted",
                title: "Sao chép số tiền",
                systemImage: "doc.on.doc",
                isPrimary: true,
                execution: .copy(
                    value: entity.copyValue,
                    toastMessage: "Đã sao chép số tiền: \(entity.copyValue)"
                )
            ))
            if let rawDigits = entity.rawNumericValue, !rawDigits.isEmpty, rawDigits != entity.copyValue {
                actions.append(StillPhotoSmartEntityAction(
                    id: "vnd-copy-digits",
                    title: "Sao chép chỉ số nguyên (\(rawDigits))",
                    systemImage: "number",
                    execution: .copy(
                        value: rawDigits,
                        toastMessage: "Đã sao chép số: \(rawDigits)"
                    )
                ))
            }
        }

        return actions
    }
}

// MARK: - Vietnamese + International Smart Entity Extractor
// Detects SĐT (VN mobile/landline/hotline + Intl), Email, URL/Social, Địa chỉ (VN + EN),
// Tọa độ GPS, Lịch hẹn, Wi-Fi, STK Ngân hàng, Vận đơn, CCCD, MST, và Số tiền VND.

public enum VietnameseSmartEntityExtractor {

    private static let bankKeywords: [(pattern: String, display: String)] = [
        ("vietcombank", "Vietcombank"), ("vcb", "Vietcombank"),
        ("techcombank", "Techcombank"), ("tcb", "Techcombank"),
        ("mbbank", "MB Bank"), ("mb bank", "MB Bank"),
        ("vietinbank", "VietinBank"), ("ctg", "VietinBank"),
        ("bidv", "BIDV"),
        ("agribank", "Agribank"),
        ("vpbank", "VPBank"),
        ("tpbank", "TPBank"),
        ("sacombank", "Sacombank"),
        ("hdbank", "HDBank"),
        ("vib", "VIB"),
        ("acb", "ACB"),
        ("shb", "SHB"),
        ("ocb", "OCB"),
        ("msb", "MSB"),
        ("seabank", "SeABank"),
        ("eximbank", "Eximbank"),
        ("lpbank", "LPBank"),
        ("nam a bank", "Nam A Bank"), ("namabank", "Nam A Bank"),
        ("pvcombank", "PVcomBank"),
        ("bac a bank", "Bac A Bank"),
        ("vietbank", "VietBank"),
        ("kienlongbank", "KienlongBank"),
        ("abbank", "ABBank"),
        ("bvbank", "BVBank"),
        ("cake", "Cake"),
        ("timo", "Timo"),
        ("shinhan", "Shinhan"),
        ("woori", "Woori Bank"),
        ("hsbc", "HSBC"),
        ("uob", "UOB"),
        ("momo", "MoMo"),
        ("zalopay", "ZaloPay"),
        ("vnpay", "VNPay"),
    ]

    private static let nonURLFileExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "svg",
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "csv",
        "mp4", "mov", "avi", "mkv", "mp3", "wav", "m4a", "zip", "rar", "7z",
        "swift", "py", "js", "ts", "json", "xml", "plist", "html", "css", "ipa", "apk"
    ]

    private static let priorityOrder: [StillPhotoSmartTextEntity.Kind: Int] = [
        .phoneNumber: 0,
        .email: 1,
        .url: 2,
        .address: 3,
        .coordinates: 4,
        .dateTime: 5,
        .wifiPassword: 6,
        .bankAccount: 7,
        .trackingCode: 8,
        .citizenID: 9,
        .taxID: 10,
        .currencyVND: 11,
    ]

    public static func extract(from rawText: String) -> [StillPhotoSmartTextEntity] {
        let text = VietnamesePhoneticsAnalyzer.normalizeNFC(rawText)
        guard !text.isEmpty else { return [] }

        var entities: [StillPhotoSmartTextEntity] = []
        var seenKeys = Set<String>()

        func appendUnique(_ entity: StillPhotoSmartTextEntity) {
            let key = "\(entity.kind.rawValue)|\(entity.copyValue.lowercased())"
            guard !entity.copyValue.isEmpty, seenKeys.insert(key).inserted else { return }
            entities.append(entity)
        }

        let lines = text.components(separatedBy: .newlines)

        // 1. Pre-scan CCCD & Tax ID (MST) FIRST so 10-digit HCMC MSTs starting with "03..."
        //    are NEVER misclassified as Vietnamese mobile phone numbers!
        var capturedCCCD = Set<String>()
        var capturedTaxID = Set<String>()

        for line in lines {
            let lower = line.lowercased()
            let hasIDContext = lower.contains("cccd")
                || lower.contains("căn cước")
                || lower.contains("định danh")
                || lower.contains("cmnd")
                || lower.contains("số / no")
                || lower.contains("no.:")
            if hasIDContext {
                for match in regexMatches(#"(?<!\d)(0\d{2}\d{9})(?!\d)"#, in: line) {
                    if let prefixNum = Int(match.prefix(3)), (1...96).contains(prefixNum) {
                        capturedCCCD.insert(match)
                        appendUnique(StillPhotoSmartTextEntity(
                            kind: .citizenID,
                            displayLabel: match,
                            copyValue: match,
                            subtitle: "CCCD"
                        ))
                    }
                }
            }

            let hasTaxContext = lower.contains("mst")
                || lower.contains("mã số thuế")
                || lower.contains("ma so thue")
                || lower.contains("tax id")
                || lower.contains("tax code")
            if hasTaxContext {
                for match in regexMatches(#"(?<!\d)(\d{10}(?:-\d{3})?)(?!\d)"#, in: line) {
                    let digitsOnly = match.filter(\.isNumber)
                    guard !capturedCCCD.contains(digitsOnly) else { continue }
                    capturedTaxID.insert(digitsOnly)
                    capturedTaxID.insert(match)
                    appendUnique(StillPhotoSmartTextEntity(
                        kind: .taxID,
                        displayLabel: match,
                        copyValue: match,
                        subtitle: "MST"
                    ))
                }
            }
        }

        // 2. Emails
        var capturedEmailStrings: [String] = []
        for match in regexMatches(#"(?<![A-Za-z0-9._%+\-])[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,24}(?![A-Za-z0-9])"#, in: text) {
            let trimmed = match.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?"))
            guard !trimmed.contains(".."),
                  let atIdx = trimmed.firstIndex(of: "@") else { continue }
            let localPart = String(trimmed[..<atIdx])
            let domainPart = String(trimmed[trimmed.index(after: atIdx)...]).lowercased()
            guard !localPart.isEmpty, !localPart.hasPrefix("."), !localPart.hasSuffix("."),
                  !domainPart.hasPrefix("."), !domainPart.hasSuffix(".") else { continue }
            let normalizedEmail = "\(localPart)@\(domainPart)"
            capturedEmailStrings.append(normalizedEmail.lowercased())
            appendUnique(StillPhotoSmartTextEntity(
                kind: .email,
                displayLabel: normalizedEmail,
                copyValue: normalizedEmail
            ))
        }

        // 3. Phone Numbers (VN Mobile, VN Landline 02x, VN Hotlines 1800/1900, International +CC)
        var capturedPhoneDigits = Set<String>()

        func isPrecededByNonPhoneIdentifier(at matchRange: Range<String.Index>, in source: String) -> Bool {
            let lookbackStart = source.index(matchRange.lowerBound, offsetBy: -26, limitedBy: source.startIndex) ?? source.startIndex
            let prefix = source[lookbackStart..<matchRange.lowerBound].lowercased()
            // Only look back to the last newline so previous lines don't pollute
            let sameLinePrefix = prefix.components(separatedBy: .newlines).last ?? prefix
            let phoneKeywords = ["đt", "sđt", "sdt", "tel", "phone", "hotline", "zalo", "call", "liên hệ", "lh:", "di động", "mobile"]
            let nonPhoneKeywords = ["mst", "mã số thuế", "ma so thue", "tax", "stk", "số tk", "tài khoản", "tai khoan", "cccd", "cmnd", "căn cước", "mã đơn", "vận đơn", "hóa đơn"]
            let lastNonPhone = nonPhoneKeywords.compactMap { sameLinePrefix.range(of: $0, options: .backwards)?.upperBound }.max()
            guard let nonPhoneEnd = lastNonPhone else { return false }
            let lastPhone = phoneKeywords.compactMap { sameLinePrefix.range(of: $0, options: .backwards)?.upperBound }.max()
            if let phoneEnd = lastPhone, phoneEnd > nonPhoneEnd {
                return false
            }
            return true
        }

        // 3a. Vietnamese Mobile (+84 / (+84) / +84 (0) / 0 / (0xx) + [35789] + 8 digits; horizontal whitespace only!)
        let vnMobilePattern = #"(?<!\d)(?:\(\+?84\)|\+?84|\(0|0)(?:[ \t.\-]*(?:\(0\)|0))?[ \t.\-]?([35789])\)?(?:[ \t.\-)]{0,2}\d){8}(?!\d)"#
        for item in regexMatchesWithRanges(vnMobilePattern, in: text) {
            guard !isPrecededByNonPhoneIdentifier(at: item.range, in: text) else { continue }
            var digits = item.text.filter(\.isNumber)
            let rawDigits = digits
            if digits.hasPrefix("840") && digits.count == 12 && (item.text.contains("+") || item.text.contains("(0)")) {
                digits = "0" + digits.dropFirst(3)
            } else if digits.hasPrefix("84") && digits.count == 11 {
                digits = "0" + digits.dropFirst(2)
            }
            guard digits.hasPrefix("0") && digits.count == 10 else { continue }
            guard !capturedTaxID.contains(digits) && !capturedCCCD.contains(digits) else { continue }
            capturedPhoneDigits.insert(digits)
            capturedPhoneDigits.insert(rawDigits)
            let formatted = "\(digits.prefix(4)) \(digits.dropFirst(4).prefix(3)) \(digits.suffix(3))"
            appendUnique(StillPhotoSmartTextEntity(
                kind: .phoneNumber,
                displayLabel: formatted,
                copyValue: digits,
                secondaryValue: StillPhotoSmartTextEntity.PhoneCategory.vietnamMobile.rawValue
            ))
        }

        // 3b. Vietnamese Landlines (11 digits starting with 02x: 024/028 + 8 digits, or 02xx + 7 digits)
        let vnLandlinePattern = #"(?<!\d)(?:\(\+?84\)?[ \t.\-]*(?:\(0\)|0)?|\+84[ \t.\-]*(?:\(0\)|0)?|\(?0)2\d{1,2}\)?(?:[ \t.\-)]{0,2}\d){7,8}(?!\d)"#
        for item in regexMatchesWithRanges(vnLandlinePattern, in: text) {
            guard !isPrecededByNonPhoneIdentifier(at: item.range, in: text) else { continue }
            var digits = item.text.filter(\.isNumber)
            let rawDigits = digits
            if digits.hasPrefix("840") && digits.count == 13 && (item.text.contains("+") || item.text.contains("(0)")) {
                digits = "0" + digits.dropFirst(3)
            } else if digits.hasPrefix("84") && digits.count == 12 {
                digits = "0" + digits.dropFirst(2)
            }
            guard digits.hasPrefix("02") && digits.count == 11 else { continue }
            guard !capturedPhoneDigits.contains(digits) && !capturedTaxID.contains(digits) && !capturedCCCD.contains(digits) else { continue }
            capturedPhoneDigits.insert(digits)
            capturedPhoneDigits.insert(rawDigits)
            let formatted: String
            if digits.hasPrefix("024") || digits.hasPrefix("028") {
                formatted = "\(digits.prefix(3)) \(digits.dropFirst(3).prefix(4)) \(digits.suffix(4))"
            } else {
                formatted = "\(digits.prefix(4)) \(digits.dropFirst(4).prefix(3)) \(digits.suffix(4))"
            }
            appendUnique(StillPhotoSmartTextEntity(
                kind: .phoneNumber,
                displayLabel: formatted,
                copyValue: digits,
                subtitle: "Máy bàn",
                secondaryValue: StillPhotoSmartTextEntity.PhoneCategory.vietnamLandline.rawValue
            ))
        }

        // 3c. Vietnamese Hotlines (1800 / 1900 — supports 4-4, 4-3-3, 4-2-2-2, 4-4-2, and 4-6 groupings)
        for item in regexMatchesWithRanges(#"(?<!\d)(?:1800|1900)(?:[ \t.\-]?\d){4}(?:(?:[ \t.\-]?\d){2})?(?!\d)"#, in: text) {
            guard !isPrecededByNonPhoneIdentifier(at: item.range, in: text) else { continue }
            let digits = item.text.filter(\.isNumber)
            guard digits.count == 8 || digits.count == 10 else { continue }
            capturedPhoneDigits.insert(digits)
            appendUnique(StillPhotoSmartTextEntity(
                kind: .phoneNumber,
                displayLabel: item.text.trimmingCharacters(in: .whitespaces),
                copyValue: digits,
                subtitle: "Tổng đài",
                secondaryValue: StillPhotoSmartTextEntity.PhoneCategory.vietnamHotline.rawValue
            ))
        }

        // 3d. International Phone Numbers (explicit leading `+`, non-84 country code, 8..15 digits)
        for item in regexMatchesWithRanges(#"(?<![\dA-Za-z])\+(?!84)[1-9]\d{0,2}(?:[ \t.\-]?\(?\d{1,4}\)?){2,5}(?!\d)"#, in: text) {
            guard !isPrecededByNonPhoneIdentifier(at: item.range, in: text) else { continue }
            let digits = item.text.filter(\.isNumber)
            let hasFormattingSep = item.text.contains(" ") || item.text.contains("-") || item.text.contains("(") || item.text.contains(".")
            guard (8...15).contains(digits.count), (hasFormattingSep || digits.count >= 10) else { continue }
            guard !capturedPhoneDigits.contains(digits) else { continue }
            let normalized = "+\(digits)"
            capturedPhoneDigits.insert(digits)
            capturedPhoneDigits.insert(normalized)
            appendUnique(StillPhotoSmartTextEntity(
                kind: .phoneNumber,
                displayLabel: item.text.trimmingCharacters(in: .whitespaces),
                copyValue: normalized,
                subtitle: "Quốc tế",
                secondaryValue: StillPhotoSmartTextEntity.PhoneCategory.international.rawValue
            ))
        }

        // 4. URLs (explicit http/https/www + high-confidence bare domains with service badges)
        var capturedURLLower = Set<String>()
        for match in regexMatches(#"(?i)\b(?:https?://[^\s<>()]+|www\.[^\s<>()]+)"#, in: text) {
            let cleaned = trimTrailingURLPunctuation(match)
            guard !cleaned.isEmpty, StillPhotoSmartEntityRouter.normalizedWebURL(for: cleaned) != nil else { continue }
            capturedURLLower.insert(cleaned.lowercased())
            let (display, serviceLabel) = formatURLDisplayAndService(cleaned)
            appendUnique(StillPhotoSmartTextEntity(
                kind: .url,
                displayLabel: display,
                copyValue: cleaned,
                subtitle: serviceLabel
            ))
        }

        let bareDomainPattern = #"(?i)(?<![A-Za-z0-9@._%+\-/])(?:[A-Za-z0-9](?:[A-Za-z0-9\-]{0,61}[A-Za-z0-9])?\.)+(?:vn|com\.vn|edu\.vn|gov\.vn|org\.vn|net\.vn|com|net|org|io|app|me|ai|dev|co|ee|ly|gl)(?:/[^\s<>()]*)?"#
        for match in regexMatches(bareDomainPattern, in: text) {
            let cleaned = trimTrailingURLPunctuation(match)
            let lower = cleaned.lowercased()
            guard !lower.isEmpty else { continue }
            // Skip if already part of a captured email or full URL
            if capturedEmailStrings.contains(where: { $0.hasSuffix("@\(lower)") || $0 == lower }) { continue }
            if capturedURLLower.contains(where: { $0.contains(lower) }) { continue }
            // Skip common filenames (photo.jpg, file.pdf)
            if let dotPart = lower.split(separator: "/").first?.split(separator: ".").last,
               nonURLFileExtensions.contains(String(dotPart)) { continue }
            guard let normalized = StillPhotoSmartEntityRouter.normalizedWebURL(for: cleaned),
                  let host = normalized.host, host.count >= 4 else { continue }
            capturedURLLower.insert(lower)
            let (display, serviceLabel) = formatURLDisplayAndService(cleaned)
            appendUnique(StillPhotoSmartTextEntity(
                kind: .url,
                displayLabel: display,
                copyValue: cleaned,
                subtitle: serviceLabel
            ))
        }

        // 5. GPS Coordinates (strict >= 4 decimal places on BOTH lat & lon)
        let coordPattern = #"(?<!\d)(-?\d{1,2}\.\d{4,8})\s*°?\s*([NSns])?\s*[,;\s]\s*(-?\d{1,3}\.\d{4,8})\s*°?\s*([EWew])?(?!\d)"#
        if let coordRegex = try? NSRegularExpression(pattern: coordPattern, options: []) {
            let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in coordRegex.matches(in: text, options: [], range: fullRange) {
                guard let latR = Range(match.range(at: 1), in: text),
                      let lonR = Range(match.range(at: 3), in: text),
                      var lat = Double(text[latR]),
                      var lon = Double(text[lonR]) else { continue }
                if let nsR = Range(match.range(at: 2), in: text), text[nsR].uppercased() == "S" { lat = -abs(lat) }
                if let ewR = Range(match.range(at: 4), in: text), text[ewR].uppercased() == "W" { lon = -abs(lon) }
                guard abs(lat) <= 90.0, abs(lon) <= 180.0, !(lat == 0 && lon == 0) else { continue }
                let formatted = String(format: "%.5f, %.5f", lat, lon)
                appendUnique(StillPhotoSmartTextEntity(
                    kind: .coordinates,
                    displayLabel: formatted,
                    copyValue: String(format: "%.6f, %.6f", lat, lon),
                    latitude: lat,
                    longitude: lon
                ))
            }
        }

        // 6. Physical Street Addresses (Vietnamese structured lines + Foundation NSDataDetector for EN/International)
        var capturedAddressesLower: [String] = []
        extractVietnameseAddresses(from: lines) { address in
            capturedAddressesLower.append(address.lowercased())
            appendUnique(StillPhotoSmartTextEntity(
                kind: .address,
                displayLabel: truncateForChip(address, maxChars: 34),
                copyValue: address
            ))
        }
        extractInternationalAddresses(from: text, existingLower: capturedAddressesLower) { address in
            capturedAddressesLower.append(address.lowercased())
            appendUnique(StillPhotoSmartTextEntity(
                kind: .address,
                displayLabel: truncateForChip(address, maxChars: 34),
                copyValue: address
            ))
        }

        // 7. Dates & Event Times (VN dd/MM/yyyy + HH:mm / HHhMM + ISO yyyy-MM-dd, excluding DOB / Expiry / ID noise)
        extractDatesAndEvents(from: lines) { entity in
            appendUnique(entity)
        }

        // 8. Wi-Fi Credentials (Password + optional SSID when Wi-Fi context is present)
        extractWiFiCredentials(from: lines, fullTextLower: text.lowercased()) { entity in
            appendUnique(entity)
        }

        // 9. Vietnamese Bank Account Numbers (STK) with Bank Name Detection
        let detectedDocumentBank = detectBankName(in: text.lowercased())
        var capturedBankDigits = Set<String>()
        for line in lines {
            let lower = line.lowercased()
            let lineBank = detectBankName(in: lower)
            let hasBankContext = lineBank != nil
                || lower.contains("stk")
                || lower.contains("số tk")
                || lower.contains("so tk")
                || lower.contains("tài khoản")
                || lower.contains("tai khoan")
                || lower.contains("account")
                || lower.contains("chuyển khoản")
                || lower.contains("chuyen khoan")
            guard hasBankContext else { continue }

            for match in regexMatches(#"(?<!\d)\d(?:[\s.\-]?\d){5,18}(?!\d)"#, in: line) {
                let digits = match.filter(\.isNumber)
                guard (6...19).contains(digits.count) else { continue }
                if capturedPhoneDigits.contains(digits) || capturedCCCD.contains(digits) || capturedTaxID.contains(digits) { continue }
                // Avoid matching dates like 29/11/2026 or 29.11.2026
                if match.contains(".") && digits.count == 8 { continue }
                // Avoid matching formatted currency amounts (e.g. "1.250.000" followed by đ/VND on same line)
                if lower.contains("\(match.lowercased())đ") || lower.contains("\(match.lowercased()) đ") || lower.contains("\(match.lowercased()) vnd") {
                    continue
                }
                capturedBankDigits.insert(digits)
                appendUnique(StillPhotoSmartTextEntity(
                    kind: .bankAccount,
                    displayLabel: digits,
                    copyValue: digits,
                    subtitle: lineBank ?? detectedDocumentBank ?? "Ngân hàng",
                    rawNumericValue: digits
                ))
            }
        }

        // 10. Shipping / Waybill Tracking Codes (SPX, GHTK, GHN, Viettel Post, VNPost, J&T)
        extractTrackingCodes(
            from: text,
            lines: lines,
            excludedNumbers: capturedPhoneDigits.union(capturedCCCD).union(capturedTaxID).union(capturedBankDigits)
        ) { entity in
            appendUnique(entity)
        }

        // 11. VND Currency Amounts (keep up to top 3 largest amounts so long receipts don't crowd out contacts/links)
        var currencyCandidates: [(numeric: Int64, entity: StillPhotoSmartTextEntity)] = []
        var seenCurrencyValues = Set<String>()
        for match in regexMatches(#"(?i)(?<!\d)\d{1,3}(?:[.,]\d{3})+\s*(?:vnđ|vnd|đ)\b|\b\d{4,}\s*(?:vnđ|vnd|đ)\b"#, in: text) {
            let trimmed = match.trimmingCharacters(in: .whitespaces)
            let digitsOnly = trimmed.filter(\.isNumber)
            guard !digitsOnly.isEmpty, let numericVal = Int64(digitsOnly), seenCurrencyValues.insert(trimmed.lowercased()).inserted else { continue }
            currencyCandidates.append((
                numeric: numericVal,
                entity: StillPhotoSmartTextEntity(
                    kind: .currencyVND,
                    displayLabel: trimmed,
                    copyValue: trimmed,
                    rawNumericValue: digitsOnly
                )
            ))
        }
        if currencyCandidates.count > 3 {
            currencyCandidates.sort { $0.numeric > $1.numeric }
            currencyCandidates = Array(currencyCandidates.prefix(3))
        }
        for item in currencyCandidates {
            appendUnique(item.entity)
        }

        // Sort into clear action-first UX priority while preserving relative extraction order within each kind
        let indexed = entities.enumerated().sorted { a, b in
            let pa = priorityOrder[a.element.kind] ?? 99
            let pb = priorityOrder[b.element.kind] ?? 99
            if pa != pb { return pa < pb }
            return a.offset < b.offset
        }
        return Array(indexed.map(\.element).prefix(12))
    }

    // MARK: - Specialized Sub-Extractors

    private static func extractVietnameseAddresses(from lines: [String], emit: (String) -> Void) {
        let explicitPrefixRegex = try? NSRegularExpression(
            pattern: #"(?i)^[\s•\-–*]*((?:địa\s*chỉ|dia\s*chi|đ/c|đc|address|addr|trụ\s*sở|chi\s*nhánh(?:\s*\d+)?|cơ\s*sở(?:\s*\d+)?|văn\s*phòng(?:\s*\d+)?)\s*[:\-]\s*)(.+)$"#,
            options: []
        )
        let leadingOwnLabelRegex = try? NSRegularExpression(
            pattern: #"(?i)^[\s•\-–*]*(?:địa\s*chỉ|dia\s*chi|đ/c|đc|address|addr|trụ\s*sở|chi\s*nhánh|cơ\s*sở|văn\s*phòng|đt|sđt|sdt|tel|phone|hotline|email|web|website|stk|mst|cccd|wi-?fi|mật\s*khẩu)\b[^,\n]{0,12}[:\-]"#,
            options: []
        )
        let trailingContactCutoff = try? NSRegularExpression(
            pattern: #"(?i)(?:\s*[-–|·•/,]\s*|\s+)(?<![\p{L}\d])(?:đt|sđt|sdt|tel|phone|hotline|email|e-mail|web|website|fax|zalo)\s*(?::|\.\s*[\d+]|\s+[\d+])\s*.*$"#,
            options: []
        )

        var idx = 0
        while idx < lines.count {
            let line = lines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.count >= 8 else {
                idx += 1
                continue
            }

            var candidate: String? = nil
            var matchedExplicit = false

            if let regex = explicitPrefixRegex {
                let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
                if let match = regex.firstMatch(in: line, options: [], range: nsRange),
                   let bodyRange = Range(match.range(at: 2), in: line) {
                    candidate = String(line[bodyRange])
                    matchedExplicit = true
                }
            }

            if candidate == nil, line.count <= 160 {
                let lower = line.lowercased()
                let isNoiseLine = lower.contains("stk") || lower.contains("chuyển khoản") || lower.contains("cccd") || lower.contains("http://") || lower.contains("https://")
                if !isNoiseLine && vietnameseAddressTierCount(in: lower) >= 2 {
                    candidate = line
                }
            }

            if var addr = candidate {
                // Check if next line is an unlabeled administrative continuation (e.g. "Phường Bến Nghé, Q.1, TP.HCM - ĐT: ...")
                if matchedExplicit && idx + 1 < lines.count {
                    let nextLine = lines[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    let nextLower = nextLine.lowercased()
                    let nextRange = NSRange(nextLine.startIndex..<nextLine.endIndex, in: nextLine)
                    let startsWithOwnLabel = leadingOwnLabelRegex?.firstMatch(in: nextLine, options: [], range: nextRange) != nil
                    let nextHasOwnLabel = startsWithOwnLabel || nextLower.contains("@") || nextLower.contains("http")
                    if !nextHasOwnLabel && nextLine.count >= 6 && nextLine.count <= 120 && vietnameseAddressTierCount(in: nextLower) >= 1 {
                        addr = "\(addr), \(nextLine)"
                        idx += 1
                    }
                }

                if let cutoff = trailingContactCutoff {
                    let nsRange = NSRange(addr.startIndex..<addr.endIndex, in: addr)
                    addr = cutoff.stringByReplacingMatches(in: addr, options: [], range: nsRange, withTemplate: "")
                }

                addr = addr.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:-–|/")))
                let letterCount = addr.filter(\.isLetter).count
                if addr.count >= 10 && addr.count <= 180 && letterCount >= 6 {
                    emit(addr)
                }
            }
            idx += 1
        }
    }

    private static func vietnameseAddressTierCount(in lower: String) -> Int {
        var tiers = 0
        // Tier 1: Street / House number / Building
        if !regexMatches(#"(?i)(?:^|[\s,])(?:số\s*\d+|\d+[a-z]?(?:/\d+[a-z]?)*\s+\p{L}{2,}|(?:đường|duong|phố|ngõ|ngách|hẻm|khu\s*phố|kp\.|tầng|lầu|tòa\s*nhà|chung\s*cư)\s+[\p{L}\d])"#, in: lower).isEmpty {
            tiers += 1
        }
        // Tier 2: Ward / Commune
        if !regexMatches(#"(?i)(?:^|[\s,])(?:phường|phuong|p\.|xã|xa|thị\s*trấn|tt\.)\s*[\p{L}\d]"#, in: lower).isEmpty {
            tiers += 1
        }
        // Tier 3: District
        if !regexMatches(#"(?i)(?:^|[\s,])(?:quận|quan|q\.|huyện|huyen|h\.|thị\s*xã|tx\.)\s*[\p{L}\d]"#, in: lower).isEmpty {
            tiers += 1
        }
        // Tier 4: City / Major Vietnamese Province
        if !regexMatches(#"(?i)(?:^|[\s,])(?:tp\.?\s*hcm|tp\.?\s*hồ\s*chí\s*minh|thành\s*phố|thanh\s*pho|tp\.|tỉnh|hà\s*nội|ha\s*noi|hồ\s*chí\s*minh|ho\s*chi\s*minh|đà\s*nẵng|da\s*nang|hải\s*phòng|cần\s*thơ|bình\s*dương|đồng\s*nai|khánh\s*hòa|nha\s*trang|đà\s*lạt|vũng\s*tàu|thừa\s*thiên\s*huế|bắc\s*ninh|quảng\s*ninh)\b"#, in: lower).isEmpty {
            tiers += 1
        }
        return tiers
    }

    private static func extractInternationalAddresses(
        from text: String,
        existingLower: [String],
        emit: (String) -> Void
    ) {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue) else {
            return
        }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in detector.matches(in: text, options: [], range: fullRange) {
            guard let components = match.addressComponents,
                  let street = components[.street], !street.isEmpty else { continue }
            let hasSecondary = (components[.city]?.isEmpty == false)
                || (components[.zip]?.isEmpty == false)
                || (components[.state]?.isEmpty == false)
            guard hasSecondary, let range = Range(match.range, in: text) else { continue }
            let raw = String(text[range])
                .replacingOccurrences(of: "\n", with: ", ")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:")))
            guard raw.count >= 10 && raw.count <= 160 else { continue }
            let lower = raw.lowercased()
            if existingLower.contains(where: { $0.contains(lower) || lower.contains($0) }) { continue }
            emit(raw)
        }
    }

    private static func extractDatesAndEvents(from lines: [String], emit: (StillPhotoSmartTextEntity) -> Void) {
        let excludedDateLineKeywords = [
            "ngày sinh", "ngay sinh", "date of birth", "dob", "sinh ngày",
            "ngày cấp", "ngay cap", "có giá trị đến", "co gia tri den", "date of expiry",
            "nsx", "hsd", "mfg", "exp", "hạn sử dụng", "han su dung", "ngày sản xuất"
        ]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current

        let timeThenDate = try? NSRegularExpression(
            pattern: #"(?i)(?<!\d)(\d{1,2})\s*[:hH]\s*(\d{2})\s*(?:[,·\-–]\s*|\s+(?:ngày|ngay)\s+|\s+)(\d{1,2})[/\-](\d{1,2})[/\-](20\d{2})(?!\d)"#,
            options: []
        )
        let dateThenTime = try? NSRegularExpression(
            pattern: #"(?i)(?<!\d)(\d{1,2})[/\-](\d{1,2})[/\-](20\d{2})\s*(?:[,·\-–]\s*|\s*(?:lúc|luc|vào\s*lúc|at)\s+|\s+)(\d{1,2})\s*[:hH]\s*(\d{2})(?!\d)"#,
            options: []
        )
        let vietnameseProseDate = try? NSRegularExpression(
            pattern: #"(?i)(?:ngày|ngay)\s+(\d{1,2})\s+(?:tháng|thang)\s+(\d{1,2})\s+(?:năm|nam)\s+(20\d{2})(?!\d)"#,
            options: []
        )
        let numericDate = try? NSRegularExpression(
            pattern: #"(?<!\d)(\d{1,2})[/\-](\d{1,2})[/\-](20\d{2})(?!\d)"#,
            options: []
        )
        let isoDate = try? NSRegularExpression(
            pattern: #"(?<!\d)(20\d{2})-(\d{2})-(\d{2})(?!\d)"#,
            options: []
        )

        var seenDates = Set<String>()

        func makeDateEntity(day: Int, month: Int, year: Int, hour: Int?, minute: Int?, contextLine: String) -> StillPhotoSmartTextEntity? {
            guard (2020...2099).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
            if let h = hour, !(0...23).contains(h) { return nil }
            if let m = minute, !(0...59).contains(m) { return nil }

            var comps = DateComponents()
            comps.year = year
            comps.month = month
            comps.day = day
            comps.hour = hour ?? 9
            comps.minute = minute ?? 0
            comps.second = 0
            guard let date = calendar.date(from: comps) else { return nil }
            // Verify calendar round-trip (rejects 31/02/2026 etc.)
            let verified = calendar.dateComponents([.year, .month, .day], from: date)
            guard verified.year == year, verified.month == month, verified.day == day else { return nil }

            let key = "\(year)-\(month)-\(day)-\(hour ?? -1)-\(minute ?? -1)"
            guard seenDates.insert(key).inserted else { return nil }

            let dateStr = String(format: "%02d/%02d/%04d", day, month, year)
            let display: String
            let copyVal: String
            if let h = hour, let m = minute {
                let timeStr = String(format: "%02d:%02d", h, m)
                display = "\(timeStr) · \(dateStr)"
                copyVal = "\(timeStr) \(dateStr)"
            } else {
                display = dateStr
                copyVal = dateStr
            }

            let suggestedTitle = extractEventTitleHint(from: contextLine)
            return StillPhotoSmartTextEntity(
                kind: .dateTime,
                displayLabel: display,
                copyValue: copyVal,
                secondaryValue: suggestedTitle,
                eventTimestamp: date.timeIntervalSince1970,
                eventHasExplicitTime: hour != nil
            )
        }

        for line in lines {
            let lower = line.lowercased()
            if excludedDateLineKeywords.contains(where: { lower.contains($0) }) { continue }
            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            var matchedDateWithTimeOnLine = false

            if let rx = timeThenDate {
                for m in rx.matches(in: line, options: [], range: nsRange) {
                    guard let h = intGroup(m, 1, in: line),
                          let min = intGroup(m, 2, in: line),
                          let d = intGroup(m, 3, in: line),
                          let mo = intGroup(m, 4, in: line),
                          let y = intGroup(m, 5, in: line),
                          let entity = makeDateEntity(day: d, month: mo, year: y, hour: h, minute: min, contextLine: line) else { continue }
                    matchedDateWithTimeOnLine = true
                    emit(entity)
                }
            }

            if let rx = dateThenTime {
                for m in rx.matches(in: line, options: [], range: nsRange) {
                    guard let d = intGroup(m, 1, in: line),
                          let mo = intGroup(m, 2, in: line),
                          let y = intGroup(m, 3, in: line),
                          let h = intGroup(m, 4, in: line),
                          let min = intGroup(m, 5, in: line),
                          let entity = makeDateEntity(day: d, month: mo, year: y, hour: h, minute: min, contextLine: line) else { continue }
                    matchedDateWithTimeOnLine = true
                    emit(entity)
                }
            }

            if matchedDateWithTimeOnLine { continue }

            if let rx = vietnameseProseDate {
                for m in rx.matches(in: line, options: [], range: nsRange) {
                    guard let d = intGroup(m, 1, in: line),
                          let mo = intGroup(m, 2, in: line),
                          let y = intGroup(m, 3, in: line),
                          let entity = makeDateEntity(day: d, month: mo, year: y, hour: nil, minute: nil, contextLine: line) else { continue }
                    emit(entity)
                }
            }

            if let rx = numericDate {
                for m in rx.matches(in: line, options: [], range: nsRange) {
                    guard let d = intGroup(m, 1, in: line),
                          let mo = intGroup(m, 2, in: line),
                          let y = intGroup(m, 3, in: line),
                          let entity = makeDateEntity(day: d, month: mo, year: y, hour: nil, minute: nil, contextLine: line) else { continue }
                    emit(entity)
                }
            }

            if let rx = isoDate {
                for m in rx.matches(in: line, options: [], range: nsRange) {
                    guard let y = intGroup(m, 1, in: line),
                          let mo = intGroup(m, 2, in: line),
                          let d = intGroup(m, 3, in: line),
                          let entity = makeDateEntity(day: d, month: mo, year: y, hour: nil, minute: nil, contextLine: line) else { continue }
                    emit(entity)
                }
            }
        }
    }

    private static func extractEventTitleHint(from line: String) -> String? {
        let lower = line.lowercased()
        if lower.contains("họp") || lower.contains("meeting") { return "Cuộc họp" }
        if lower.contains("khám") || lower.contains("bệnh viện") || lower.contains("nha khoa") { return "Lịch khám" }
        if lower.contains("phỏng vấn") || lower.contains("interview") { return "Lịch phỏng vấn" }
        if lower.contains("bay") || lower.contains("chuyến bay") || lower.contains("flight") { return "Chuyến bay" }
        if lower.contains("hội thảo") || lower.contains("workshop") || lower.contains("sự kiện") { return "Sự kiện" }
        if lower.contains("tiệc") || lower.contains("sinh nhật") || lower.contains("cưới") { return "Lịch hẹn" }
        return nil
    }

    private static func extractWiFiCredentials(
        from lines: [String],
        fullTextLower: String,
        emit: (StillPhotoSmartTextEntity) -> Void
    ) {
        let hasWiFiCue = fullTextLower.contains("wifi")
            || fullTextLower.contains("wi-fi")
            || fullTextLower.contains("wlan")
            || fullTextLower.contains("mạng không dây")
        guard hasWiFiCue else { return }

        let ssidRegex = try? NSRegularExpression(
            pattern: #"(?i)(?:ssid|tên\s*mạng|tên\s*wi-?fi|network|wi-?fi(?:\s*name)?)\s*[:=]\s*([^\r\n]{1,64})$"#,
            options: []
        )
        let passRegex = try? NSRegularExpression(
            pattern: #"(?i)(?:pass\s*wi-?fi|wi-?fi\s*pass|mật\s*khẩu\s*wi-?fi|mật\s*khẩu|mat\s*khau|password|pass|mk|pwd)\s*[:=]\s*([^\r\n]{4,64})$"#,
            options: []
        )

        var detectedSSID: String? = nil
        var detectedPasswords: [String] = []
        let ignoredPassValues: Set<String> = ["free", "miễn phí", "mien phi", "không có", "khong co", "none", "open"]

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)

            if let rx = passRegex,
               let match = rx.firstMatch(in: trimmed, options: [], range: nsRange),
               let valRange = Range(match.range(at: 1), in: trimmed) {
                let rawPass = String(trimmed[valRange]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                if rawPass.count >= 4 && !ignoredPassValues.contains(rawPass.lowercased()) {
                    detectedPasswords.append(rawPass)
                }
                continue
            }

            if detectedSSID == nil,
               let rx = ssidRegex,
               let match = rx.firstMatch(in: trimmed, options: [], range: nsRange),
               let valRange = Range(match.range(at: 1), in: trimmed) {
                let rawSSID = String(trimmed[valRange]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                if !rawSSID.isEmpty && !rawSSID.lowercased().hasPrefix("pass") {
                    detectedSSID = rawSSID
                }
            }
        }

        for pass in detectedPasswords {
            let subtitle = detectedSSID != nil ? "Wi-Fi · \(detectedSSID!)" : "Wi-Fi"
            emit(StillPhotoSmartTextEntity(
                kind: .wifiPassword,
                displayLabel: pass,
                copyValue: pass,
                subtitle: subtitle,
                secondaryValue: detectedSSID
            ))
        }
    }

    private static func extractTrackingCodes(
        from text: String,
        lines: [String],
        excludedNumbers: Set<String>,
        emit: (StillPhotoSmartTextEntity) -> Void
    ) {
        // 10a. Unambiguous Vietnamese carrier formats (SPX, GHTK)
        for code in regexMatches(#"(?<![A-Za-z0-9])SPXVN[A-Z0-9]{9,14}(?![A-Za-z0-9])"#, in: text) {
            emit(StillPhotoSmartTextEntity(
                kind: .trackingCode,
                displayLabel: code,
                copyValue: code,
                subtitle: "SPX",
                secondaryValue: "SPX"
            ))
        }
        for code in regexMatches(#"(?<![A-Za-z0-9])S\d{7,9}\.[A-Z0-9.\-]{6,20}(?![A-Za-z0-9])"#, in: text) {
            emit(StillPhotoSmartTextEntity(
                kind: .trackingCode,
                displayLabel: code,
                copyValue: code,
                subtitle: "GHTK",
                secondaryValue: "GHTK"
            ))
        }

        // 10b. Context-gated waybill / tracking numbers
        for line in lines {
            let lower = line.lowercased()
            let carrier: String?
            if lower.contains("spx") || lower.contains("shopee express") { carrier = "SPX" }
            else if lower.contains("ghn") || lower.contains("giao hàng nhanh") { carrier = "GHN" }
            else if lower.contains("ghtk") || lower.contains("giao hàng tiết kiệm") { carrier = "GHTK" }
            else if lower.contains("viettel post") || lower.contains("vtp") { carrier = "Viettel Post" }
            else if lower.contains("vnpost") || lower.contains("bưu điện") { carrier = "VNPost" }
            else if lower.contains("j&t") { carrier = "J&T" }
            else { carrier = nil }

            let hasTrackingContext = carrier != nil
                || lower.contains("mã vận đơn")
                || lower.contains("ma van don")
                || lower.contains("vận đơn")
                || lower.contains("tracking")
                || lower.contains("waybill")
                || lower.contains("awb")
            guard hasTrackingContext else { continue }

            for code in regexMatches(#"(?<![A-Za-z0-9])[A-Z0-9]{8,22}(?![A-Za-z0-9])"#, in: line) {
                let digitCount = code.filter(\.isNumber).count
                guard digitCount >= 5, !excludedNumbers.contains(code) else { continue }
                // Require either explicit "vận đơn"/"tracking"/"waybill" OR mixed letters+digits
                let hasLetters = code.contains(where: \.isLetter)
                if !hasLetters && !(lower.contains("vận đơn") || lower.contains("van don") || lower.contains("tracking") || lower.contains("waybill") || lower.contains("awb")) {
                    continue
                }
                emit(StillPhotoSmartTextEntity(
                    kind: .trackingCode,
                    displayLabel: code,
                    copyValue: code,
                    subtitle: carrier ?? "Vận đơn",
                    secondaryValue: carrier
                ))
            }
        }
    }

    // MARK: - Formatting & Regex Helpers

    private static func trimTrailingURLPunctuation(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?]}\"'"))
        while s.hasSuffix(")") && !s.contains("(") {
            s.removeLast()
        }
        return s
    }

    private static func formatURLDisplayAndService(_ rawURL: String) -> (display: String, service: String?) {
        var display = rawURL
        for prefix in ["https://", "http://", "HTTPS://", "HTTP://"] {
            if display.hasPrefix(prefix) {
                display = String(display.dropFirst(prefix.count))
                break
            }
        }
        if display.lowercased().hasPrefix("www.") {
            display = String(display.dropFirst(4))
        }
        if display.hasSuffix("/") {
            display.removeLast()
        }

        let host = StillPhotoSmartEntityRouter.normalizedWebURL(for: rawURL)?.host?.lowercased() ?? ""
        let lowerPath = rawURL.lowercased()
        let service: String?
        if host.contains("zalo.me") { service = "Zalo" }
        else if host.contains("facebook.com") || host == "fb.com" || host.hasSuffix(".fb.com") { service = "Facebook" }
        else if host.contains("instagram.com") { service = "Instagram" }
        else if host.contains("tiktok.com") { service = "TikTok" }
        else if host.contains("youtube.com") || host == "youtu.be" { service = "YouTube" }
        else if host == "t.me" || host.contains("telegram.me") { service = "Telegram" }
        else if host.contains("shopee.vn") || host == "shp.ee" { service = "Shopee" }
        else if host.contains("lazada.vn") { service = "Lazada" }
        else if host.contains("maps.apple.com") || host.contains("maps.google.") || host.contains("maps.app.goo.gl") || lowerPath.contains("goo.gl/maps") {
            service = "Bản đồ"
        } else {
            service = nil
        }

        return (truncateForChip(display, maxChars: 30), service)
    }

    private static func truncateForChip(_ value: String, maxChars: Int) -> String {
        guard value.count > maxChars else { return value }
        return String(value.prefix(maxChars - 1)) + "…"
    }

    private static func intGroup(_ match: NSTextCheckingResult, _ group: Int, in text: String) -> Int? {
        guard let r = Range(match.range(at: group), in: text) else { return nil }
        return Int(text[r])
    }

    private static func detectBankName(in lowercasedText: String) -> String? {
        for (pattern, display) in bankKeywords {
            if pattern.count <= 3 {
                let regex = "(?i)(?<![a-z0-9])\(NSRegularExpression.escapedPattern(for: pattern))(?![a-z0-9])"
                if !regexMatches(regex, in: lowercasedText).isEmpty {
                    return display
                }
            } else if lowercasedText.contains(pattern) {
                return display
            }
        }
        return nil
    }

    private static let regexCacheLock = NSLock()
    private static var regexCache: [String: NSRegularExpression] = [:]

    private static func cachedRegex(_ pattern: String) -> NSRegularExpression? {
        regexCacheLock.lock()
        if let existing = regexCache[pattern] {
            regexCacheLock.unlock()
            return existing
        }
        regexCacheLock.unlock()
        guard let compiled = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        regexCacheLock.lock()
        if regexCache.count < 256 {
            regexCache[pattern] = compiled
        }
        regexCacheLock.unlock()
        return compiled
    }

    private static func regexMatches(_ pattern: String, in text: String) -> [String] {
        regexMatchesWithRanges(pattern, in: text).map(\.text)
    }

    private static func regexMatchesWithRanges(_ pattern: String, in text: String) -> [(text: String, range: Range<String.Index>)] {
        guard let regex = cachedRegex(pattern) else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: nsRange).compactMap { result in
            guard let range = Range(result.range, in: text) else { return nil }
            return (String(text[range]), range)
        }
    }
}
