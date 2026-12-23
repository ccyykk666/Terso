import Foundation

/// Pure parser for streaming OpenAI Chat Completions & Responses SSE payloads and structured translation sections.
nonisolated enum CustomModelParser {
    enum SSEEvent: Equatable, Sendable {
        case delta(String)
        case done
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

/// Direct on-device client for OpenAI Chat Completions and OpenAI Responses API endpoints with SSE streaming.
nonisolated struct CustomModelService: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func streamTranslate(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        includeUsageNote: Bool,
        credential: ResolvedAICredential
    ) -> AsyncThrowingStream<TranslationOutput, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let trimmedKey = credential.bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedKey.isEmpty else {
                        throw TranslationFailure.unauthorized
                    }

                    let sourceClause = source.isAutoDetect
                        ? "Detect the source language automatically"
                        : "The source language is \(source.englishName)"

                    var formatRules = "Output ONLY the translation first with no prefix or quotes."
                    if target.supportsPronunciation {
                        formatRules += " On a new line starting with [PRON] provide concise romanization or reading for the translation."
                    }
                    if includeUsageNote {
                        formatRules += " On a new line starting with [NOTE] provide 1-2 brief sentences in Simplified Chinese explaining nuance or natural idiomatic usage."
                    }

                    let systemPrompt = """
                    You are Terso, a concise and idiomatic translator. \(sourceClause) and translate into \(target.englishName) using natural, idiomatic phrasing. \(formatRules)
                    """

                    var request: URLRequest
                    switch credential.transport {
                    case .openAIChatCompletions(let baseURL):
                        guard let endpoint = CustomModelParser.chatCompletionsURL(from: baseURL) else {
                            throw TranslationFailure.notFound
                        }
                        request = URLRequest(url: endpoint)
                        let payload: [String: Any] = [
                            "model": credential.textModel.trimmingCharacters(in: .whitespacesAndNewlines),
                            "stream": true,
                            "temperature": 0.3,
                            "messages": [
                                ["role": "system", "content": systemPrompt],
                                ["role": "user", "content": text],
                            ],
                        ]
                        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

                    case .openAIResponsesAPI:
                        guard let endpoint = URL(string: "https://api.openai.com/v1/responses") else {
                            throw TranslationFailure.notFound
                        }
                        request = URLRequest(url: endpoint)
                        let payload: [String: Any] = [
                            "model": credential.textModel.trimmingCharacters(in: .whitespacesAndNewlines),
                            "store": false,
                            "stream": true,
                            "instructions": systemPrompt,
                            "input": [
                                [
                                    "role": "user",
                                    "content": text,
                                ],
                            ],
                        ]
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

                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw TranslationFailure.networkTimeout
                    }
                    guard (200 ..< 300).contains(http.statusCode) else {
                        throw CustomModelParser.mapHTTPStatus(http.statusCode)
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
                                let parsed = CustomModelParser.parseSections(content, isStreaming: false)
                                continuation.yield(parsed)
                                continuation.finish()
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
                            let parsed = CustomModelParser.parseSections(accumulated, isStreaming: true)
                            continuation.yield(parsed)
                        case .done:
                            break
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
                    continuation.finish()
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
                    continuation.finish(throwing: TranslationFailure.incompatibleResponse)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func testConnection(profile: ModelProfile, apiKey: String) async -> ConnectionTestResult {
        guard let endpoint = CustomModelParser.chatCompletionsURL(from: profile.baseURL) else {
            return .failure(TranslationFailure.notFound.connectionTestMessage)
        }
        let trimmedModel = profile.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            return .failure(TranslationFailure.notFound.connectionTestMessage)
        }
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return .failure(TranslationFailure.unauthorized.connectionTestMessage)
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "model": trimmedModel,
            "max_tokens": 8,
            "messages": [
                ["role": "user", "content": "Reply with OK"],
            ],
        ]

        let clock = ContinuousClock()
        let started = clock.now
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await session.data(for: request)
            let elapsed = clock.now - started
            let milliseconds = max(1, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))

            guard let http = response as? HTTPURLResponse else {
                return .failure(TranslationFailure.networkTimeout.connectionTestMessage)
            }
            guard (200 ..< 300).contains(http.statusCode) else {
                return .failure(CustomModelParser.mapHTTPStatus(http.statusCode).connectionTestMessage)
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let message = first["message"] as? [String: Any],
                  message["content"] is String
            else {
                return .failure(TranslationFailure.incompatibleResponse.connectionTestMessage)
            }
            return .success(milliseconds: milliseconds)
        } catch let urlError as URLError where urlError.code == .cancelled {
            return .idle
        } catch {
            return .failure(TranslationFailure.networkTimeout.connectionTestMessage)
        }
    }
}
