import Foundation
import NaturalLanguage
import SwiftUI
import Translation
import UIKit

/// Result of a bounded on-device batch translation run via Apple's `Translation` framework.
struct LocalBatchTranslationResult: Sendable {
    let texts: [String]
    let translatedCount: Int
    let missingLanguagePack: Bool
    let missingSourceLanguage: Locale.Language?

    init(
        texts: [String],
        translatedCount: Int,
        missingLanguagePack: Bool,
        missingSourceLanguage: Locale.Language? = nil
    ) {
        self.texts = texts
        self.translatedCount = translatedCount
        self.missingLanguagePack = missingLanguagePack
        self.missingSourceLanguage = missingSourceLanguage
    }
}

@Observable
@MainActor
private final class LocalTranslationBridgeModel {
    var configuration: TranslationSession.Configuration?
    var downloadConfiguration: TranslationSession.Configuration?
    private var pendingBatchID: UUID?
    private var pendingTexts: [String]?
    private var pendingContinuation: CheckedContinuation<([String]?, Bool), Never>?
    private var timeoutTask: Task<Void, Never>?

    func requestNativeDownload(source: Locale.Language, target: Locale.Language) {
        if downloadConfiguration == nil {
            downloadConfiguration = TranslationSession.Configuration(source: source, target: target)
        } else {
            downloadConfiguration?.source = source
            downloadConfiguration?.target = target
            downloadConfiguration?.invalidate()
        }
    }

    func runBatch(
        texts: [String],
        source: Locale.Language?,
        target: Locale.Language,
        timeoutSeconds: Double
    ) async -> ([String]?, Bool) {
        guard !texts.isEmpty else { return ([], false) }
        cancelPending()

        let batchID = UUID()
        return await withCheckedContinuation { continuation in
            pendingBatchID = batchID
            pendingTexts = texts
            pendingContinuation = continuation

            if configuration == nil {
                configuration = TranslationSession.Configuration(source: source, target: target)
            } else {
                configuration?.source = source
                configuration?.target = target
                configuration?.invalidate()
            }

            timeoutTask?.cancel()
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
                guard !Task.isCancelled, let self, self.pendingBatchID == batchID else { return }
                self.finishPending(batchID: batchID, results: nil, missingPack: true)
            }
        }
    }

    func takePendingBatch() -> (id: UUID, texts: [String])? {
        guard let id = pendingBatchID, let items = pendingTexts else { return nil }
        pendingTexts = nil
        return (id, items)
    }

    func finishPending(batchID: UUID, results: [String]?, missingPack: Bool) {
        guard pendingBatchID == batchID else { return }
        timeoutTask?.cancel()
        timeoutTask = nil
        let cont = pendingContinuation
        pendingContinuation = nil
        pendingBatchID = nil
        pendingTexts = nil
        cont?.resume(returning: (results, missingPack))
    }

    func cancelPending() {
        timeoutTask?.cancel()
        timeoutTask = nil
        if let cont = pendingContinuation {
            pendingContinuation = nil
            pendingBatchID = nil
            pendingTexts = nil
            cont.resume(returning: (nil, false))
        }
    }
}

private struct LocalTranslationHostView: View {
    @Bindable var model: LocalTranslationBridgeModel

    var body: some View {
        ZStack {
            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .translationTask(model.configuration) { session in
                    guard let batch = model.takePendingBatch() else { return }
                    nonisolated(unsafe) let translationSession = session
                    let (translated, missingPack) = await Self.executeBatch(batch.texts, using: translationSession)
                    model.finishPending(batchID: batch.id, results: translated, missingPack: missingPack)
                }

            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .translationTask(model.downloadConfiguration) { session in
                    nonisolated(unsafe) let downloadSession = session
                    try? await downloadSession.prepareTranslation()
                }
        }
    }

    private nonisolated static func executeBatch(
        _ texts: [String],
        using session: TranslationSession
    ) async -> ([String]?, Bool) {
        do {
            let requests = texts.enumerated().map { index, text in
                TranslationSession.Request(sourceText: text, clientIdentifier: "\(index)")
            }
            let responses = try await session.translations(from: requests)
            var output = texts
            for response in responses {
                if let idStr = response.clientIdentifier,
                   let idx = Int(idStr),
                   output.indices.contains(idx) {
                    output[idx] = response.targetText
                }
            }
            return (output, false)
        } catch {
            // Fall back to per-item translation in case one noisy OCR token caused batch failure.
            var output = texts
            var anySuccess = false
            for (index, text) in texts.enumerated() {
                if let single = try? await session.translate(text) {
                    output[index] = single.targetText
                    anySuccess = true
                }
            }
            return anySuccess ? (output, false) : (nil, true)
        }
    }
}

