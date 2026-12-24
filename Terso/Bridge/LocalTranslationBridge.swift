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
    let dominantDetectedLanguage: Locale.Language?

    init(
        texts: [String],
        translatedCount: Int,
        missingLanguagePack: Bool,
        missingSourceLanguage: Locale.Language? = nil,
        dominantDetectedLanguage: Locale.Language? = nil
    ) {
        self.texts = texts
        self.translatedCount = translatedCount
        self.missingLanguagePack = missingLanguagePack
        self.missingSourceLanguage = missingSourceLanguage
        self.dominantDetectedLanguage = dominantDetectedLanguage
    }
}

/// Thread-safe global cross-screen phrase memory cache (bounded LRU + debounced JSON persistence in Caches)
/// so repeated menu items, signs, and live-camera words translate in 0ms without IPC.
nonisolated final class LocalTranslationMemoryCache: @unchecked Sendable {
    static let shared = LocalTranslationMemoryCache(
        maxEntries: 2000,
        persistenceURL: defaultPersistenceURL()
    )

    private struct CacheRecord: Codable {
        let value: String
        var accessTick: UInt64
    }

    private struct PersistedStore: Codable {
        let tick: UInt64
        let entries: [String: CacheRecord]
    }

    private let maxEntries: Int
    private let persistenceURL: URL?
    private let lock = NSLock()
    private var entries: [String: CacheRecord] = [:]
    private var tick: UInt64 = 0
    private var saveWorkItem: DispatchWorkItem?
    private let ioQueue = DispatchQueue(label: "terso.localTranslationMemory.io", qos: .utility)

    init(maxEntries: Int = 2000, persistenceURL: URL? = nil) {
        self.maxEntries = max(1, maxEntries)
        self.persistenceURL = persistenceURL
        if let url = persistenceURL {
            loadSynchronously(from: url)
        }
    }

    private static func defaultPersistenceURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("terso-translation-memory-v1.json")
    }

    private static func makeKey(
        sourceText: String,
        source: TranslationLanguage,
        target: TranslationLanguage
    ) -> String? {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 240 else { return nil }
        let normalized = trimmed
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .lowercased()
        let srcKey = source.isAutoDetect ? "auto" : source.code.lowercased()
        let dstKey = target.code.lowercased()
        return "\(srcKey)|\(dstKey)|\(normalized)"
    }

    func lookup(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage
    ) -> String? {
        guard let key = Self.makeKey(sourceText: text, source: source, target: target) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if var record = entries[key] {
            tick &+= 1
            record.accessTick = tick
            entries[key] = record
            return record.value
        }
        // When an explicit source language misses, do NOT cross-pollute from another explicit language,
        // but allow an auto-detect lookup to check only `auto` (strict source-mode isolation).
        return nil
    }

    func store(
        sourceText: String,
        translatedText: String,
        source: TranslationLanguage,
        target: TranslationLanguage
    ) {
        let trimmedTarget = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty,
              trimmedTarget.caseInsensitiveCompare(sourceText.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame,
              let key = Self.makeKey(sourceText: sourceText, source: source, target: target)
        else { return }

        lock.lock()
        tick &+= 1
        entries[key] = CacheRecord(value: trimmedTarget, accessTick: tick)
        evictIfNeededLocked()
        lock.unlock()
        schedulePersist()
    }

    func storeBatch(
        _ pairs: [(sourceText: String, translatedText: String)],
        source: TranslationLanguage,
        target: TranslationLanguage
    ) {
        guard !pairs.isEmpty else { return }
        var didModify = false
        lock.lock()
        for (src, dst) in pairs {
            let trimmedDst = dst.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedDst.isEmpty,
                  trimmedDst.caseInsensitiveCompare(src.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame,
                  let key = Self.makeKey(sourceText: src, source: source, target: target)
            else { continue }
            tick &+= 1
            entries[key] = CacheRecord(value: trimmedDst, accessTick: tick)
            didModify = true
        }
        if didModify {
            evictIfNeededLocked()
        }
        lock.unlock()
        if didModify {
            schedulePersist()
        }
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        tick = 0
        lock.unlock()
        if let url = persistenceURL {
            ioQueue.async {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    /// Synchronously flushes current entries to disk (primarily for unit tests).
    func flushToDiskSync() {
        guard let url = persistenceURL else { return }
        let snapshot = makeSnapshot()
        write(snapshot: snapshot, to: url)
    }

    private func evictIfNeededLocked() {
        guard entries.count > maxEntries else { return }
        let overflow = entries.count - maxEntries
        let victims = entries.sorted { $0.value.accessTick < $1.value.accessTick }.prefix(overflow)
        for victim in victims {
            entries.removeValue(forKey: victim.key)
        }
    }

    private func makeSnapshot() -> PersistedStore {
        lock.lock()
        defer { lock.unlock() }
        return PersistedStore(tick: tick, entries: entries)
    }

    private func schedulePersist() {
        guard let url = persistenceURL else { return }
        lock.lock()
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let snapshot = self.makeSnapshot()
            self.write(snapshot: snapshot, to: url)
        }
        saveWorkItem = item
        lock.unlock()
        ioQueue.asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    private func write(snapshot: PersistedStore, to url: URL) {
        do {
            let data = try JSONEncoder().encode(snapshot)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic])
        } catch {
            // Non-critical cache write failure
        }
    }

    private func loadSynchronously(from url: URL) {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PersistedStore.self, from: data)
        else { return }
        lock.lock()
        entries = decoded.entries
        tick = decoded.tick
        evictIfNeededLocked()
        lock.unlock()
    }
}

enum LanguagePackDownloadOutcome: Sendable {
    case installed
    case unsupported
    case failedOrDismissed(String?)
}

/// Transient interactive SwiftUI view attached ONLY while triggering Apple's native
/// `session.prepareTranslation()` download sheet, then immediately torn down.
private struct DownloadPackTriggerView: View {
    let source: Locale.Language
    let target: Locale.Language
    let onFinish: @MainActor (LanguagePackDownloadOutcome) -> Void

    @State private var configuration: TranslationSession.Configuration?
    @State private var didComplete = false

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                if configuration == nil {
                    configuration = TranslationSession.Configuration(source: source, target: target)
                }
            }
            .translationTask(configuration) { session in
                nonisolated(unsafe) let downloadSession = session
                do {
                    try await downloadSession.prepareTranslation()
                    let postStatus = await LanguageAvailability().status(from: source, to: target)
                    await MainActor.run {
                        guard !didComplete else { return }
                        didComplete = true
                        onFinish(postStatus == .installed ? .installed : .failedOrDismissed(nil))
                    }
                } catch {
                    let postStatus = await LanguageAvailability().status(from: source, to: target)
                    let desc = error.localizedDescription
                    await MainActor.run {
                        guard !didComplete else { return }
                        didComplete = true
                        if postStatus == .installed {
                            onFinish(.installed)
                        } else if postStatus == .unsupported {
                            onFinish(.unsupported)
                        } else {
                            onFinish(.failedOrDismissed(desc))
                        }
                    }
                }
            }
    }
}

