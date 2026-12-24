import Foundation

/// Pure parser for streaming OpenAI Chat Completions & Responses SSE payloads, errors, and structured sections.
nonisolated enum CustomModelParser {
    enum SSEEvent: Equatable, Sendable {
        case delta(String)
        case done
        case failure(String)
        case ignore
    }

    static func parseSSELine(_ rawLine: String) -> SSEEvent {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("data:") else { return .ignore }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        if payload == "[DONE]" { return .done }
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return .ignore
        }

        // OpenAI Responses API streaming events
        if let type = json["type"] as? String {
            if type == "response.output_text.delta", let delta = json["delta"] as? String {
                return delta.isEmpty ? .ignore : .delta(delta)
            }
            if type == "response.completed" {
                return .done
            }
            if type == "response.failed" {
                if let resp = json["response"] as? [String: Any],
                   let err = resp["error"] as? [String: Any] {
                    let code = err["code"] as? String
                    let msg = err["message"] as? String
                    return .failure(formatOpenAIError(code: code, message: msg))
                }
                return .failure("模型响应失败")
            }
            if type == "error" {
                let err = (json["error"] as? [String: Any]) ?? json
                let code = err["code"] as? String
                let msg = err["message"] as? String
                return .failure(formatOpenAIError(code: code, message: msg))
            }
            return .ignore
        }

        // OpenAI Chat Completions streaming events
        guard let choices = json["choices"] as? [[String: Any]],
              let first = choices.first
        else {
            return .ignore
        }
        if let delta = first["delta"] as? [String: Any], let content = delta["content"] as? String {
            return content.isEmpty ? .ignore : .delta(content)
        }
        if let message = first["message"] as? [String: Any], let content = message["content"] as? String {
            return content.isEmpty ? .ignore : .delta(content)
        }
        return .ignore
    }

    static func formatOpenAIError(code: String?, message: String?) -> String {
        switch code {
        case "subscription_sharing_user_not_eligible":
            return "当前 ChatGPT 账号或套餐不支持共享额度"
        case "subscription_sharing_usage_limit_exceeded":
            return "ChatGPT 共享额度已达上限"
        case "subscription_sharing_usage_unavailable":
            return "ChatGPT 额度服务暂时不可用"
        case "subscription_sharing_invalid_user":
            return "ChatGPT 登录状态失效，请重新登录"
        case "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context":
            return "未授权 ChatGPT 套餐调用权限"
        case "subscription_sharing_unsupported_capability":
            return "当前模型或参数暂不支持此调用"
        default:
            if let code, let message, !message.isEmpty {
                return "\(code): \(message)"
            }
            return message ?? code ?? "请求失败"
        }
    }

    /// Extracts human-readable error detail from non-2xx HTTP JSON responses (`error.*` or `detail`).
    static func parseHTTPErrorBody(_ data: Data, statusCode: Int) -> (detail: String, isReasoningUnsupported: Bool) {
        let rawText = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lower = rawText.lowercased()
        let isReasoningUnsupported = statusCode == 400 && (
            lower.contains("reasoning") || lower.contains("effort") || lower.contains("thinking") || lower.contains("unsupported_value")
        )

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = json["error"] as? [String: Any] {
                let code = err["code"] as? String
                let msg = err["message"] as? String
                let param = err["param"] as? String
                var formatted = formatOpenAIError(code: code, message: msg)
                if let param, !param.isEmpty, !formatted.contains(param) {
                    formatted += " (\(param))"
                }
                return ("HTTP \(statusCode) · \(formatted)", isReasoningUnsupported)
            }
            if let detail = json["detail"] as? String, !detail.isEmpty {
                return ("HTTP \(statusCode) · \(detail)", isReasoningUnsupported)
            }
        }
        if !rawText.isEmpty {
            return ("HTTP \(statusCode) · \(String(rawText.prefix(120)))", isReasoningUnsupported)
        }
        return ("HTTP \(statusCode) · \(mapHTTPStatus(statusCode).connectionTestMessage)", isReasoningUnsupported)
    }

    /// Parses accumulated model text containing optional `[PRON]` and `[NOTE]` section markers.
    static func parseSections(_ accumulated: String, isStreaming: Bool) -> TranslationOutput {
        var working = accumulated
        if isStreaming {
            for prefix in ["[PRON]", "[NOTE]"] {
                for len in stride(from: prefix.count - 1, through: 1, by: -1) {
                    let partial = String(prefix.prefix(len))
                    if working.hasSuffix(partial) {
                        working.removeLast(len)
                        break
                    }
                }
            }
        }

        let pronMarker = "[PRON]"
        let noteMarker = "[NOTE]"

        let pronRange = working.range(of: pronMarker)
        let noteRange = working.range(of: noteMarker)

        let translationEnd: String.Index
        if let p = pronRange, let n = noteRange {
            translationEnd = min(p.lowerBound, n.lowerBound)
        } else if let p = pronRange {
            translationEnd = p.lowerBound
        } else if let n = noteRange {
            translationEnd = n.lowerBound
        } else {
            translationEnd = working.endIndex
        }

        let translation = String(working[..<translationEnd]).trimmingCharacters(in: .whitespacesAndNewlines)

        var pronunciation: String?
        if let p = pronRange {
            let end = (noteRange != nil && noteRange!.lowerBound > p.upperBound) ? noteRange!.lowerBound : working.endIndex
            let value = String(working[p.upperBound..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { pronunciation = value }
        }

        var usageNote: String?
        if let n = noteRange {
            let end = (pronRange != nil && pronRange!.lowerBound > n.upperBound) ? pronRange!.lowerBound : working.endIndex
            let value = String(working[n.upperBound..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { usageNote = value }
        }

        return TranslationOutput(
            translatedText: translation,
            pronunciation: pronunciation,
            usageNote: usageNote
        )
    }

    static func mapHTTPStatus(_ statusCode: Int) -> TranslationFailure {
        switch statusCode {
        case 401, 403: .unauthorized
        case 404: .notFound
        case 429: .rateLimited
        case 408, 502, 503, 504: .networkTimeout
        default: .incompatibleResponse
        }
    }

    static func chatCompletionsURL(from baseURL: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty, let base = URL(string: trimmed), let scheme = base.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return nil
        }
        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        }
        return URL(string: trimmed + "/chat/completions")
    }

    static func extractResponsesAPIText(from json: [String: Any]) -> String? {
        if let direct = json["output_text"] as? String, !direct.isEmpty {
            return direct
        }
        if let outputs = json["output"] as? [[String: Any]] {
            var chunks: [String] = []
            for item in outputs {
                if let content = item["content"] as? [[String: Any]] {
                    for part in content {
                        if let text = part["text"] as? String {
                            chunks.append(text)
                        }
                    }
                }
            }
            let joined = chunks.joined()
            if !joined.isEmpty { return joined }
        }
        return nil
    }
}

/// Shared persistent HTTP/2 & HTTP/3 session + lightweight TLS pre-warmer and batch splitter
/// for cloud AI translation and menu vision calls.
nonisolated enum TersoFastNetworkSession {
    static let shared: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 35
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config)
    }()

    private final class PrewarmThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var lastAttemptByHost: [String: CFAbsoluteTime] = [:]

        func shouldPrewarm(host: String, minInterval: CFAbsoluteTime = 45) -> Bool {
            let now = CFAbsoluteTimeGetCurrent()
            lock.lock()
            defer { lock.unlock() }
            if let last = lastAttemptByHost[host], now - last < minInterval {
                return false
            }
            lastAttemptByHost[host] = now
            return true
        }
    }

    private static let throttle = PrewarmThrottle()

    /// Opens a zero-token lightweight HEAD probe to warm DNS + TCP + TLS + HTTP/2/3 pooling
    /// before the user taps "AI 解析" (shaving 200–500ms off first-token latency).
    static func prewarmConnection(for credential: ResolvedAICredential) async {
        let endpointURL: URL?
        switch credential.transport {
        case .openAIResponsesAPI:
            endpointURL = URL(string: "https://api.openai.com/")
        case .openAIChatCompletions(let baseURL):
            if let url = URL(string: baseURL), let scheme = url.scheme, let host = url.host {
                endpointURL = URL(string: "\(scheme)://\(host)/")
            } else {
                endpointURL = nil
            }
        }
        guard let url = endpointURL, let host = url.host?.lowercased(), throttle.shouldPrewarm(host: host) else {
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 3.0
        request.cachePolicy = .reloadIgnoringLocalCacheData
        _ = try? await shared.data(for: request)
    }

    /// Splits a cloud photo translation batch into 1, 2, or 3 balanced concurrent stream ranges:
    /// - `< 10` lines -> 1 stream
    /// - `10...23` lines -> 2 parallel streams
    /// - `>= 24` lines -> 3 parallel streams
    static func splitBatchRanges(totalCount: Int) -> [Range<Int>] {
        guard totalCount > 0 else { return [] }
        let ways: Int
        if totalCount >= 24 {
            ways = 3
        } else if totalCount >= 10 {
            ways = 2
        } else {
            ways = 1
        }
        var ranges: [Range<Int>] = []
        ranges.reserveCapacity(ways)
        let base = totalCount / ways
        let remainder = totalCount % ways
        var start = 0
        for idx in 0..<ways {
            let length = base + (idx < remainder ? 1 : 0)
            if length > 0 {
                ranges.append(start..<(start + length))
                start += length
            }
        }
        return ranges
    }
}

