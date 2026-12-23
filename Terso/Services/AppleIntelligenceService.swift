import Foundation
import FoundationModels

/// Apple Intelligence translation bridge using FoundationModels (iOS 26 on-device
/// `SystemLanguageModel.default` with optional iOS 27 `PrivateCloudComputeLanguageModel`
/// availability awareness). Never fabricates translations when unavailable in Release.
@MainActor
final class AppleIntelligenceService {
    func currentAvailability() -> AppleIntelligenceAvailability {
        // Prefer iOS 27 Private Cloud Compute server model when entitled & available;
        // otherwise gracefully fall back to on-device SystemLanguageModel.
        if #available(iOS 27, *) {
            let cloud = PrivateCloudComputeLanguageModel()
            if case .available = cloud.availability, !cloud.quotaUsage.isLimitReached {
                return .availablePrivateCloud
            }
        }
        let onDevice = SystemLanguageModel.default
        switch onDevice.availability {
        case .available:
            return .availableOnDevice
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .deviceNotEligible
            case .appleIntelligenceNotEnabled:
                return .notEnabled
            case .modelNotReady:
                return .modelNotReady
            @unknown default:
                return .modelNotReady
            }
        }
    }

    func streamTranslate(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        customInstructions: String? = nil,
        debugFixtureEnabled: Bool
    ) -> AsyncThrowingStream<TranslationOutput, Error> {
        #if DEBUG
        if debugFixtureEnabled {
            return streamDebugFixture(text: text, target: target)
        }
        #endif

        let availability = currentAvailability()
        guard availability.isAvailable else {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: TranslationFailure.appleIntelligenceUnavailable(availability))
            }
        }

        let instructions: String
        if let custom = customInstructions?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            instructions = custom
        } else {
            instructions = PromptTarget.render(
                template: PromptTarget.appleIntelligence.defaultTemplate,
                source: source,
                target: target
            )
        }

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if #available(iOS 27, *), availability == .availablePrivateCloud {
                        let cloud = PrivateCloudComputeLanguageModel()
                        let session = LanguageModelSession(model: cloud, tools: [], instructions: instructions)
                        let stream = session.streamResponse(to: text)
                        for try await snapshot in stream {
                            try Task.checkCancellation()
                            continuation.yield(TranslationOutput(translatedText: snapshot.content))
                        }
                    } else {
                        let session = LanguageModelSession(
                            model: SystemLanguageModel.default,
                            instructions: instructions
                        )
                        let stream = session.streamResponse(to: text)
                        for try await snapshot in stream {
                            try Task.checkCancellation()
                            continuation.yield(TranslationOutput(translatedText: snapshot.content))
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: mapModelError(error))
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func mapModelError(_ error: any Error) -> TranslationFailure {
        if #available(iOS 27, *) {
            if let lmError = error as? LanguageModelError {
                switch lmError {
                case .contextSizeExceeded:
                    return .customMessage("输入内容过长，请精简后再试。")
                case .rateLimited:
                    return .rateLimited
                case .guardrailViolation, .refusal:
                    return .customMessage("Apple 智能无法处理这段内容，请改用其他引擎。")
                case .unsupportedLanguageOrLocale:
                    return .customMessage("Apple 智能暂不支持当前语种，请改用系统翻译或自定义模型。")
                case .timeout:
                    return .networkTimeout
                default:
                    return .customMessage("Apple 智能暂时不可用，请稍后重试或改用系统翻译。")
                }
            }
            if let pccError = error as? PrivateCloudComputeLanguageModel.Error {
                switch pccError {
                case .quotaLimitReached:
                    return .customMessage("今日私密云端额度已用完，请改用系统翻译或自定义模型。")
                case .networkFailure:
                    return .networkTimeout
                case .serviceUnavailable:
                    return .customMessage("私密云端服务暂时不可用，请稍后再试。")
                @unknown default:
                    return .customMessage("Apple 智能暂时不可用，请稍后再试。")
                }
            }
        }
        return .customMessage("Apple 智能暂时不可用，请改用系统翻译或自定义模型。")
    }

    #if DEBUG
    /// Explicitly labeled simulator-only fixture to verify streaming, cancellation, and UI states
    /// on virtualized builders where Apple Intelligence hardware models are absent.
    private func streamDebugFixture(
        text: String,
        target: TranslationLanguage
    ) -> AsyncThrowingStream<TranslationOutput, Error> {
        let sample = Self.sampleFixtureOutput(for: text, target: target)
        return AsyncThrowingStream { continuation in
            let task = Task {
                var built = ""
                for char in sample.translatedText {
                    do {
                        try await Task.sleep(for: .milliseconds(16))
                        try Task.checkCancellation()
                    } catch {
                        continuation.finish()
                        return
                    }
                    built.append(char)
                    continuation.yield(
                        TranslationOutput(
                            translatedText: built,
                            pronunciation: nil,
                            usageNote: nil,
                            isDebugFixture: true
                        )
                    )
                }
                continuation.yield(sample)
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private static func sampleFixtureOutput(for text: String, target: TranslationLanguage) -> TranslationOutput {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch target.code {
        case "ja-JP":
            if trimmed.contains("靠窗") || trimmed.contains("座位") {
                return TranslationOutput(
                    translatedText: "少し作業をしたいので、窓際の静かな席をお願いできますか。",
                    pronunciation: "Sukoshi sagyō o shitai node, madogiwa no shizuka na seki o onegai dekimasu ka.",
                    usageNote: "在咖啡馆或餐厅请店员安排座位时，「お願いできますか」比直译的「手配してください」更温和地道。",
                    isDebugFixture: true
                )
            }
            return TranslationOutput(
                translatedText: "「\(trimmed)」の日本語訳サンプルです。",
                pronunciation: "Nihongo-yaku sanpuru desu.",
                usageNote: "此结果来自调试演示模式，用于在模拟器验证流式呈现与语气切换状态。",
                isDebugFixture: true
            )
        case "en-US":
            if trimmed.contains("靠窗") || trimmed.contains("座位") {
                return TranslationOutput(
                    translatedText: "Could I have a quiet seat by the window? I need to get a bit of work done.",
                    pronunciation: nil,
                    usageNote: "在咖啡馆点位时用 Could I have… 比直译 Please arrange… 更自然礼貌。",
                    isDebugFixture: true
                )
            }
            return TranslationOutput(
                translatedText: "Sample translation for: \(trimmed)",
                pronunciation: nil,
                usageNote: "此结果来自调试演示模式，用于在模拟器验证流式呈现与取消覆盖。",
                isDebugFixture: true
            )
        case "zh-Hans":
            return TranslationOutput(
                translatedText: "示例中文译文：\(trimmed)",
                pronunciation: nil,
                usageNote: "此结果来自调试演示模式，用于在模拟器验证交互流程。",
                isDebugFixture: true
            )
        default:
            return TranslationOutput(
                translatedText: "[\(target.shortName)] \(trimmed)",
                pronunciation: nil,
                usageNote: "此结果来自调试演示模式，用于在模拟器验证多语种流式与收藏流程。",
                isDebugFixture: true
            )
        }
    }
    #endif
}
