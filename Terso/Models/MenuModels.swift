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
        guard w >= 0.02, h >= 0.02, w <= 1.0, h <= 1.0 else { return false }
        guard x >= -0.05, y >= -0.05, x < 0.99, y < 0.99 else { return false }
        return true
    }

    var clampedRect: CGRect {
        let cx = min(max(x, 0), 0.98)
        let cy = min(max(y, 0), 0.98)
        let cw = min(max(w, 0.02), 1.0 - cx)
        let ch = min(max(h, 0.02), 1.0 - cy)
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
