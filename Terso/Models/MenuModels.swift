import CoreGraphics
import Foundation
import UIKit

/// Normalized image-space bounding box in top-left origin `[0, 1]`.
struct NormalizedBox: Codable, Hashable, Sendable {
    let x: Double
    let y: Double
    let w: Double
    let h: Double

    var isValid: Bool {
        guard x.isFinite, y.isFinite, w.isFinite, h.isFinite else { return false }
        guard w >= 0.008, h >= 0.006, w <= 1.0, h <= 1.0 else { return false }
        guard x >= -0.05, y >= -0.05, x < 0.99, y < 0.99 else { return false }
        return true
    }

    var clampedRect: CGRect {
        let cx = min(max(x, 0), 0.99)
        let cy = min(max(y, 0), 0.99)
        let cw = min(max(w, 0.008), 1.0 - cx)
        let ch = min(max(h, 0.006), 1.0 - cy)
        return CGRect(x: cx, y: cy, width: cw, height: ch)
    }

    func rect(in size: CGSize) -> CGRect {
        let r = clampedRect
        return CGRect(
            x: r.origin.x * size.width,
            y: r.origin.y * size.height,
            width: r.size.width * size.width,
            height: r.size.height * size.height
        )
    }

    /// Crops a crisp upright thumbnail from a normalized `.up`-oriented UIImage.
    func cropImage(from image: UIImage) -> UIImage? {
        guard isValid, let cgImage = image.cgImage else { return nil }
        let pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
        let cropRect = rect(in: pixelSize).integral
        guard cropRect.width >= 16, cropRect.height >= 16,
              let cropped = cgImage.cropping(to: cropRect)
        else { return nil }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: .up)
    }
}

struct MenuDishItem: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let translatedName: String
    let originalName: String
    let category: String?
    let summary: String?
    let tags: [String]
    let originalPrice: Double?
    let originalCurrency: String?
    let dishImageBox: NormalizedBox?
    let textBox: NormalizedBox?

    init(
        id: UUID = UUID(),
        translatedName: String,
        originalName: String,
        category: String? = nil,
        summary: String? = nil,
        tags: [String] = [],
        originalPrice: Double? = nil,
        originalCurrency: String? = nil,
        dishImageBox: NormalizedBox? = nil,
        textBox: NormalizedBox? = nil
    ) {
        self.id = id
        self.translatedName = translatedName
        self.originalName = originalName
        self.category = category
        self.summary = summary
        self.tags = tags
        self.originalPrice = originalPrice
        self.originalCurrency = originalCurrency
        self.dishImageBox = dishImageBox
        self.textBox = textBox
    }

    static let allowedTags: Set<String> = [
        "微辣", "辣", "偏甜", "偏酸", "清淡", "招牌",
        "牛肉", "猪肉", "鸡肉", "海鲜", "甲壳类", "生食",
        "素食", "纯素", "含坚果", "含花生", "含乳制品", "含麸质", "含酒精", "含蛋",
    ]

    static let warningTags: Set<String> = [
        "微辣", "辣", "海鲜", "甲壳类", "生食", "含坚果", "含花生", "含乳制品", "含麸质", "含酒精", "含蛋",
    ]

    static let positiveTags: Set<String> = ["素食", "纯素", "清淡"]
}

struct MenuDishSection: Identifiable, Equatable, Sendable {
    let id: String
    let title: String?
    let dishes: [MenuDishItem]
}

struct MenuAnalysisResult: Equatable, Sendable {
    let isMenu: Bool
    let detectedLanguageCode: String?
    let detectedCurrencyCode: String?
    let dishes: [MenuDishItem]
    let fallbackParagraphs: [String]
    let engineLabel: String
    let isDebugFixture: Bool

    init(
        isMenu: Bool,
        detectedLanguageCode: String? = nil,
        detectedCurrencyCode: String? = nil,
        dishes: [MenuDishItem] = [],
        fallbackParagraphs: [String] = [],
        engineLabel: String = "AI",
        isDebugFixture: Bool = false
    ) {
        self.isMenu = isMenu
        self.detectedLanguageCode = detectedLanguageCode
        self.detectedCurrencyCode = detectedCurrencyCode
        self.dishes = dishes
        self.fallbackParagraphs = fallbackParagraphs
        self.engineLabel = engineLabel
        self.isDebugFixture = isDebugFixture
    }

