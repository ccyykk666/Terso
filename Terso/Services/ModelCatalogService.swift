import Foundation

/// Dynamically fetches up-to-date model catalogs from OpenRouter and OpenAI-compatible APIs
/// so users are never limited to stale hardcoded model IDs.
nonisolated struct ModelCatalogService: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Fetches live OpenRouter models (public endpoint, no key required) and prioritizes
    /// current flagship & fast families from OpenAI, Google, Anthropic, and DeepSeek.
    func fetchOpenRouterModels() async -> [RemoteModelDescriptor] {
        guard let url = URL(string: "https://openrouter.ai/api/v1/models") else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = json["data"] as? [[String: Any]]
            else { return [] }

            let preferredPrefixes = ["openai/", "google/", "anthropic/", "deepseek/"]
            var scored: [(priority: Int, created: Double, descriptor: RemoteModelDescriptor)] = []

            for item in items {
                guard let id = item["id"] as? String, !id.isEmpty else { continue }
                // Skip batch / tee / guard utility variants in the primary picker
                if id.contains(":batch") || id.contains(":tee") || id.contains(":extended") {
                    continue
                }
                guard let prefixIndex = preferredPrefixes.firstIndex(where: { id.hasPrefix($0) }) else {
                    continue
                }
                let rawName = (item["name"] as? String) ?? id
                let shortName = rawName.components(separatedBy: ": ").last ?? rawName
                let created = (item["created"] as? NSNumber)?.doubleValue ?? 0
                let arch = item["architecture"] as? [String: Any]
                let modalities = arch?["input_modalities"] as? [String] ?? []
                let supportsVision = modalities.contains("image")
                let supportedParams = item["supported_parameters"] as? [String] ?? []
                let supportsReasoning = supportedParams.contains("reasoning") || supportedParams.contains("reasoning_effort")
                let explicitLevels = ChatGPTModelParser.parseReasoningLevels(from: item["supported_reasoning_levels"])
                let defaultLevel = (item["default_reasoning_level"] as? String).map(ReasoningEffort.init(rawValue:))

                scored.append((
                    priority: prefixIndex,
                    created: created,
                    descriptor: RemoteModelDescriptor(
                        id: id,
                        displayName: shortName,
                        supportsVision: supportsVision,
                        supportsReasoning: supportsReasoning,
                        supportedReasoningLevels: explicitLevels,
                        defaultReasoningLevel: defaultLevel
                    )
                ))
            }

            // Take top 6 newest models per preferred provider so every provider stays fresh and scannable.
            var result: [RemoteModelDescriptor] = []
            for pIndex in preferredPrefixes.indices {
                let top = scored
                    .filter { $0.priority == pIndex }
                    .sorted { $0.created > $1.created }
                    .prefix(6)
                    .map(\.descriptor)
                result.append(contentsOf: top)
            }
            return result
        } catch {
            return []
        }
    }

    /// Fetches available models from any OpenAI-compatible `GET <baseURL>/models` endpoint.
    func fetchOpenAICompatibleModels(baseURL: String, apiKey: String) async throws -> [RemoteModelDescriptor] {
        guard let url = Self.modelsURL(from: baseURL) else {
            throw TranslationFailure.notFound
        }
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw TranslationFailure.unauthorized
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw TranslationFailure.networkTimeout
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw CustomModelParser.mapHTTPStatus(http.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranslationFailure.incompatibleResponse
        }

        var parsed: [(created: Double, descriptor: RemoteModelDescriptor)] = []

        if let dataList = json["data"] as? [[String: Any]] {
            for item in dataList {
                guard let rawID = item["id"] as? String, !rawID.isEmpty else { continue }
                let id = rawID.hasPrefix("models/") ? String(rawID.dropFirst(7)) : rawID
                // Skip non-chat utility models like embeddings/tts/whisper/moderation
                let lower = id.lowercased()
                if lower.contains("embedding") || lower.contains("whisper") || lower.contains("tts")
                    || lower.contains("moderation") || lower.contains("dall-e") || lower.contains("sora")
                    || lower.contains("lyria") || lower.contains("imagen") || lower.contains("babbage")
                    || lower.contains("davinci") {
                    continue
                }
                let displayName = (item["display_name"] as? String) ?? (item["name"] as? String) ?? id
                let created = (item["created"] as? NSNumber)?.doubleValue ?? 0
                let arch = item["architecture"] as? [String: Any]
                let modalities = arch?["input_modalities"] as? [String]
                let supportsVision = modalities?.contains("image") ?? true
                let supportedParams = item["supported_parameters"] as? [String]
                let explicitLevels = ChatGPTModelParser.parseReasoningLevels(from: item["supported_reasoning_levels"])
                let defaultLevel = (item["default_reasoning_level"] as? String).map(ReasoningEffort.init(rawValue:))
                let supportsReasoning: Bool
                if !explicitLevels.isEmpty {
                    supportsReasoning = true
                } else if let supportedParams {
                    supportsReasoning = supportedParams.contains("reasoning") || supportedParams.contains("reasoning_effort")
                } else {
                    supportsReasoning = !ReasoningEffort.inferredLevels(forModelID: id).supported.isEmpty
                }
                parsed.append((created, RemoteModelDescriptor(
                    id: id,
                    displayName: displayName,
                    supportsVision: supportsVision,
                    supportsReasoning: supportsReasoning,
                    supportedReasoningLevels: explicitLevels,
                    defaultReasoningLevel: defaultLevel
                )))
            }
        } else if let models = json["models"] as? [[String: Any]] {
            for item in models {
                guard let rawID = (item["slug"] as? String) ?? (item["name"] as? String), !rawID.isEmpty else { continue }
                let id = rawID.hasPrefix("models/") ? String(rawID.dropFirst(7)) : rawID
                let displayName = (item["display_name"] as? String) ?? (item["displayName"] as? String) ?? id
                let explicitLevels = ChatGPTModelParser.parseReasoningLevels(from: item["supported_reasoning_levels"])
                let defaultLevel = (item["default_reasoning_level"] as? String).map(ReasoningEffort.init(rawValue:))
                let supportsReasoning = !explicitLevels.isEmpty || !ReasoningEffort.inferredLevels(forModelID: id).supported.isEmpty
                parsed.append((0, RemoteModelDescriptor(
                    id: id,
                    displayName: displayName,
                    supportsVision: true,
                    supportsReasoning: supportsReasoning,
                    supportedReasoningLevels: explicitLevels,
                    defaultReasoningLevel: defaultLevel
                )))
            }
        }

        return parsed
            .sorted { $0.created > $1.created }
            .prefix(40)
            .map(\.descriptor)
    }

    static func modelsURL(from baseURL: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/chat/completions") {
            trimmed = String(trimmed.dropLast("/chat/completions".count))
        }
        guard !trimmed.isEmpty, let base = URL(string: trimmed), let scheme = base.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        if trimmed.hasSuffix("/models") {
            return URL(string: trimmed)
        }
        return URL(string: trimmed + "/models")
    }
}
