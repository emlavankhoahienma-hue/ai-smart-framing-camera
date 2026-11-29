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
        case bankAccount
        case citizenID
        case email
        case url
        case currencyVND

        public var symbolName: String {
            switch self {
            case .phoneNumber: return "phone.fill"
            case .bankAccount: return "creditcard.fill"
            case .citizenID: return "person.text.rectangle.fill"
            case .email: return "envelope.fill"
            case .url: return "safari.fill"
            case .currencyVND: return "dongsign.circle.fill"
            }
        }

        public var badgeTitle: String {
            switch self {
            case .phoneNumber: return "SĐT"
            case .bankAccount: return "STK"
            case .citizenID: return "CCCD"
            case .email: return "Email"
            case .url: return "Link"
            case .currencyVND: return "Số tiền"
            }
        }
    }

    public let id: UUID
    public let kind: Kind
    public let displayLabel: String
    public let copyValue: String
    public let subtitle: String?

    public init(
        id: UUID = UUID(),
        kind: Kind,
        displayLabel: String,
        copyValue: String,
        subtitle: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.displayLabel = displayLabel
        self.copyValue = copyValue
        self.subtitle = subtitle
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

// MARK: - Vietnamese Smart Entity Extractor (STK, SĐT, CCCD, Email, URL, VND)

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
        ("momo", "MoMo"),
        ("zalopay", "ZaloPay"),
    ]

    public static func extract(from rawText: String) -> [StillPhotoSmartTextEntity] {
        let text = VietnamesePhoneticsAnalyzer.normalizeNFC(rawText)
        guard !text.isEmpty else { return [] }

        var entities: [StillPhotoSmartTextEntity] = []
        var seenKeys = Set<String>()

        func appendUnique(
            kind: StillPhotoSmartTextEntity.Kind,
            display: String,
            copyValue: String,
            subtitle: String? = nil
        ) {
            let key = "\(kind.rawValue)|\(copyValue.lowercased())"
            guard !copyValue.isEmpty, seenKeys.insert(key).inserted else { return }
            entities.append(StillPhotoSmartTextEntity(
                kind: kind,
                displayLabel: display,
                copyValue: copyValue,
                subtitle: subtitle
            ))
        }

        // 1. Emails
        for match in regexMatches(#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, in: text) {
            appendUnique(kind: .email, display: match, copyValue: match)
        }

        // 2. URLs
        for match in regexMatches(#"(?i)\b(?:https?://[^\s<>()]+|www\.[^\s<>()]+)"#, in: text) {
            let cleaned = match.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)]}\"'"))
            appendUnique(kind: .url, display: cleaned, copyValue: cleaned)
        }

        // 3. Vietnamese Phone Numbers (+84/0[35789] + 8 digits, or 1800/1900 hotlines)
        var capturedPhoneDigits = Set<String>()
        for match in regexMatches(#"(?<!\d)(?:\+?84|0)(?:[\s.\-]?[35789])(?:[\s.\-]?\d){8}(?!\d)"#, in: text) {
            let digits = match.filter(\.isNumber)
            let normalized: String
            if digits.hasPrefix("84") && digits.count == 11 {
                normalized = "0" + digits.dropFirst(2)
            } else if digits.hasPrefix("0") && digits.count == 10 {
                normalized = digits
            } else {
                continue
            }
            capturedPhoneDigits.insert(normalized)
            let formatted = "\(normalized.prefix(4)) \(normalized.dropFirst(4).prefix(3)) \(normalized.suffix(3))"
            appendUnique(kind: .phoneNumber, display: formatted, copyValue: normalized)
        }
        for match in regexMatches(#"(?<!\d)(?:1800|1900)[\s.\-]?\d{4}(?:[\s.\-]?\d{2})?(?!\d)"#, in: text) {
            let digits = match.filter(\.isNumber)
            capturedPhoneDigits.insert(digits)
            appendUnique(kind: .phoneNumber, display: match.trimmingCharacters(in: .whitespaces), copyValue: digits, subtitle: "Tổng đài")
        }

        // 4. Citizen ID (CCCD - 12 digits with valid Vietnam province prefix 001..096 near context)
        var capturedCCCD = Set<String>()
        let lines = text.components(separatedBy: .newlines)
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
                        appendUnique(kind: .citizenID, display: match, copyValue: match, subtitle: "CCCD")
                    }
                }
            }
        }

        // 5. Vietnamese Bank Account Numbers (STK) with Bank Name Detection
        let detectedDocumentBank = detectBankName(in: text.lowercased())
        for line in lines {
            let lower = line.lowercased()
            let lineBank = detectBankName(in: lower)
            let hasBankContext = lineBank != nil
                || lower.contains("stk")
                || lower.contains("số tk")
                || lower.contains("tài khoản")
                || lower.contains("tai khoan")
                || lower.contains("account")
                || lower.contains("chuyển khoản")
            guard hasBankContext else { continue }

            for match in regexMatches(#"(?<!\d)\d(?:[\s.\-]?\d){5,18}(?!\d)"#, in: line) {
                let digits = match.filter(\.isNumber)
                guard (6...19).contains(digits.count) else { continue }
                if capturedPhoneDigits.contains(digits) || capturedCCCD.contains(digits) { continue }
                // Avoid matching dates like 29/11/2026 or 29.11.2026
                if match.contains(".") && digits.count == 8 { continue }
                appendUnique(
                    kind: .bankAccount,
                    display: digits,
                    copyValue: digits,
                    subtitle: lineBank ?? detectedDocumentBank ?? "Ngân hàng"
                )
            }
        }

        // 6. VND Currency Amounts (e.g., 65.000đ, 1,250,000 VND, 500.000 VNĐ)
        for match in regexMatches(#"(?i)(?<!\d)\d{1,3}(?:[.,]\d{3})+\s*(?:vnđ|vnd|đ)\b|\b\d{4,}\s*(?:vnđ|vnd|đ)\b"#, in: text) {
            let trimmed = match.trimmingCharacters(in: .whitespaces)
            let digitsOnly = trimmed.filter(\.isNumber)
            guard !digitsOnly.isEmpty else { continue }
            appendUnique(kind: .currencyVND, display: trimmed, copyValue: trimmed)
        }

        return Array(entities.prefix(8))
    }

    private static func detectBankName(in lowercasedText: String) -> String? {
        for (pattern, display) in bankKeywords {
            if pattern.count <= 3 {
                // Match short bank acronyms only on word boundaries (avoid matching "acb" inside words)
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

    private static func regexMatches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: nsRange).compactMap { result in
            guard let range = Range(result.range, in: text) else { return nil }
            return String(text[range])
        }
    }
}