    /// Groups dishes by their original menu category in first-seen order.
    /// When no dish carries a category, returns a single untitled flat section instead of inventing headings.
    nonisolated var groupedSections: [MenuDishSection] {
        guard !dishes.isEmpty else { return [] }

        let cleanedCategories: [String?] = dishes.map { dish in
            let trimmed = dish.category?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        guard cleanedCategories.contains(where: { $0 != nil }) else {
            return [MenuDishSection(id: "__all__", title: nil, dishes: dishes)]
        }

        var orderedKeys: [String] = []
        var displayTitles: [String: String] = [:]
        var buckets: [String: [MenuDishItem]] = [:]
        var uncategorized: [MenuDishItem] = []

        for (index, dish) in dishes.enumerated() {
            if let cat = cleanedCategories[index] {
                let key = cat.lowercased()
                if buckets[key] == nil {
                    orderedKeys.append(key)
                    displayTitles[key] = cat
                    buckets[key] = []
                }
                buckets[key]?.append(dish)
            } else {
                uncategorized.append(dish)
            }
        }

        if !uncategorized.isEmpty {
            let fallbackTitle = "其他"
            let fallbackKey = fallbackTitle.lowercased()
            if buckets[fallbackKey] == nil {
                orderedKeys.append(fallbackKey)
                displayTitles[fallbackKey] = fallbackTitle
                buckets[fallbackKey] = []
            }
            buckets[fallbackKey]?.append(contentsOf: uncategorized)
        }

        return orderedKeys.compactMap { key in
            guard let items = buckets[key], !items.isEmpty else { return nil }
            let title = displayTitles[key] ?? key
            return MenuDishSection(id: key, title: title, dishes: items)
        }
    }

    nonisolated var distinctCategoryTitles: [String] {
        groupedSections.compactMap(\.title)
    }
}

struct CameraTextBlock: Identifiable, Equatable, Sendable {
    let id: String
    let sourceText: String
    var translatedText: String
    /// Normalized box in top-left image/view coordinates `[0, 1]`.
    let normalizedRect: CGRect
    let backgroundRed: Double
    let backgroundGreen: Double
    let backgroundBlue: Double
    let usesLightText: Bool
}

/// Locates the most accurate normalized bounding box for a parsed menu dish by matching
/// its printed `originalName` against pixel-accurate on-device Vision OCR text lines first,
/// falling back to the AI model's `textBox` / `dishImageBox`.
nonisolated enum MenuDishLocator {
    struct OCRMatch: Sendable {
        let box: NormalizedBox
        let blockIndex: Int
        let score: Double
    }

    static func locateOCRMatch(
        for dish: MenuDishItem,
        in ocrBlocks: [CameraTextBlock],
        minScore: Double = 0.45
    ) -> OCRMatch? {
        let query = normalize(dish.originalName)
        guard !query.isEmpty, !ocrBlocks.isEmpty else { return nil }

        let queryTokens = tokens(from: query)
        let queryBigrams = bigrams(from: query)
        let aiCenter: CGPoint? = dish.textBox.map {
            CGPoint(x: $0.x + $0.w / 2, y: $0.y + $0.h / 2)
        }

        var scored: [(index: Int, score: Double, rect: CGRect)] = []
        for (idx, block) in ocrBlocks.enumerated() {
            let candidate = normalize(block.sourceText)
            guard !candidate.isEmpty else { continue }
            var score = similarity(
                query: query,
                queryTokens: queryTokens,
                queryBigrams: queryBigrams,
                candidate: candidate
            )
            if let aiCenter, score >= 0.30 {
                let dist = hypot(block.normalizedRect.midX - aiCenter.x, block.normalizedRect.midY - aiCenter.y)
                if dist < 0.18 {
                    score += (0.18 - dist) * 0.7
                }
            }
            if score >= minScore {
                scored.append((idx, score, block.normalizedRect))
            }
        }

        guard let best = scored.max(by: { $0.score < $1.score }) else {
            return nil
        }

        // Merge an immediately adjacent line in the same column if it also matches part of the dish name
        // (common on two-line wrapped dish titles).
        var mergedRect = best.rect
        let bestBlock = ocrBlocks[best.index]
        for (idx, block) in ocrBlocks.enumerated() where idx != best.index {
            let verticalGap = min(
                abs(block.normalizedRect.minY - bestBlock.normalizedRect.maxY),
                abs(bestBlock.normalizedRect.minY - block.normalizedRect.maxY)
            )
            let horizontalOverlap = min(block.normalizedRect.maxX, bestBlock.normalizedRect.maxX)
                - max(block.normalizedRect.minX, bestBlock.normalizedRect.minX)
            let minWidth = max(0.01, min(block.normalizedRect.width, bestBlock.normalizedRect.width))
            guard verticalGap <= 0.032, horizontalOverlap / minWidth >= 0.35 else { continue }

            let cand = normalize(block.sourceText)
            let pairScore = similarity(
                query: query,
                queryTokens: queryTokens,
                queryBigrams: queryBigrams,
                candidate: cand
            )
            if pairScore >= 0.42 {
                let combinedText = normalize(bestBlock.sourceText + " " + block.sourceText)
                let combinedScore = similarity(
                    query: query,
                    queryTokens: queryTokens,
                    queryBigrams: queryBigrams,
                    candidate: combinedText
                )
                if combinedScore > best.score + 0.03 {
                    mergedRect = mergedRect.union(block.normalizedRect)
                }
            }
        }

        let box = NormalizedBox(
            x: Double(mergedRect.origin.x),
            y: Double(mergedRect.origin.y),
            w: Double(mergedRect.size.width),
            h: Double(mergedRect.size.height)
        )
        guard box.isValid else { return nil }
        return OCRMatch(box: box, blockIndex: best.index, score: best.score)
    }

    static func locateBox(for dish: MenuDishItem, in ocrBlocks: [CameraTextBlock]) -> NormalizedBox? {
        if let match = locateOCRMatch(for: dish, in: ocrBlocks) {
            return match.box
        }
        return dish.textBox ?? dish.dishImageBox
    }

    /// Order-aware locator: falls back to unclaimed OCR blocks in the vertical gap between
    /// adjacent matched dishes in the same column, or smooth column interpolation if OCR missed the line.
    static func locateBox(
        for dish: MenuDishItem,
        at index: Int?,
        in allDishes: [MenuDishItem],
        ocrBlocks: [CameraTextBlock]
    ) -> NormalizedBox? {
        if let direct = locateBox(for: dish, in: ocrBlocks) {
            return direct
        }
        guard let idx = index ?? allDishes.firstIndex(where: { $0.id == dish.id }),
              !allDishes.isEmpty
        else { return nil }

        // Find nearest located previous and next dishes to establish column & vertical bounds.
        var prevMatch: (dishIdx: Int, box: NormalizedBox, blockIdx: Int?)?
        if idx > 0 {
            for j in stride(from: idx - 1, through: max(0, idx - 3), by: -1) {
                if let m = locateOCRMatch(for: allDishes[j], in: ocrBlocks) {
                    prevMatch = (j, m.box, m.blockIndex)
                    break
                } else if let b = allDishes[j].textBox {
                    prevMatch = (j, b, nil)
                    break
                }
            }
        }

        var nextMatch: (dishIdx: Int, box: NormalizedBox, blockIdx: Int?)?
        if idx + 1 < allDishes.count {
            for k in (idx + 1)...min(allDishes.count - 1, idx + 3) {
                if let m = locateOCRMatch(for: allDishes[k], in: ocrBlocks) {
                    nextMatch = (k, m.box, m.blockIndex)
                    break
                } else if let b = allDishes[k].textBox {
                    nextMatch = (k, b, nil)
                    break
                }
            }
        }

        // Case 1: Both neighbors found in the same column -> look for an unclaimed OCR line between them, else interpolate.
        if let prev = prevMatch, let next = nextMatch,
           abs(prev.box.x - next.box.x) < 0.20,
           next.box.y > prev.box.y,
           next.box.y - prev.box.y < 0.28 {
            let minY = prev.box.y + prev.box.h * 0.45
            let maxY = next.box.y + next.box.h * 0.55
            let colMinX = min(prev.box.x, next.box.x) - 0.08
            let colMaxX = max(prev.box.x + prev.box.w, next.box.x + next.box.w) + 0.08

            let gapCandidates = ocrBlocks.enumerated().filter { bIdx, block in
                guard bIdx != prev.blockIdx && bIdx != next.blockIdx else { return false }
                let midY = Double(block.normalizedRect.midY)
                let midX = Double(block.normalizedRect.midX)
                return midY > minY && midY < maxY && midX >= colMinX && midX <= colMaxX
            }

            if !gapCandidates.isEmpty {
                let query = normalize(dish.originalName)
                let queryTokens = tokens(from: query)
                let queryBigrams = bigrams(from: query)
                let transQuery = normalize(dish.translatedName)
                let bestGap = gapCandidates.max { a, b in
                    let scoreA = max(
                        similarity(query: query, queryTokens: queryTokens, queryBigrams: queryBigrams, candidate: normalize(a.element.sourceText)),
                        transQuery.isEmpty ? 0 : similarity(query: transQuery, queryTokens: tokens(from: transQuery), queryBigrams: bigrams(from: transQuery), candidate: normalize(a.element.translatedText))
                    )
                    let scoreB = max(
                        similarity(query: query, queryTokens: queryTokens, queryBigrams: queryBigrams, candidate: normalize(b.element.sourceText)),
                        transQuery.isEmpty ? 0 : similarity(query: transQuery, queryTokens: tokens(from: transQuery), queryBigrams: bigrams(from: transQuery), candidate: normalize(b.element.translatedText))
                    )
                    return scoreA < scoreB
                }
                if let rect = bestGap?.element.normalizedRect {
                    let box = NormalizedBox(
                        x: Double(rect.origin.x),
                        y: Double(rect.origin.y),
                        w: Double(rect.size.width),
                        h: Double(rect.size.height)
                    )
                    if box.isValid { return box }
                }
            }

            // Smooth vertical interpolation between prev and next dishes.
            let t = Double(idx - prev.dishIdx) / Double(max(1, next.dishIdx - prev.dishIdx))
            let interpX = prev.box.x + (next.box.x - prev.box.x) * t
            let interpY = prev.box.y + (next.box.y - prev.box.y) * t
            let interpW = (prev.box.w + next.box.w) * 0.5
            let interpH = (prev.box.h + next.box.h) * 0.5
            let box = NormalizedBox(x: interpX, y: interpY, w: interpW, h: interpH)
            if box.isValid { return box }
        }

        // Case 2: Only immediate previous neighbor matched -> check next OCR line directly beneath in same column.
        if let prev = prevMatch, prev.dishIdx == idx - 1 {
            let below = ocrBlocks.enumerated()
                .filter { bIdx, block in
                    guard bIdx != prev.blockIdx else { return false }
                    let gapY = Double(block.normalizedRect.minY) - (prev.box.y + prev.box.h)
                    let alignedX = abs(Double(block.normalizedRect.minX) - prev.box.x) < 0.10
                    return gapY >= -0.004 && gapY <= 0.045 && alignedX
                }
                .min { $0.element.normalizedRect.minY < $1.element.normalizedRect.minY }
            if let rect = below?.element.normalizedRect {
                let box = NormalizedBox(
                    x: Double(rect.origin.x),
                    y: Double(rect.origin.y),
                    w: Double(rect.size.width),
                    h: Double(rect.size.height)
                )
                if box.isValid { return box }
            }
        }

        return nil
    }

    private static func normalize(_ text: String) -> String {
        // Explicit Latin letter folding for characters that Unicode NFD `.diacriticInsensitive` does not decompose
        // (most notably Vietnamese Đ/đ, plus Nordic/Polish/German letters).
        let preFolded = text
            .replacingOccurrences(of: "Đ", with: "D")
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Ø", with: "O")
            .replacingOccurrences(of: "ø", with: "o")
            .replacingOccurrences(of: "Ł", with: "L")
            .replacingOccurrences(of: "ł", with: "l")
            .replacingOccurrences(of: "ß", with: "ss")
        let folded = preFolded.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let scalars = folded.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || CharacterSet.whitespaces.contains(scalar) {
                return Character(scalar)
            }
            return " "
        }
        return String(scalars)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func tokens(from normalized: String) -> Set<String> {
        Set(normalized.split(separator: " ").map(String.init).filter { !$0.isEmpty })
    }

    private static func bigrams(from normalized: String) -> Set<String> {
        let compact = normalized.replacingOccurrences(of: " ", with: "")
        let chars = Array(compact)
        guard chars.count >= 2 else { return compact.isEmpty ? [] : [compact] }
        var set = Set<String>()
        for i in 0..<(chars.count - 1) {
            set.insert(String(chars[i...i + 1]))
        }
        return set
    }

    private static func levenshteinSimilarity(_ a: String, _ b: String) -> Double {
        let lhs = Array(a)
        let rhs = Array(b)
        let maxLen = max(lhs.count, rhs.count)
        guard maxLen >= 3 else { return 0 }
        // Quick length-difference short circuit (cannot reach >= 0.65 if length differs by > 35%).
        if Double(abs(lhs.count - rhs.count)) / Double(maxLen) > 0.40 { return 0 }

        var prev = Array(0...rhs.count)
        var curr = Array(repeating: 0, count: rhs.count + 1)
        for i in 1...lhs.count {
            curr[0] = i
            for j in 1...rhs.count {
                let cost = lhs[i - 1] == rhs[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        let dist = prev[rhs.count]
        let sim = 1.0 - Double(dist) / Double(maxLen)
        return sim >= 0.65 ? sim : 0
    }

    private static func similarity(
        query: String,
        queryTokens: Set<String>,
        queryBigrams: Set<String>,
        candidate: String
    ) -> Double {
        if query == candidate { return 1.0 }

        let compactQ = query.replacingOccurrences(of: " ", with: "")
        let compactC = candidate.replacingOccurrences(of: " ", with: "")
        if !compactQ.isEmpty && !compactC.isEmpty {
            if compactQ == compactC { return 0.98 }
            if compactC.contains(compactQ) || compactQ.contains(compactC) {
                let ratio = Double(min(compactQ.count, compactC.count)) / Double(max(compactQ.count, compactC.count))
                return 0.72 + 0.24 * ratio
            }
        }

        let candTokens = tokens(from: candidate)
        let tokenScore: Double
        if !queryTokens.isEmpty && !candTokens.isEmpty {
            let intersection = queryTokens.intersection(candTokens).count
            let precision = Double(intersection) / Double(candTokens.count)
            let recall = Double(intersection) / Double(queryTokens.count)
            tokenScore = (precision + recall) > 0 ? (2 * precision * recall / (precision + recall)) : 0
        } else {
            tokenScore = 0
        }

        let candBigrams = bigrams(from: candidate)
        let bigramScore: Double
        if !queryBigrams.isEmpty && !candBigrams.isEmpty {
            let intersection = queryBigrams.intersection(candBigrams).count
            let union = queryBigrams.union(candBigrams).count
            bigramScore = union > 0 ? Double(intersection) / Double(union) : 0
        } else {
            bigramScore = 0
        }

        let editScore = levenshteinSimilarity(compactQ, compactC)
        return max(tokenScore, bigramScore, editScore)
    }
}

struct CurrencyInfo: Identifiable, Hashable, Sendable {
    let code: String
    let symbol: String
    let displayName: String
    let zeroDecimals: Bool

    var id: String { code }

    var menuTitle: String { "\(displayName) (\(code))" }
    var compactTitle: String { "\(code) \(symbol)" }

    func format(_ amount: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        if zeroDecimals || abs(amount.rounded() - amount) < 0.005 {
            formatter.minimumFractionDigits = 0
            formatter.maximumFractionDigits = 0
        } else {
            formatter.minimumFractionDigits = 0
            formatter.maximumFractionDigits = 2
        }
        let number = formatter.string(from: NSNumber(value: amount)) ?? String(format: "%.0f", amount)
        return "\(symbol)\(number)"
    }

    static let supported: [CurrencyInfo] = [
        CurrencyInfo(code: "CNY", symbol: "¥", displayName: "人民币", zeroDecimals: false),
        CurrencyInfo(code: "USD", symbol: "$", displayName: "美元", zeroDecimals: false),
        CurrencyInfo(code: "JPY", symbol: "¥", displayName: "日元", zeroDecimals: true),
        CurrencyInfo(code: "EUR", symbol: "€", displayName: "欧元", zeroDecimals: false),
        CurrencyInfo(code: "KRW", symbol: "₩", displayName: "韩元", zeroDecimals: true),
        CurrencyInfo(code: "GBP", symbol: "£", displayName: "英镑", zeroDecimals: false),
        CurrencyInfo(code: "HKD", symbol: "HK$", displayName: "港币", zeroDecimals: false),
        CurrencyInfo(code: "TWD", symbol: "NT$", displayName: "新台币", zeroDecimals: true),
        CurrencyInfo(code: "THB", symbol: "฿", displayName: "泰铢", zeroDecimals: true),
        CurrencyInfo(code: "VND", symbol: "₫", displayName: "越南盾", zeroDecimals: true),
        CurrencyInfo(code: "SGD", symbol: "S$", displayName: "新加坡元", zeroDecimals: false),
        CurrencyInfo(code: "AUD", symbol: "A$", displayName: "澳元", zeroDecimals: false),
        CurrencyInfo(code: "CAD", symbol: "C$", displayName: "加元", zeroDecimals: false),
        CurrencyInfo(code: "CHF", symbol: "CHF ", displayName: "瑞士法郎", zeroDecimals: false),
    ]

    static func info(for rawCode: String?) -> CurrencyInfo {
        let code = normalizeCode(rawCode) ?? "USD"
        if let found = supported.first(where: { $0.code == code }) {
            return found
        }
        return CurrencyInfo(code: code, symbol: "\(code) ", displayName: code, zeroDecimals: false)
    }

    static func normalizeCode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleaned.isEmpty else { return nil }
        switch cleaned {
        case "RMB", "CNY", "元", "人民币": return "CNY"
        case "JPY", "YEN", "円", "日元": return "JPY"
        case "USD", "$", "US$", "美元": return "USD"
        case "EUR", "€", "欧元": return "EUR"
        case "KRW", "₩", "원", "韩元": return "KRW"
        case "GBP", "£", "英镑": return "GBP"
        case "HKD", "HK$", "港币": return "HKD"
        case "TWD", "NT$", "新台币": return "TWD"
        case "THB", "฿", "泰铢": return "THB"
        case "VND", "₫", "越南盾": return "VND"
        case "SGD", "S$", "新加坡元": return "SGD"
        case "AUD", "A$", "澳元": return "AUD"
        case "CAD", "C$", "加元": return "CAD"
        case "CHF", "瑞士法郎": return "CHF"
        default:
            if cleaned.count == 3, cleaned.allSatisfy(\.isLetter) {
                return cleaned
            }
            return nil
        }
    }
}

struct ExchangeRateSnapshot: Codable, Equatable, Sendable {
    let baseCurrency: String
    /// Rates keyed by uppercase ISO 4217 currency code relative to `baseCurrency` (1 baseCurrency = rate units).
    let rates: [String: Double]
    let sourceName: String
    let updatedAt: Date
    let dateString: String

    func convert(amount: Double, from sourceCode: String, to targetCode: String) -> Double? {
        let src = sourceCode.uppercased()
        let dst = targetCode.uppercased()
        if src == dst { return amount }
        let srcRate: Double? = (src == baseCurrency.uppercased()) ? 1.0 : rates[src]
        let dstRate: Double? = (dst == baseCurrency.uppercased()) ? 1.0 : rates[dst]
        guard let s = srcRate, let d = dstRate, s > 0, d > 0 else { return nil }
        return (amount / s) * d
    }

    var shortUpdateTime: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: updatedAt)
    }

    func attributionText(isOfflineFallback: Bool) -> String {
        if isOfflineFallback {
            return "离线缓存汇率 · \(sourceName)（\(dateString)）"
        }
        return "汇率来自 \(sourceName) · \(shortUpdateTime) 更新"
    }
}