/// Visible-hierarchy on-device Apple Translation bridge that attaches directly to a presented
/// UIViewController (such as full-screen `CameraFrozenViewController` or `CameraTranslateViewController`),
/// guaranteeing `.translationTask` executes even inside full-screen modals, grouping auto-detected
/// languages cleanly, and enforcing a strict timeout so OCR overlays never hang.
@MainActor
final class LocalTranslationBridge {
    private let model = LocalTranslationBridgeModel()
    private var hostController: UIHostingController<LocalTranslationHostView>?

    func attach(to parent: UIViewController) {
        guard hostController == nil else { return }
        let host = UIHostingController(rootView: LocalTranslationHostView(model: model))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.translatesAutoresizingMaskIntoConstraints = false
        parent.addChild(host)
        parent.view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.widthAnchor.constraint(equalToConstant: 1),
            host.view.heightAnchor.constraint(equalToConstant: 1),
            host.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
            host.view.topAnchor.constraint(equalTo: parent.view.topAnchor),
        ])
        host.didMove(toParent: parent)
        hostController = host
    }

    func cancel() {
        model.cancelPending()
    }

    /// Presents Apple's native in-app offline language pack download sheet (`prepareTranslation()`).
    func triggerLanguagePackDownload(source: Locale.Language, target: TranslationLanguage) {
        let targetLocale = target.localeLanguage ?? Locale.Language(identifier: target.code)
        model.requestNativeDownload(source: source, target: targetLocale)
    }

    func translate(
        texts: [String],
        source: TranslationLanguage,
        target: TranslationLanguage,
        timeoutPerGroupSeconds: Double = 4.0,
        debugFixtureEnabled: Bool = false
    ) async -> LocalBatchTranslationResult {
        guard !texts.isEmpty else {
            return LocalBatchTranslationResult(texts: [], translatedCount: 0, missingLanguagePack: false)
        }
        #if DEBUG
        if debugFixtureEnabled {
            let mapped = texts.map { "[\(target.shortName)] \($0)" }
            return LocalBatchTranslationResult(texts: mapped, translatedCount: mapped.count, missingLanguagePack: false)
        }
        #endif

        var output = texts
        var translatedCount = 0
        var anyMissingPack = false
        let targetLocale = target.localeLanguage ?? Locale.Language(identifier: target.code)

        if !source.isAutoDetect {
            // Skip pure numeric/price tokens that don't need translation.
            let translatableIndices = texts.indices.filter { Self.shouldTranslate(texts[$0]) }
            guard !translatableIndices.isEmpty else {
                return LocalBatchTranslationResult(texts: output, translatedCount: 0, missingLanguagePack: false)
            }
            let srcLang = source.localeLanguage ?? Locale.Language(identifier: source.code)
            let status = await LanguageAvailability().status(from: srcLang, to: targetLocale)
            guard status == .installed else {
                return LocalBatchTranslationResult(
                    texts: output,
                    translatedCount: 0,
                    missingLanguagePack: true,
                    missingSourceLanguage: status == .supported ? srcLang : nil
                )
            }
            let batchTexts = translatableIndices.map { Self.normalizeAllCapsForTranslation(texts[$0], language: srcLang) }
            let (results, missing) = await model.runBatch(
                texts: batchTexts,
                source: srcLang,
                target: targetLocale,
                timeoutSeconds: timeoutPerGroupSeconds
            )
            if let results, results.count == translatableIndices.count {
                for (offset, idx) in translatableIndices.enumerated() {
                    let translated = results[offset]
                    if translated.caseInsensitiveCompare(texts[idx]) != .orderedSame,
                       translated.caseInsensitiveCompare(batchTexts[offset]) != .orderedSame {
                        output[idx] = translated
                        translatedCount += 1
                    }
                }
            } else if missing {
                anyMissingPack = true
            }
            return LocalBatchTranslationResult(
                texts: output,
                translatedCount: translatedCount,
                missingLanguagePack: anyMissingPack && translatedCount == 0,
                missingSourceLanguage: (anyMissingPack && translatedCount == 0) ? srcLang : nil
            )
        }

        // Auto-detect mode: detect each line's language with Vietnamese diacritic + lowercased NLLanguageRecognizer
        // so ALL-CAPS menus (e.g. "PHỞ TÁI", "CHÉN GÂN") group cleanly instead of misclassifying as random languages.
        let translatableLines = texts.filter { Self.shouldTranslate($0) }
        let vietnameseLineCount = translatableLines.filter { Self.containsVietnameseDiacritics($0) }.count
        let joinedSample = translatableLines.joined(separator: "\n")
        let fallbackDetected: Locale.Language? = {
            if vietnameseLineCount >= 2, !target.code.lowercased().hasPrefix("vi") {
                return Locale.Language(identifier: "vi")
            }
            return Self.detectLocaleLanguage(for: joinedSample, excluding: target)
        }()

        var groups: [String: (language: Locale.Language, indices: [Int])] = [:]
        for index in texts.indices {
            let line = texts[index]
            guard Self.shouldTranslate(line) else { continue }
            let detected: Locale.Language?
            if Self.containsVietnameseDiacritics(line), !target.code.lowercased().hasPrefix("vi") {
                detected = Locale.Language(identifier: "vi")
            } else if vietnameseLineCount >= 3, line.count <= 18, !Self.isLikelyCommonEnglishWord(line) {
                detected = Locale.Language(identifier: "vi")
            } else {
                detected = Self.detectLocaleLanguage(for: line, excluding: target) ?? fallbackDetected
            }
            guard let detected else { continue }
            let key = detected.minimalIdentifier
            if var existing = groups[key] {
                existing.indices.append(index)
                groups[key] = existing
            } else {
                groups[key] = (detected, [index])
            }
        }

        // Support up to 6 dominant language groups so bilingual/multilingual menus translate completely.
        let orderedGroups = groups.values
            .sorted { $0.indices.count > $1.indices.count }
            .prefix(6)

        let availability = LanguageAvailability()
        var unchangedAfterFirstPass: [Int] = []
        var missingDownloadableLanguage: Locale.Language?

        for group in orderedGroups {
            let status = await availability.status(from: group.language, to: targetLocale)
            // Only invoke Apple Translation for ALREADY INSTALLED offline packs so missing packs
            // skip in 0ms instead of blocking 2-5s waiting for a timeout.
            guard status == .installed else {
                anyMissingPack = true
                if status == .supported && missingDownloadableLanguage == nil {
                    missingDownloadableLanguage = group.language
                }
                unchangedAfterFirstPass.append(contentsOf: group.indices)
                continue
            }
            let batchTexts = group.indices.map { Self.normalizeAllCapsForTranslation(texts[$0], language: group.language) }
            let (results, missing) = await model.runBatch(
                texts: batchTexts,
                source: group.language,
                target: targetLocale,
                timeoutSeconds: timeoutPerGroupSeconds
            )
            if let results, results.count == group.indices.count {
                for (offset, idx) in group.indices.enumerated() {
                    let translated = results[offset]
                    if translated.caseInsensitiveCompare(texts[idx]) != .orderedSame,
                       translated.caseInsensitiveCompare(batchTexts[offset]) != .orderedSame {
                        output[idx] = translated
                        translatedCount += 1
                    } else {
                        unchangedAfterFirstPass.append(idx)
                    }
                }
            } else {
                if missing { anyMissingPack = true }
                unchangedAfterFirstPass.append(contentsOf: group.indices)
            }
        }

        // Second pass: retry any lines returned unchanged ONLY if the page's dominant language pack is installed.
        if let dominantLang = fallbackDetected, !unchangedAfterFirstPass.isEmpty {
            let dominantStatus = await availability.status(from: dominantLang, to: targetLocale)
            if dominantStatus == .installed {
                let uniqueRetry = Array(Set(unchangedAfterFirstPass)).sorted()
                let retryTexts = uniqueRetry.map { Self.normalizeAllCapsForTranslation(texts[$0], language: dominantLang) }
                let (results, _) = await model.runBatch(
                    texts: retryTexts,
                    source: dominantLang,
                    target: targetLocale,
                    timeoutSeconds: min(timeoutPerGroupSeconds, 2.5)
                )
                if let results, results.count == uniqueRetry.count {
                    for (offset, idx) in uniqueRetry.enumerated() {
                        let translated = results[offset]
                        if translated.caseInsensitiveCompare(texts[idx]) != .orderedSame,
                           translated.caseInsensitiveCompare(retryTexts[offset]) != .orderedSame {
                            output[idx] = translated
                            translatedCount += 1
                        }
                    }
                }
            } else if dominantStatus == .supported && missingDownloadableLanguage == nil {
                missingDownloadableLanguage = dominantLang
                anyMissingPack = true
            }
        }

        return LocalBatchTranslationResult(
            texts: output,
            translatedCount: translatedCount,
            missingLanguagePack: anyMissingPack,
            missingSourceLanguage: missingDownloadableLanguage
        )
    }

    /// Converts ALL-CAPS Latin/Vietnamese lines (e.g. "PHỞ TÁI", "MÓN CHÍNH") to localized lowercase
    /// before translation so Apple's Translation engine does not treat them as acronyms/proper nouns.
    nonisolated static func normalizeAllCapsForTranslation(_ text: String, language: Locale.Language?) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        var upperCount = 0
        var lowerCount = 0
        for scalar in trimmed.unicodeScalars where CharacterSet.letters.contains(scalar) {
            if CharacterSet.uppercaseLetters.contains(scalar) {
                upperCount += 1
            } else if CharacterSet.lowercaseLetters.contains(scalar) {
                lowerCount += 1
            }
        }
        guard upperCount >= 3 && lowerCount == 0 else { return trimmed }
        let locale = language.map { Locale(identifier: $0.minimalIdentifier) } ?? Locale(identifier: "en_US")
        return trimmed.lowercased(with: locale)
    }

    nonisolated static func shouldTranslate(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }

        // Skip pure prices & currency codes (e.g. "40.000VND", "50.000 - 60.000 VND", "50K", "$12.50", "¥1,280")
        // so numbers stay crisp in place instead of expanding into "40,000 越南盾" and overlapping columns.
        let strippedPrice = trimmed.replacingOccurrences(
            of: #"(?i)\b(vnd|usd|jpy|krw|thb|eur|cny|rmb|hkd|twd|sgd|aud|cad|gbp|chf|php|myr|idr|nt|k|đ|d)\b"#,
            with: "",
            options: .regularExpression
        )
        let strippedMergedCurrency = strippedPrice.replacingOccurrences(
            of: #"(?i)[0-9.,\s\-–~+/:]+(vnd|usd|jpy|krw|thb|eur|cny|rmb|hkd|twd|sgd|aud|cad|gbp|chf|k|đ)"#,
            with: "",
            options: .regularExpression
        )
        let letters = strippedMergedCurrency.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        return letters.count >= 2
    }

    private static let vietnameseExclusiveChars = CharacterSet(
        charactersIn: "đĐăĂơƠưƯấầẩẫậẤẦẨẪẬắằẳẵặẮẰẲẴẶếềểễệẾỀỂỄỆốồổỗộỐỒỔỖỘớờởỡợỚỜỞỠỢứừửữựỨỪỬỮỰảạẢẠẻẽẹẺẼẸỉĩịỈĨỊỏọỎỌủũụỦŨỤỷỹỵỶỸỴ"
    )

    private static func containsVietnameseDiacritics(_ text: String) -> Bool {
        text.unicodeScalars.contains { vietnameseExclusiveChars.contains($0) }
    }

    private static func isLikelyCommonEnglishWord(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let common: Set<String> = ["menu", "since", "open", "close", "hot", "cold", "ice", "tea", "coffee", "soup", "rice", "noodle", "beef", "chicken", "pork", "drinks", "food"]
        return common.contains(lower)
    }

    private static func detectLocaleLanguage(for text: String, excluding target: TranslationLanguage) -> Locale.Language? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let targetPrefix = target.code.split(separator: "-").first.map(String.init)?.lowercased()
        if containsVietnameseDiacritics(trimmed) {
            return targetPrefix == "vi" ? nil : Locale.Language(identifier: "vi")
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed.lowercased())
        guard let dominant = recognizer.dominantLanguage, dominant != .undetermined else {
            return nil
        }
        let detectedCode = dominant.rawValue
        let detectedPrefix = detectedCode.split(separator: "-").first.map(String.init)?.lowercased()
        if let targetPrefix, let detectedPrefix, targetPrefix == detectedPrefix {
            // Already in target language (e.g. Simplified Chinese watermark/header).
            return nil
        }
        return Locale.Language(identifier: detectedCode)
    }
}