/// Thread-safe cache for `LanguageAvailability` status queries and installed `TranslationSession` instances,
/// eliminating redundant per-frame availability IPC and session cold-start overhead in live camera & home drafts.
nonisolated final class LocalTranslationRuntimeCache: @unchecked Sendable {
    static let shared = LocalTranslationRuntimeCache()

    private let lock = NSLock()
    private var availabilityCache: [String: LanguageAvailability.Status] = [:]
    private var sessionCache: [String: TranslationSession] = [:]
    private var warmedSessionKeys: Set<String> = []

    private init() {}

    private func pairKey(source: Locale.Language, target: Locale.Language) -> String {
        "\(source.minimalIdentifier.lowercased())->\(target.minimalIdentifier.lowercased())"
    }

    private func readCachedStatus(forKey key: String) -> LanguageAvailability.Status? {
        lock.lock()
        defer { lock.unlock() }
        return availabilityCache[key]
    }

    private func writeCachedStatus(_ status: LanguageAvailability.Status, forKey key: String) {
        lock.lock()
        availabilityCache[key] = status
        lock.unlock()
    }

    func status(from source: Locale.Language, to target: Locale.Language) async -> LanguageAvailability.Status {
        let key = pairKey(source: source, target: target)
        if let cached = readCachedStatus(forKey: key) {
            return cached
        }
        let fresh = await LanguageAvailability().status(from: source, to: target)
        writeCachedStatus(fresh, forKey: key)
        return fresh
    }

    func invalidate(from source: Locale.Language, to target: Locale.Language) {
        let key = pairKey(source: source, target: target)
        lock.lock()
        availabilityCache.removeValue(forKey: key)
        sessionCache.removeValue(forKey: key)
        warmedSessionKeys.remove(key)
        lock.unlock()
    }

    func installedSession(source: Locale.Language, target: Locale.Language) -> TranslationSession {
        let key = pairKey(source: source, target: target)
        lock.lock()
        if let existing = sessionCache[key] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let created = TranslationSession(installedSource: source, target: target)
        lock.lock()
        if let race = sessionCache[key] {
            lock.unlock()
            return race
        }
        sessionCache[key] = created
        lock.unlock()
        return created
    }

    private func claimWarmup(forKey key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if warmedSessionKeys.contains(key) { return false }
        warmedSessionKeys.insert(key)
        return true
    }

    /// Truly pre-warms availability status AND loads Neural Engine translation weights into `translationd`
    /// via a single 1-character `session.translate("a")` call (bounded to at most 2 concurrent pairs).
    func warmupCommonLanguages(target: TranslationLanguage) async {
        let targetLocale = target.localeLanguage ?? Locale.Language(identifier: target.code)
        let targetPrefix = target.code.split(separator: "-").first.map(String.init)?.lowercased()
        let candidates = ["en-US", "ja-JP", "ko-KR", "vi-VN", "fr-FR", "de-DE", "es-ES", "th-TH"]
            .filter { code in
                let prefix = code.split(separator: "-").first.map(String.init)?.lowercased()
                return prefix != targetPrefix
            }
            .map { Locale.Language(identifier: $0) }

        // 1. Query availability in parallel (fast IPC).
        let installedSources: [Locale.Language] = await withTaskGroup(of: Locale.Language?.self) { group in
            for src in candidates {
                group.addTask {
                    let st = await self.status(from: src, to: targetLocale)
                    return st == .installed ? src : nil
                }
            }
            var found: [Locale.Language] = []
            for await item in group {
                if let item { found.append(item) }
            }
            return found
        }

        // 2. Truly warm NMT weights for installed packs (concurrency capped at 2).
        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            var activeCount = 0

            while nextIndex < installedSources.count && activeCount < 2 {
                let src = installedSources[nextIndex]
                nextIndex += 1
                let key = pairKey(source: src, target: targetLocale)
                guard claimWarmup(forKey: key) else { continue }
                activeCount += 1
                group.addTask {
                    let session = self.installedSession(source: src, target: targetLocale)
                    _ = try? await session.translate("a")
                }
            }

            for await _ in group {
                activeCount = max(0, activeCount - 1)
                while nextIndex < installedSources.count && activeCount < 2 {
                    let src = installedSources[nextIndex]
                    nextIndex += 1
                    let key = pairKey(source: src, target: targetLocale)
                    guard claimWarmup(forKey: key) else { continue }
                    activeCount += 1
                    group.addTask {
                        let session = self.installedSession(source: src, target: targetLocale)
                        _ = try? await session.translate("a")
                    }
                }
            }
        }
    }
}