/// Direct on-device client for OpenAI Chat Completions and OpenAI Responses API endpoints with SSE streaming
/// and graceful reasoning-effort negotiation.
nonisolated struct CustomModelService: Sendable {
    private let session: URLSession

    init(session: URLSession = TersoFastNetworkSession.shared) {
        self.session = session
    }

    func streamTranslate(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        includeUsageNote: Bool,
        customSystemPrompt: String? = nil,
        credential: ResolvedAICredential
    ) -> AsyncThrowingStream<TranslationOutput, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let trimmedKey = credential.bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedKey.isEmpty else {
                        throw TranslationFailure.unauthorized
                    }

                    let systemPrompt: String
                    if let custom = customSystemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                        systemPrompt = custom
                    } else {
                        systemPrompt = PromptTarget.render(
                            template: PromptTarget.cloudAI.defaultTemplate,
                            source: source,
                            target: target,
                            includeUsageNote: includeUsageNote
                        )
                    }

                    // Attempt with configured reasoning effort (skipping any cached rejected levels);
                    // if a model rejects an effort value (HTTP 400), cache the rejection and smoothly fall back.
                    let hostKey = credential.transportHostKey
                    let modelKey = credential.textModel
                    var effortsToTry: [ReasoningEffort?] = []
                    if let configured = credential.reasoningEffort {
                        if !ReasoningEffortRejectionCache.shared.isRejected(host: hostKey, model: modelKey, effort: configured) {
                            effortsToTry.append(configured)
                        }
                        if let fallback = configured.fallbackWhenRejected,
                           fallback != configured,
                           !ReasoningEffortRejectionCache.shared.isRejected(host: hostKey, model: modelKey, effort: fallback) {
                            effortsToTry.append(fallback)
                        }
                    }
                    effortsToTry.append(nil)

                    var lastFailure: TranslationFailure = .incompatibleResponse
                    for effort in effortsToTry {
                        try Task.checkCancellation()
                        do {
                            try await performStreamRequest(
                                systemPrompt: systemPrompt,
                                userText: text,
                                credential: credential,
                                effortOverride: effort,
                                continuation: continuation
                            )
                            continuation.finish()
                            return
                        } catch RetryWithDifferentEffort.unsupported(let detail) {
                            if let rejected = effort {
                                ReasoningEffortRejectionCache.shared.markRejected(
                                    host: hostKey,
                                    model: modelKey,
                                    effort: rejected
                                )
                            }
                            lastFailure = .customMessage(detail)
                            continue
                        }
                    }
                    throw lastFailure
                } catch is CancellationError {
                    continuation.finish()
                } catch let failure as TranslationFailure {
                    continuation.finish(throwing: failure)
                } catch let urlError as URLError {
                    if urlError.code == .cancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: TranslationFailure.networkTimeout)
                    }
                } catch {
                    continuation.finish(throwing: TranslationFailure.customMessage(error.localizedDescription))
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private enum RetryWithDifferentEffort: Error {
        case unsupported(String)
    }

    private func buildRequest(
        systemPrompt: String,
        userText: String,
        credential: ResolvedAICredential,
        effortOverride: ReasoningEffort?
    ) throws -> URLRequest {
        let trimmedKey = credential.bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        var request: URLRequest

        switch credential.transport {
        case .openAIChatCompletions(let baseURL):
            guard let endpoint = CustomModelParser.chatCompletionsURL(from: baseURL) else {
                throw TranslationFailure.notFound
            }
            request = URLRequest(url: endpoint)
            var payload: [String: Any] = [
                "model": credential.textModel.trimmingCharacters(in: .whitespacesAndNewlines),
                "stream": true,
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": userText],
                ],
            ]
            if let effort = effortOverride {
                let lowerBase = baseURL.lowercased()
                if lowerBase.contains("openrouter.ai") {
                    if effort == .none {
                        payload["reasoning"] = ["enabled": false]
                    } else {
                        payload["reasoning"] = ["effort": effort.rawValue]
                    }
                } else if lowerBase.contains("deepseek.com") {
                    if effort == .none {
                        payload["thinking"] = ["type": "disabled"]
                    } else {
                        payload["thinking"] = ["type": "enabled"]
                        payload["reasoning_effort"] = effort.rawValue
                    }
                } else {
                    payload["reasoning_effort"] = effort.rawValue
                }
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        case .openAIResponsesAPI:
            guard let endpoint = URL(string: "https://api.openai.com/v1/responses") else {
                throw TranslationFailure.notFound
            }
            request = URLRequest(url: endpoint)
            var payload: [String: Any] = [
                "model": credential.textModel.trimmingCharacters(in: .whitespacesAndNewlines),
                "store": false,
                "stream": true,
                "instructions": systemPrompt,
                "input": [
                    [
                        "role": "user",
                        "content": userText,
                    ],
                ],
            ]
            if let effort = effortOverride {
                payload["reasoning"] = ["effort": effort.rawValue]
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        }

        request.httpMethod = "POST"
        request.timeoutInterval = 35
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        for (header, value) in credential.extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }
        return request
    }

    private func performStreamRequest(
        systemPrompt: String,
        userText: String,
        credential: ResolvedAICredential,
        effortOverride: ReasoningEffort?,
        continuation: AsyncThrowingStream<TranslationOutput, Error>.Continuation
    ) async throws {
        let request = try buildRequest(
            systemPrompt: systemPrompt,
            userText: userText,
            credential: credential,
            effortOverride: effortOverride
        )

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw TranslationFailure.networkTimeout
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            var errData = Data()
            for try await byte in bytes {
                errData.append(byte)
                if errData.count >= 4096 { break }
            }
            let parsed = CustomModelParser.parseHTTPErrorBody(errData, statusCode: http.statusCode)
            if parsed.isReasoningUnsupported, effortOverride != nil {
                throw RetryWithDifferentEffort.unsupported(parsed.detail)
            }
            if AIChannelCooldownStore.shouldTriggerCooldown(statusCode: http.statusCode, errorMessage: parsed.detail) {
                AIChannelCooldownStore.shared.markCooldown(for: credential)
            }
            throw TranslationFailure.customMessage(parsed.detail)
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        var accumulated = ""
        var receivedAnyChunk = false

        if contentType.contains("application/json") {
            var rawBuffer = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                rawBuffer.append(byte)
            }
            if let json = try? JSONSerialization.jsonObject(with: rawBuffer) as? [String: Any] {
                let content: String?
                if let choices = json["choices"] as? [[String: Any]],
                   let message = choices.first?["message"] as? [String: Any],
                   let msgText = message["content"] as? String {
                    content = msgText
                } else {
                    content = CustomModelParser.extractResponsesAPIText(from: json)
                }
                if let content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    continuation.yield(CustomModelParser.parseSections(content, isStreaming: false))
                    return
                }
            }
            throw TranslationFailure.incompatibleResponse
        }

        for try await line in bytes.lines {
            try Task.checkCancellation()
            switch CustomModelParser.parseSSELine(line) {
            case .delta(let chunk):
                receivedAnyChunk = true
                accumulated += chunk
                continuation.yield(CustomModelParser.parseSections(accumulated, isStreaming: true))
            case .done:
                break
            case .failure(let message):
                if AIChannelCooldownStore.shouldTriggerCooldown(statusCode: nil, errorMessage: message) {
                    AIChannelCooldownStore.shared.markCooldown(for: credential)
                }
                throw TranslationFailure.customMessage(message)
            case .ignore:
                continue
            }
        }

        guard receivedAnyChunk else {
            throw TranslationFailure.incompatibleResponse
        }
        let finalOutput = CustomModelParser.parseSections(accumulated, isStreaming: false)
        guard !finalOutput.translatedText.isEmpty else {
            throw TranslationFailure.incompatibleResponse
        }
        continuation.yield(finalOutput)
    }

    /// Real end-to-end connection test for ChatGPT OAuth, OpenRouter OAuth, or manual profiles.
    func testCredential(_ credential: ResolvedAICredential) async -> ConnectionTestResult {
        AIChannelCooldownStore.shared.clear(credential: credential)
        let clock = ContinuousClock()
        let started = clock.now
        do {
            let stream = streamTranslate(
                text: "Hello",
                source: .english,
                target: .chineseSimplified,
                includeUsageNote: false,
                credential: credential
            )
            var gotText = false
            for try await output in stream {
                if !output.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    gotText = true
                }
            }
            let elapsed = clock.now - started
            let ms = max(1, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
            return gotText ? .success(milliseconds: ms) : .failure("返回内容为空")
        } catch let failure as TranslationFailure {
            return .failure(failure.connectionTestMessage)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func testConnection(profile: ModelProfile, apiKey: String) async -> ConnectionTestResult {
        let credential = ResolvedAICredential(
            channel: .manualProfile,
            badgeLabel: profile.badgeText,
            transport: .openAIChatCompletions(baseURL: profile.baseURL),
            bearerToken: apiKey,
            textModel: profile.modelName,
            visionModel: profile.effectiveVisionModelName,
            reasoningEffort: .low,
            extraHeaders: [:]
        )
        return await testCredential(credential)
    }

    /// Translates a batch of numbered OCR lines in one ultra-fast streaming cloud AI call:
    /// - Forces `.none` reasoning effort (with graceful automatic fallback to `.low` / `nil`) to eliminate thinking delay.
    /// - Enforces a fast time-to-first-token (TTFT) watchdog so rate-limited channels fail over immediately.
    /// - Streams incremental line updates via `onProgress` as each numbered line completes.
    func translateNumberedBatch(
        lines: [String],
        target: TranslationLanguage,
        credential: ResolvedAICredential,
        ttftTimeoutSeconds: Double = 2.0,
        onProgress: (@Sendable ([Int: String]) -> Void)? = nil
    ) async throws -> [Int: String] {
        guard !lines.isEmpty else { return [:] }
        let numberedInput = lines.enumerated().map { "\($0.offset + 1): \($0.element)" }.joined(separator: "\n")
        let systemPrompt = """
        You are a fast, expert multilingual translator for photos, street signs, labels, and restaurant menus.
        All numbered lines below come from the SAME photo — use the surrounding lines as context to translate dish names, proper nouns, slogans, and domain terms accurately and idiomatically into \(target.displayName) (\(target.englishName)).
        Use authentic culinary translations for dishes (e.g. Vietnamese phở beef cuts, Japanese/Korean/Thai/European dishes).
        Output ONLY numbered lines in the exact format "1: <translation>" (exact same line count, concise so each translation fits in-place over the original printed text, no explanations, no markdown).
        """

        // Use the model's actual fastest supported reasoning level directly (avoiding guaranteed HTTP 400 retries).
        let fastCredential = ResolvedAICredential(
            channel: credential.channel,
            badgeLabel: credential.badgeLabel,
            transport: credential.transport,
            bearerToken: credential.bearerToken,
            textModel: credential.textModel,
            visionModel: credential.visionModel,
            reasoningEffort: credential.fastestReasoningEffort,
            fastestReasoningEffort: credential.fastestReasoningEffort,
            extraHeaders: credential.extraHeaders
        )

        let stream = streamTranslate(
            text: numberedInput,
            source: .autoDetect,
            target: target,
            includeUsageNote: false,
            customSystemPrompt: systemPrompt,
            credential: fastCredential
        )

        let expectedCount = lines.count
        let firstTokenFlag = StreamFirstTokenFlag()
        let streamTask = Task<[Int: String], Error> {
            var latest = ""
            var lastEmittedCount = 0
            var lastEmitTime: CFAbsoluteTime = 0
            for try await output in stream {
                try Task.checkCancellation()
                firstTokenFlag.markReceived()
                latest = output.translatedText
                if let onProgress, latest.contains("\n") {
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastEmitTime >= 0.04 {
                        if let lastNL = latest.lastIndex(of: "\n") {
                            let completedPrefix = String(latest[..<lastNL])
                            let partial = Self.parseNumberedBatchOutput(
                                completedPrefix,
                                expectedCount: expectedCount,
                                originalLines: lines
                            )
                            if partial.count > lastEmittedCount {
                                lastEmittedCount = partial.count
                                lastEmitTime = now
                                onProgress(partial)
                            }
                        }
                    }
                }
            }
            let finalMap = Self.parseNumberedBatchOutput(latest, expectedCount: expectedCount, originalLines: lines)
            if let onProgress, !finalMap.isEmpty {
                onProgress(finalMap)
            }
            return finalMap
        }

        // Real TTFT watchdog: if no token arrives within `ttftTimeoutSeconds`, cancel and surface explicit timeout.
        let watchdog = Task {
            try? await Task.sleep(for: .milliseconds(Int(ttftTimeoutSeconds * 1000)))
            guard !Task.isCancelled else { return }
            if !firstTokenFlag.hasReceived {
                firstTokenFlag.markTimedOut()
                streamTask.cancel()
            }
        }
        defer { watchdog.cancel() }

        return try await withTaskCancellationHandler {
            do {
                return try await streamTask.value
            } catch {
                if firstTokenFlag.didTimeOut {
                    throw TranslationFailure.networkTimeout
                }
                throw error
            }
        } onCancel: {
            watchdog.cancel()
            streamTask.cancel()
        }
    }

    private final class StreamFirstTokenFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var received = false
        private var timedOut = false

        var hasReceived: Bool {
            lock.lock()
            defer { lock.unlock() }
            return received
        }

        var didTimeOut: Bool {
            lock.lock()
            defer { lock.unlock() }
            return timedOut
        }

        func markReceived() {
            lock.lock()
            received = true
            lock.unlock()
        }

        func markTimedOut() {
            lock.lock()
            if !received {
                timedOut = true
            }
            lock.unlock()
        }
    }

    /// Flexible parser accepting "1: text", "1. text", "1) text", "- text", or plain line-count-matched output.
    static func parseNumberedBatchOutput(
        _ raw: String,
        expectedCount: Int,
        originalLines: [String]
    ) -> [Int: String] {
        let nonEmptyLines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }

        var mapped: [Int: String] = [:]
        let separators: [Character] = [":", "：", ".", ")", "、"]
        for line in nonEmptyLines {
            var cleaned = line
            if cleaned.hasPrefix("- ") || cleaned.hasPrefix("• ") {
                cleaned = String(cleaned.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            if let sepIndex = cleaned.firstIndex(where: { separators.contains($0) }) {
                let prefix = String(cleaned[..<sepIndex]).trimmingCharacters(in: .whitespaces)
                if let num = Int(prefix), num >= 1, num <= expectedCount {
                    let translated = String(cleaned[cleaned.index(after: sepIndex)...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !translated.isEmpty,
                       translated.caseInsensitiveCompare(originalLines[num - 1]) != .orderedSame {
                        mapped[num - 1] = translated
                    }
                }
            }
        }

        // Fallback when model ignored numbers and output exactly `expectedCount` plain lines.
        if mapped.count < max(1, expectedCount / 2), nonEmptyLines.count == expectedCount {
            for (idx, line) in nonEmptyLines.enumerated() where mapped[idx] == nil {
                var stripped = line
                if stripped.hasPrefix("- ") || stripped.hasPrefix("• ") {
                    stripped = String(stripped.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                }
                if !stripped.isEmpty,
                   stripped.caseInsensitiveCompare(originalLines[idx]) != .orderedSame {
                    mapped[idx] = stripped
                }
            }
        }

        return mapped
    }
}