/// High-speed on-device Apple Translation engine:
/// - Installed offline packs execute directly via cached zero-UI `TranslationSession(installedSource:target:)`
///   with parallel `withTaskGroup` across detected scripts (< 100ms latency, zero SwiftUI overhead).
/// - Missing packs skip in 0ms and expose a dedicated interactive download sheet trigger (`prepareTranslation()`).
@MainActor
final class LocalTranslationBridge {
    @MainActor
    private final class StreamOverlayAccumulator {
        var currentOutput: [String]
        var lastEmitTime: CFAbsoluteTime = 0
        init(_ initial: [String]) { self.currentOutput = initial }
    }

    private weak var hostParent: UIViewController?
    private var activeDownloadHost: UIHostingController<DownloadPackTriggerView>?

    func attach(to parent: UIViewController) {
        hostParent = parent
    }

    func cancel() {
        tearDownDownloadHost()
    }

    private func tearDownDownloadHost() {
        if let dl = activeDownloadHost {
            dl.willMove(toParent: nil)
            dl.view.removeFromSuperview()
            dl.removeFromParent()
            activeDownloadHost = nil
        }
    }

    /// Presents Apple's native in-app offline language pack download sheet (`prepareTranslation()`)
    /// from an interactive view on the topmost VC and reports real success/unsupported/failure outcomes.
    func triggerLanguagePackDownload(
        source: Locale.Language,
        target: TranslationLanguage,
        from presenter: UIViewController? = nil,
        completion: @escaping (LanguagePackDownloadOutcome) -> Void
    ) {
        let canonicalSource = Self.canonicalLocaleLanguage(source)
        let targetLocale = target.localeLanguage ?? Locale.Language(identifier: target.code)
        let targetParent = presenter ?? hostParent

        Task { @MainActor [weak self, weak targetParent] in
            guard let self else { return }
            LocalTranslationRuntimeCache.shared.invalidate(from: canonicalSource, to: targetLocale)
            let status = await LocalTranslationRuntimeCache.shared.status(from: canonicalSource, to: targetLocale)
            switch status {
            case .installed:
                completion(.installed)
            case .unsupported:
                completion(.unsupported)
            case .supported:
                guard let parent = targetParent else {
                    completion(.failedOrDismissed(nil))
                    return
                }
                self.tearDownDownloadHost()
                let triggerView = DownloadPackTriggerView(
                    source: canonicalSource,
                    target: targetLocale
                ) { [weak self] outcome in
                    LocalTranslationRuntimeCache.shared.invalidate(from: canonicalSource, to: targetLocale)
                    self?.tearDownDownloadHost()
                    completion(outcome)
                }
                let host = UIHostingController(rootView: triggerView)
                host.view.backgroundColor = .clear
                host.view.translatesAutoresizingMaskIntoConstraints = false
                parent.addChild(host)
                parent.view.addSubview(host.view)
                NSLayoutConstraint.activate([
                    host.view.topAnchor.constraint(equalTo: parent.view.topAnchor),
                    host.view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor),
                    host.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
                    host.view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor),
                ])
                host.didMove(toParent: parent)
                self.activeDownloadHost = host
            @unknown default:
                completion(.failedOrDismissed(nil))
            }
        }
    }

    /// Human-friendly Chinese label for a detected `Locale.Language` (e.g. "越南语", "日语").
    nonisolated static func localizedLanguageName(for language: Locale.Language) -> String {
        let raw = language.minimalIdentifier.lowercased()
        let prefix = raw.split(separator: "-").first.map(String.init) ?? raw
        switch prefix {
        case "vi": return "越南语"
        case "en": return "英语"
        case "ja": return "日语"
        case "ko": return "韩语"
        case "zh": return "中文"
        case "fr": return "法语"
        case "de": return "德语"
        case "es": return "西班牙语"
        case "it": return "意大利语"
        case "pt": return "葡萄牙语"
        case "ru": return "俄语"
        case "th": return "泰语"
        case "id": return "印尼语"
        case "ar": return "阿拉伯语"
        case "tr": return "土耳其语"
        case "hi": return "印地语"
        case "nl": return "荷兰语"
        case "pl": return "波兰语"
        case "uk": return "乌克兰语"
        case "el": return "希腊语"
        default:
            return Locale(identifier: "zh-Hans").localizedString(forLanguageCode: prefix) ?? "外语"
        }
    }

    nonisolated static func canonicalLocaleLanguage(_ language: Locale.Language) -> Locale.Language {
        let raw = language.minimalIdentifier.lowercased()
        let prefix = raw.split(separator: "-").first.map(String.init) ?? raw
        switch prefix {
        case "vi": return Locale.Language(identifier: "vi-VN")
        case "en": return Locale.Language(identifier: "en-US")
        case "ja": return Locale.Language(identifier: "ja-JP")
        case "ko": return Locale.Language(identifier: "ko-KR")
        case "fr": return Locale.Language(identifier: "fr-FR")
        case "de": return Locale.Language(identifier: "de-DE")
        case "es": return Locale.Language(identifier: "es-ES")
        case "it": return Locale.Language(identifier: "it-IT")
        case "pt": return Locale.Language(identifier: "pt-BR")
        case "ru": return Locale.Language(identifier: "ru-RU")
        case "th": return Locale.Language(identifier: "th-TH")
        case "id": return Locale.Language(identifier: "id-ID")
        case "ar": return Locale.Language(identifier: "ar-SA")
        case "tr": return Locale.Language(identifier: "tr-TR")
        case "hi": return Locale.Language(identifier: "hi-IN")
        case "nl": return Locale.Language(identifier: "nl-NL")
        case "pl": return Locale.Language(identifier: "pl-PL")
        case "uk": return Locale.Language(identifier: "uk-UA")
        default: return language
        }
    }

    func translate(
        texts: [String],
        source: TranslationLanguage,
        target: TranslationLanguage,
        timeoutPerGroupSeconds: Double = 3.0,
        debugFixtureEnabled: Bool = false,
        onPartialUpdate: (@MainActor ([String]) -> Void)? = nil
    ) async -> LocalBatchTranslationResult {
        guard !texts.isEmpty else {
            return LocalBatchTranslationResult(texts: [], translatedCount: 0, missingLanguagePack: false)
        }
        #if DEBUG
        if debugFixtureEnabled {
            let mapped = texts.map { "[\(target.shortName)] \($0)" }
            onPartialUpdate?(mapped)
            return LocalBatchTranslationResult(texts: mapped, translatedCount: mapped.count, missingLanguagePack: false)
        }
        #endif

        var output = texts
        var translatedCount = 0
        var anyMissingPack = false
        let targetLocale = target.localeLanguage ?? Locale.Language(identifier: target.code)
        let cache = LocalTranslationRuntimeCache.shared

        if !source.isAutoDetect {
            let translatableIndices = texts.indices.filter { Self.shouldTranslate(texts[$0]) }
            guard !translatableIndices.isEmpty else {
                return LocalBatchTranslationResult(texts: output, translatedCount: 0, missingLanguagePack: false)
            }
            let srcLang = Self.canonicalLocaleLanguage(source.localeLanguage ?? Locale.Language(identifier: source.code))
            let status = await cache.status(from: srcLang, to: targetLocale)
            guard status == .installed else {
                return LocalBatchTranslationResult(
                    texts: output,
                    translatedCount: 0,
                    missingLanguagePack: true,
                    missingSourceLanguage: status == .supported ? srcLang : nil
                )
            }

            let deduped = await Task.detached(priority: .userInitiated) {
                Self.deduplicateIndices(translatableIndices, texts: texts, language: srcLang)
            }.value
            let textsSnapshot = texts
            let incrementalCallback: (@Sendable ([(Int, String)]) -> Void)?
            if let onPartialUpdate {
                let accumulator = StreamOverlayAccumulator(output)
                incrementalCallback = { pairs in
                    Task { @MainActor in
                        var didChange = false
                        for (slot, translated) in pairs where deduped.slotToIndices.indices.contains(slot) {
                            for origIdx in deduped.slotToIndices[slot] where accumulator.currentOutput.indices.contains(origIdx) {
                                if translated.caseInsensitiveCompare(textsSnapshot[origIdx]) != ComparisonResult.orderedSame,
                                   translated.caseInsensitiveCompare(deduped.uniqueInputs[slot]) != ComparisonResult.orderedSame,
                                   accumulator.currentOutput[origIdx] != translated {
                                    accumulator.currentOutput[origIdx] = translated
                                    didChange = true
                                }
                            }
                        }
                        if didChange {
                            let now = CFAbsoluteTimeGetCurrent()
                            if now - accumulator.lastEmitTime >= 0.025 {
                                accumulator.lastEmitTime = now
                                onPartialUpdate(accumulator.currentOutput)
                            }
                        }
                    }
                }
            } else {
                incrementalCallback = nil
            }

            let streamed = await Self.translateInstalledBatchStreaming(
                deduped.uniqueInputs,
                source: srcLang,
                target: targetLocale,
                onIncrementalPairs: incrementalCallback
            )
            var memoryPairs: [(String, String)] = []
            if let streamed {
                for (slot, translated) in streamed where deduped.slotToIndices.indices.contains(slot) {
                    for origIdx in deduped.slotToIndices[slot] where output.indices.contains(origIdx) {
                        if translated.caseInsensitiveCompare(texts[origIdx]) != ComparisonResult.orderedSame,
                           translated.caseInsensitiveCompare(deduped.uniqueInputs[slot]) != ComparisonResult.orderedSame {
                            output[origIdx] = translated
                            translatedCount += 1
                            memoryPairs.append((texts[origIdx], translated))
                        }
                    }
                }
            }
            LocalTranslationMemoryCache.shared.storeBatch(memoryPairs, source: source, target: target)
            return LocalBatchTranslationResult(
                texts: output,
                translatedCount: translatedCount,
                missingLanguagePack: false,
                missingSourceLanguage: nil,
                dominantDetectedLanguage: srcLang
            )
        }

        // Auto-detect mode: run whole-page language grouping OFF the main actor so UI never stalls.
        let grouped = await Task.detached(priority: .userInitiated) {
            Self.groupAutoDetectedIndices(texts: texts, target: target)
        }.value
        let orderedGroups = grouped.groups
        guard !orderedGroups.isEmpty else {
            return LocalBatchTranslationResult(
                texts: output,
                translatedCount: 0,
                missingLanguagePack: false,
                missingSourceLanguage: nil,
                dominantDetectedLanguage: grouped.dominantLanguage
            )
        }

        // Query availability status for all detected groups in parallel.
        let groupStatuses: [(group: (language: Locale.Language, indices: [Int]), status: LanguageAvailability.Status)] = await withTaskGroup(
            of: (Int, LanguageAvailability.Status).self
        ) { taskGroup in
            for (offset, grp) in orderedGroups.enumerated() {
                let lang = grp.language
                taskGroup.addTask {
                    let st = await cache.status(from: lang, to: targetLocale)
                    return (offset, st)
                }
            }
            var map: [Int: LanguageAvailability.Status] = [:]
            for await (offset, st) in taskGroup {
                map[offset] = st
            }
            return orderedGroups.enumerated().map { offset, grp in
                (grp, map[offset] ?? .unsupported)
            }
        }

        var installedGroups: [(language: Locale.Language, indices: [Int])] = []
        var missingDownloadableLanguage: Locale.Language?

        for entry in groupStatuses {
            if entry.status == .installed {
                installedGroups.append(entry.group)
            } else {
                anyMissingPack = true
                if entry.status == .supported && missingDownloadableLanguage == nil {
                    missingDownloadableLanguage = entry.group.language
                }
            }
        }

        // Stream all installed language groups in parallel via `session.translate(batch:)` with deduplication.
        if !installedGroups.isEmpty {
            let textsSnapshot = texts
            let installedGroupsSnapshot = installedGroups
            let accumulator = StreamOverlayAccumulator(output)
            let dedupedGroups = await Task.detached(priority: .userInitiated) {
                installedGroupsSnapshot.map { grp in
                    (grp.language, Self.deduplicateIndices(grp.indices, texts: textsSnapshot, language: grp.language))
                }
            }.value

            let groupResults = await withTaskGroup(
                of: [(Int, String)].self,
                returning: [(Int, String)].self
            ) { taskGroup in
                for (lang, deduped) in dedupedGroups {
                    let groupCallback: (@Sendable ([(Int, String)]) -> Void)?
                    if let onPartialUpdate {
                        groupCallback = { pairs in
                            Task { @MainActor in
                                var didChange = false
                                for (slot, out) in pairs where deduped.slotToIndices.indices.contains(slot) {
                                    for origIdx in deduped.slotToIndices[slot] where accumulator.currentOutput.indices.contains(origIdx) {
                                        if out.caseInsensitiveCompare(textsSnapshot[origIdx]) != ComparisonResult.orderedSame,
                                           out.caseInsensitiveCompare(deduped.uniqueInputs[slot]) != ComparisonResult.orderedSame,
                                           accumulator.currentOutput[origIdx] != out {
                                            accumulator.currentOutput[origIdx] = out
                                            didChange = true
                                        }
                                    }
                                }
                                if didChange {
                                    let now = CFAbsoluteTimeGetCurrent()
                                    if now - accumulator.lastEmitTime >= 0.025 {
                                        accumulator.lastEmitTime = now
                                        onPartialUpdate(accumulator.currentOutput)
                                    }
                                }
                            }
                        }
                    } else {
                        groupCallback = nil
                    }
                    taskGroup.addTask {
                        let translatedMap = await Self.translateInstalledBatchStreaming(
                            deduped.uniqueInputs,
                            source: lang,
                            target: targetLocale,
                            onIncrementalPairs: groupCallback
                        )
                        guard let translatedMap else { return [] }
                        var pairs: [(Int, String)] = []
                        for (slot, out) in translatedMap where deduped.slotToIndices.indices.contains(slot) {
                            for origIdx in deduped.slotToIndices[slot] {
                                if out.caseInsensitiveCompare(textsSnapshot[origIdx]) != .orderedSame,
                                   out.caseInsensitiveCompare(deduped.uniqueInputs[slot]) != .orderedSame {
                                    pairs.append((origIdx, out))
                                }
                            }
                        }
                        return pairs
                    }
                }
                var all: [(Int, String)] = []
                for await batch in taskGroup {
                    all.append(contentsOf: batch)
                }
                return all
            }

            var memoryPairs: [(String, String)] = []
            for (idx, translatedText) in groupResults where output.indices.contains(idx) {
                output[idx] = translatedText
                translatedCount += 1
                memoryPairs.append((texts[idx], translatedText))
            }
            LocalTranslationMemoryCache.shared.storeBatch(memoryPairs, source: source, target: target)
        }

        if let dominantLang = grouped.dominantLanguage.map(Self.canonicalLocaleLanguage),
           missingDownloadableLanguage == nil,
           anyMissingPack {
            let dominantStatus = await cache.status(from: dominantLang, to: targetLocale)
            if dominantStatus == .supported {
                missingDownloadableLanguage = dominantLang
            }
        }

        return LocalBatchTranslationResult(
            texts: output,
            translatedCount: translatedCount,
            missingLanguagePack: anyMissingPack,
            missingSourceLanguage: missingDownloadableLanguage,
            dominantDetectedLanguage: grouped.dominantLanguage.map(Self.canonicalLocaleLanguage)
        )
    }

    /// Deduplicates normalized lines so identical strings translate once and fan out to every occurrence.
    private nonisolated static func deduplicateIndices(
        _ indices: [Int],
        texts: [String],
        language: Locale.Language
    ) -> (uniqueInputs: [String], slotToIndices: [[Int]]) {
        var uniqueInputs: [String] = []
        var slotToIndices: [[Int]] = []
        var keyToSlot: [String: Int] = [:]
        for idx in indices {
            let normalized = normalizeAllCapsForTranslation(texts[idx], language: language)
            let key = normalized.lowercased()
            if let slot = keyToSlot[key] {
                slotToIndices[slot].append(idx)
            } else {
                keyToSlot[key] = uniqueInputs.count
                uniqueInputs.append(normalized)
                slotToIndices.append([idx])
            }
        }
        return (uniqueInputs, slotToIndices)
    }

    /// Groups translatable lines while collapsing Latin-script short-word misclassifications
    /// into ONE dominant Latin language (eliminating multi-model cold loading on menus).
    nonisolated static func groupAutoDetectedIndices(
        texts: [String],
        target: TranslationLanguage
    ) -> (groups: [(language: Locale.Language, indices: [Int])], dominantLanguage: Locale.Language?) {
        let targetPrefix = target.code.split(separator: "-").first.map(String.init)?.lowercased()
        var nonLatinGroups: [String: (language: Locale.Language, indices: [Int])] = [:]
        var latinIndices: [Int] = []
        var vietnameseIndicesCount = 0

        for index in texts.indices {
            let line = texts[index]
            guard shouldTranslate(line) else { continue }
            if let scriptLang = detectNonLatinScriptLanguage(for: line, excludingTargetPrefix: targetPrefix) {
                let canonical = canonicalLocaleLanguage(scriptLang)
                let key = canonical.minimalIdentifier
                if var existing = nonLatinGroups[key] {
                    existing.indices.append(index)
                    nonLatinGroups[key] = existing
                } else {
                    nonLatinGroups[key] = (canonical, [index])
                }
            } else {
                if containsVietnameseDiacritics(line), targetPrefix != "vi" {
                    vietnameseIndicesCount += 1
                }
                latinIndices.append(index)
            }
        }

        var finalGroups: [(language: Locale.Language, indices: [Int])] = Array(nonLatinGroups.values)
        var dominantLatin: Locale.Language?

        if !latinIndices.isEmpty {
            if vietnameseIndicesCount >= 2, targetPrefix != "vi" {
                let vi = Locale.Language(identifier: "vi-VN")
                dominantLatin = vi
                finalGroups.append((vi, latinIndices))
            } else {
                // Single whole-page NLLanguageRecognizer pass over up to 12 representative Latin lines (< 0.5ms).
                // When top non-target hypothesis confidence >= 0.75, collapse all Latin lines immediately without
                // instantiating 60 separate recognizers.
                let sampleJoined = latinIndices.prefix(12)
                    .map { texts[$0].lowercased() }
                    .joined(separator: "\n")
                let reusableRecognizer = NLLanguageRecognizer()
                reusableRecognizer.processString(sampleJoined)
                let hypotheses = reusableRecognizer.languageHypotheses(withMaximum: 2)
                let bestWholeDoc = hypotheses
                    .sorted { $0.value > $1.value }
                    .first { entry in
                        entry.key != .undetermined
                            && entry.key.rawValue.split(separator: "-").first.map(String.init)?.lowercased() != targetPrefix
                    }

                if let bestWholeDoc, bestWholeDoc.value >= 0.75 {
                    let canonical = canonicalLocaleLanguage(Locale.Language(identifier: bestWholeDoc.key.rawValue))
                    dominantLatin = canonical
                    finalGroups.append((canonical, latinIndices))
                } else {
                    let wholeDocLatin: Locale.Language? = bestWholeDoc.map {
                        canonicalLocaleLanguage(Locale.Language(identifier: $0.key.rawValue))
                    }
                    var latinBuckets: [String: (language: Locale.Language, indices: [Int])] = [:]
                    for idx in latinIndices {
                        let line = texts[idx]
                        let detected: Locale.Language?
                        if containsVietnameseDiacritics(line), targetPrefix != "vi" {
                            detected = Locale.Language(identifier: "vi-VN")
                        } else {
                            reusableRecognizer.reset()
                            reusableRecognizer.processString(line.lowercased())
                            if let dom = reusableRecognizer.dominantLanguage,
                               dom != .undetermined,
                               dom.rawValue.split(separator: "-").first.map(String.init)?.lowercased() != targetPrefix {
                                detected = canonicalLocaleLanguage(Locale.Language(identifier: dom.rawValue))
                            } else {
                                detected = wholeDocLatin
                            }
                        }
                        guard let lang = detected else { continue }
                        let key = lang.minimalIdentifier
                        if var existing = latinBuckets[key] {
                            existing.indices.append(idx)
                            latinBuckets[key] = existing
                        } else {
                            latinBuckets[key] = (lang, [idx])
                        }
                    }

                    let sortedLatin = latinBuckets.values.sorted { $0.indices.count > $1.indices.count }
                    if let top = sortedLatin.first {
                        let topShare = Double(top.indices.count) / Double(max(1, latinIndices.count))
                        if sortedLatin.count == 1 || topShare >= 0.50 || latinIndices.count <= 4 {
                            dominantLatin = top.language
                            finalGroups.append((top.language, latinIndices))
                        } else if let wholeDoc = wholeDocLatin {
                            dominantLatin = wholeDoc
                            finalGroups.append((wholeDoc, latinIndices))
                        } else {
                            dominantLatin = top.language
                            finalGroups.append(contentsOf: sortedLatin.prefix(2))
                        }
                    } else if let wholeDoc = wholeDocLatin {
                        dominantLatin = wholeDoc
                        finalGroups.append((wholeDoc, latinIndices))
                    }
                }
            }
        }

        finalGroups.sort { $0.indices.count > $1.indices.count }
        let dominant = finalGroups.first?.language ?? dominantLatin
        return (Array(finalGroups.prefix(4)), dominant)
    }

    /// Strict photo-overlay filter excluding metadata (`MENU`, `SINCE 1984`, addresses, phones) and pure prices.
    nonisolated static func isTranslatableOverlayText(_ text: String) -> Bool {
        guard shouldTranslate(text) else { return false }
        if MenuAnalysisParser.isLikelyMetadataOrMenuTitle(text) { return false }
        if MenuAnalysisParser.isLikelyPriceLine(text) { return false }
        return true
    }

    /// Decides whether local Tier 1 translation already covered the photo cleanly enough to stop immediately
    /// without stalling on Cloud AI or on-device 3B LLM for a handful of proper nouns / brand names.
    nonisolated static func shouldStopAfterLocalTranslation(
        totalTranslatableCount: Int,
        translatedCount: Int,
        missingLanguagePack: Bool,
        remainingCount: Int
    ) -> Bool {
        guard totalTranslatableCount > 0, remainingCount > 0 else { return true }
        let coverage = Double(translatedCount) / Double(totalTranslatableCount)
        if coverage >= 0.65 {
            return true
        }
        if !missingLanguagePack && remainingCount <= 4 {
            return true
        }
        return false
    }

    /// Zero-UI single-string fast path using memory cache + cached availability & `TranslationSession`
    /// for instant 0–30ms home/conversation translations.
    nonisolated static func fastInstalledTranslate(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage
    ) async -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let cached = LocalTranslationMemoryCache.shared.lookup(text: trimmed, source: source, target: target) {
            return cached
        }
        let targetLocale = target.localeLanguage ?? Locale.Language(identifier: target.code)
        let resolvedSource: Locale.Language?
        if !source.isAutoDetect {
            resolvedSource = canonicalLocaleLanguage(source.localeLanguage ?? Locale.Language(identifier: source.code))
        } else {
            resolvedSource = detectLocaleLanguage(for: trimmed, excluding: target)
        }
        guard let srcLang = resolvedSource else { return nil }
        let status = await LocalTranslationRuntimeCache.shared.status(from: srcLang, to: targetLocale)
        guard status == .installed else { return nil }
        let session = LocalTranslationRuntimeCache.shared.installedSession(source: srcLang, target: targetLocale)
        guard let response = try? await session.translate(trimmed) else { return nil }
        let out = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !out.isEmpty else { return nil }
        LocalTranslationMemoryCache.shared.store(sourceText: trimmed, translatedText: out, source: source, target: target)
        return out
    }

    /// Streaming zero-UI Apple on-device batch translation reusing cached `TranslationSession`:
    /// yields translated lines incrementally via `session.translate(batch:)` every 2 items / 25ms
    /// so headlines and top dishes appear in 25–40ms.
    private nonisolated static func translateInstalledBatchStreaming(
        _ texts: [String],
        source: Locale.Language,
        target: Locale.Language,
        onIncrementalPairs: (@Sendable ([(Int, String)]) -> Void)?
    ) async -> [Int: String]? {
        guard !texts.isEmpty else { return [:] }
        let session = LocalTranslationRuntimeCache.shared.installedSession(source: source, target: target)
        let requests = texts.enumerated().map { index, text in
            TranslationSession.Request(sourceText: text, clientIdentifier: "\(index)")
        }

        var resultMap: [Int: String] = [:]
        var pendingBatch: [(Int, String)] = []
        var lastFlushTime = CFAbsoluteTimeGetCurrent()

        do {
            for try await response in session.translate(batch: requests) {
                try Task.checkCancellation()
                if let idStr = response.clientIdentifier,
                   let idx = Int(idStr),
                   texts.indices.contains(idx) {
                    resultMap[idx] = response.targetText
                    if onIncrementalPairs != nil {
                        pendingBatch.append((idx, response.targetText))
                        let now = CFAbsoluteTimeGetCurrent()
                        if pendingBatch.count >= 2 || (now - lastFlushTime) >= 0.025 {
                            onIncrementalPairs?(pendingBatch)
                            pendingBatch.removeAll(keepingCapacity: true)
                            lastFlushTime = now
                        }
                    }
                }
            }
            if !pendingBatch.isEmpty {
                onIncrementalPairs?(pendingBatch)
            }
            return resultMap
        } catch is CancellationError {
            return resultMap.isEmpty ? nil : resultMap
        } catch {
            if !resultMap.isEmpty {
                return resultMap
            }
            // Single clean batch retry without sequential 1-by-1 degradation.
            if let responses = try? await session.translations(from: requests) {
                for response in responses {
                    if let idStr = response.clientIdentifier,
                       let idx = Int(idStr),
                       texts.indices.contains(idx) {
                        resultMap[idx] = response.targetText
                    }
                }
                return resultMap.isEmpty ? nil : resultMap
            }
            return nil
        }
    }

    private nonisolated static func detectNonLatinScriptLanguage(
        for text: String,
        excludingTargetPrefix targetPrefix: String?
    ) -> Locale.Language? {
        var kanaCount = 0
        var hangulCount = 0
        var hanCount = 0
        var thaiCount = 0
        var arabicCount = 0
        var cyrillicCount = 0
        var greekCount = 0
        var devanagariCount = 0

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x3040 ... 0x30FF).contains(v) || (0x31F0 ... 0x31FF).contains(v) {
                kanaCount += 1
            } else if (0xAC00 ... 0xD7AF).contains(v) || (0x1100 ... 0x11FF).contains(v) {
                hangulCount += 1
            } else if (0x4E00 ... 0x9FFF).contains(v) || (0x3400 ... 0x4DBF).contains(v) {
                hanCount += 1
            } else if (0x0E00 ... 0x0E7F).contains(v) {
                thaiCount += 1
            } else if (0x0600 ... 0x06FF).contains(v) || (0x0750 ... 0x077F).contains(v) {
                arabicCount += 1
            } else if (0x0400 ... 0x04FF).contains(v) {
                cyrillicCount += 1
            } else if (0x0370 ... 0x03FF).contains(v) {
                greekCount += 1
            } else if (0x0900 ... 0x097F).contains(v) {
                devanagariCount += 1
            }
        }

        if kanaCount >= 1 { return targetPrefix == "ja" ? nil : Locale.Language(identifier: "ja-JP") }
        if hangulCount >= 1 { return targetPrefix == "ko" ? nil : Locale.Language(identifier: "ko-KR") }
        if thaiCount >= 1 { return targetPrefix == "th" ? nil : Locale.Language(identifier: "th-TH") }
        if arabicCount >= 2 { return targetPrefix == "ar" ? nil : Locale.Language(identifier: "ar-SA") }
        if cyrillicCount >= 2 { return targetPrefix == "ru" ? nil : Locale.Language(identifier: "ru-RU") }
        if greekCount >= 2 { return targetPrefix == "el" ? nil : Locale.Language(identifier: "el-GR") }
        if devanagariCount >= 2 { return targetPrefix == "hi" ? nil : Locale.Language(identifier: "hi-IN") }
        if hanCount >= 2 { return targetPrefix == "zh" ? nil : Locale.Language(identifier: "zh-Hans") }
        return nil
    }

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

        let lower = trimmed.lowercased()
        if lower.hasPrefix("đt:") || lower.hasPrefix("dt:") || lower.hasPrefix("tel:") || lower.hasPrefix("đc:") || lower.hasPrefix("dc:") {
            return false
        }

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

    private nonisolated static let vietnameseExclusiveChars = CharacterSet(
        charactersIn: "đĐăĂơƠưƯấầẩẫậẤẦẨẪẬắằẳẵặẮẰẲẴẶếềểễệẾỀỂỄỆốồổỗộỐỒỔỖỘớờởỡợỚỜỞỠỢứừửữựỨỪỬỮỰảạẢẠẻẽẹẺẼẸỉĩịỈĨỊỏọỎỌủũụỦŨỤỷỹỵỶỸỴ"
    )

    nonisolated static func containsVietnameseDiacritics(_ text: String) -> Bool {
        text.unicodeScalars.contains { vietnameseExclusiveChars.contains($0) }
    }

    private nonisolated static func isLikelyCommonEnglishWord(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let common: Set<String> = ["menu", "since", "open", "close", "hot", "cold", "ice", "tea", "coffee", "soup", "rice", "noodle", "beef", "chicken", "pork", "drinks", "food"]
        return common.contains(lower)
    }

    /// Instant Unicode-script fast path + lowercased `NLLanguageRecognizer` for accurate short/ALL-CAPS detection.
    nonisolated static func detectLocaleLanguage(for text: String, excluding target: TranslationLanguage) -> Locale.Language? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let targetPrefix = target.code.split(separator: "-").first.map(String.init)?.lowercased()

        // Fast Unicode script classification (microsecond latency, 100% accurate even on 2-character lines).
        var kanaCount = 0
        var hangulCount = 0
        var hanCount = 0
        var thaiCount = 0
        var arabicCount = 0
        var cyrillicCount = 0
        var greekCount = 0
        var devanagariCount = 0

        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if (0x3040 ... 0x30FF).contains(v) || (0x31F0 ... 0x31FF).contains(v) {
                kanaCount += 1
            } else if (0xAC00 ... 0xD7AF).contains(v) || (0x1100 ... 0x11FF).contains(v) {
                hangulCount += 1
            } else if (0x4E00 ... 0x9FFF).contains(v) || (0x3400 ... 0x4DBF).contains(v) {
                hanCount += 1
            } else if (0x0E00 ... 0x0E7F).contains(v) {
                thaiCount += 1
            } else if (0x0600 ... 0x06FF).contains(v) || (0x0750 ... 0x077F).contains(v) {
                arabicCount += 1
            } else if (0x0400 ... 0x04FF).contains(v) {
                cyrillicCount += 1
            } else if (0x0370 ... 0x03FF).contains(v) {
                greekCount += 1
            } else if (0x0900 ... 0x097F).contains(v) {
                devanagariCount += 1
            }
        }

        if kanaCount >= 1 {
            return targetPrefix == "ja" ? nil : Locale.Language(identifier: "ja-JP")
        }
        if hangulCount >= 1 {
            return targetPrefix == "ko" ? nil : Locale.Language(identifier: "ko-KR")
        }
        if thaiCount >= 1 {
            return targetPrefix == "th" ? nil : Locale.Language(identifier: "th-TH")
        }
        if arabicCount >= 2 {
            return targetPrefix == "ar" ? nil : Locale.Language(identifier: "ar-SA")
        }
        if cyrillicCount >= 2 {
            return targetPrefix == "ru" ? nil : Locale.Language(identifier: "ru-RU")
        }
        if greekCount >= 2 {
            return targetPrefix == "el" ? nil : Locale.Language(identifier: "el-GR")
        }
        if devanagariCount >= 2 {
            return targetPrefix == "hi" ? nil : Locale.Language(identifier: "hi-IN")
        }
        if hanCount >= 2 {
            return targetPrefix == "zh" ? nil : Locale.Language(identifier: "zh-Hans")
        }
        if containsVietnameseDiacritics(trimmed) {
            return targetPrefix == "vi" ? nil : Locale.Language(identifier: "vi-VN")
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed.lowercased())
        guard let dominant = recognizer.dominantLanguage, dominant != .undetermined else {
            return nil
        }
        let detectedCode = dominant.rawValue
        let detectedPrefix = detectedCode.split(separator: "-").first.map(String.init)?.lowercased()
        if let targetPrefix, let detectedPrefix, targetPrefix == detectedPrefix {
            return nil
        }
        return Self.canonicalLocaleLanguage(Locale.Language(identifier: detectedCode))
    }
}
