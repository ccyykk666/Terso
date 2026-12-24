import AVFoundation
import CoreGraphics
import CoreImage
import ImageIO
import Speech
import SwiftUI
import UIKit
import Vision

extension UIImage {
    /// Hardware-accelerated ImageIO downsampling that decodes an upright `CGImage` thumbnail directly
    /// from compressed photo data (JPEG/HEIC) without decoding the full 12MP–48MP bitmap into RAM.
    nonisolated static func tersoFastDownsampledCGImage(from data: Data, maxDimension: CGFloat = 1024) -> CGImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxDimension.rounded())),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
    }

    /// Hardware-accelerated ImageIO downsampling that decodes an upright `UIImage` thumbnail directly
    /// from compressed photo data (JPEG/HEIC) without decoding the full 12MP–48MP bitmap into RAM.
    nonisolated static func tersoFastDownsampled(from data: Data, maxDimension: CGFloat = 1440) -> UIImage? {
        guard let cgImage = tersoFastDownsampledCGImage(from: data, maxDimension: maxDimension) else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
    }
}

@Observable
@MainActor
final class SpeechSynthesizerManager: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    var speakingIdentifier: String?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggleSpeak(_ text: String, language: TranslationLanguage, identifier: String, rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        if speakingIdentifier == identifier, synthesizer.isSpeaking {
            stop()
            return
        }
        speak(text, language: language, identifier: identifier, rate: rate)
    }

    func speak(_ text: String, language: TranslationLanguage, identifier: String, rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)

        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: language.speechCode)
            ?? AVSpeechSynthesisVoice(language: language.code)
        utterance.rate = rate
        speakingIdentifier = identifier
        synthesizer.speak(utterance)
    }

    func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        speakingIdentifier = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.speakingIdentifier = nil
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.speakingIdentifier = nil
        }
    }
}

@Observable
@MainActor
final class SpeechRecognizerManager {
    var isRecording = false
    var permissionDenied = false
    var activeTag: String?

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var latestTranscript: String = ""
    private var pendingFinalCallback: (@MainActor (String) -> Void)?
    private var didDeliverFinal = false

    func toggleRecording(
        locale: Locale,
        tag: String,
        onPartialResult: @escaping @MainActor (String) -> Void,
        onFinalResult: (@MainActor (String) -> Void)? = nil
    ) {
        if isRecording {
            stopRecording(deliverPendingFinal: true)
            return
        }
        Task {
            await startRecording(
                locale: locale,
                tag: tag,
                onPartialResult: onPartialResult,
                onFinalResult: onFinalResult
            )
        }
    }

    private func startRecording(
        locale: Locale,
        tag: String,
        onPartialResult: @escaping @MainActor (String) -> Void,
        onFinalResult: (@MainActor (String) -> Void)?
    ) async {
        // Request TCC authorization via nonisolated helper so Swift 6 does not assert MainActor on TCC's queue.
        let speechStatus = await Self.requestSpeechAuthorization()
        guard speechStatus == .authorized else {
            permissionDenied = true
            return
        }

        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else {
            permissionDenied = true
            return
        }

        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            permissionDenied = true
            return
        }

        stopRecording(deliverPendingFinal: false)

        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true

            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                permissionDenied = false
                return
            }

            // Install audio tap via nonisolated helper so CoreAudio's real-time thread never hits a MainActor check.
            Self.installAudioTap(on: inputNode, format: format, request: request)

            engine.prepare()
            try engine.start()

            self.audioEngine = engine
            self.recognitionRequest = request
            self.latestTranscript = ""
            self.pendingFinalCallback = onFinalResult
            self.didDeliverFinal = false
            self.isRecording = true
            self.activeTag = tag
            self.permissionDenied = false

            // Start recognition task via nonisolated helper so Speech's background callback never hits a MainActor check.
            self.recognitionTask = Self.startRecognitionTask(
                recognizer: recognizer,
                request: request
            ) { [weak self] transcript, isFinal, hadError in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let transcript, !transcript.isEmpty {
                        self.latestTranscript = transcript
                        onPartialResult(transcript)
                    }
                    if isFinal || hadError {
                        self.stopRecording(deliverPendingFinal: isFinal || !self.latestTranscript.isEmpty)
                    }
                }
            }
        } catch {
            stopRecording(deliverPendingFinal: false)
        }
    }

    func stopRecording(deliverPendingFinal: Bool = false) {
        let finalCallback = pendingFinalCallback
        let transcriptToDeliver = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldDeliver = deliverPendingFinal && !didDeliverFinal && !transcriptToDeliver.isEmpty

        didDeliverFinal = true
        pendingFinalCallback = nil
        latestTranscript = ""

        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
        isRecording = false
        activeTag = nil

        if shouldDeliver {
            finalCallback?(transcriptToDeliver)
        }
    }

    // MARK: - Nonisolated System Callbacks (Swift 6 Safe)

    private nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private nonisolated static func installAudioTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    private nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onUpdate: @escaping @Sendable (String?, Bool, Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            onUpdate(transcript, isFinal, error != nil)
        }
    }
}

nonisolated enum VisionOCRService {
    // CIContext is documented thread-safe for concurrent rendering; mark nonisolated(unsafe) for Swift 6 Sendable checks.
    private nonisolated(unsafe) static let sharedCIContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false,
    ])
    private static let warmupGate = WarmupOnceGate()

    private final class WarmupOnceGate: @unchecked Sendable {
        private let lock = NSLock()
        private var didStart = false

        func claimIfNeeded() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !didStart else { return false }
            didStart = true
            return true
        }
    }

    /// Runs a one-time tiny 64×32 `VNRecognizeTextRequest(.accurate)` in background to pre-load
    /// Vision's Apple Neural Engine weights and eliminate the 300–500ms first-capture cold stall.
    static func warmupIfNeeded() {
        guard warmupGate.claimIfNeeded() else { return }
        DispatchQueue.global(qos: .utility).async {
            let width = 64
            let height = 32
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            guard let context = CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let cgImage = context.makeImage() else {
                return
            }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            try? handler.perform([request])
        }
    }

    static func recognizeText(from image: UIImage) async -> String? {
        let blocks = await recognizeBlocks(from: image, accurate: true, maxBlocks: 40)
        let joined = blocks.map(\.sourceText).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    /// Direct zero-redraw OCR path for hardware-downsampled `1024px` upright `CGImage` buffers.
    static func recognizeBlocks(
        fromCGImage cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up,
        accurate: Bool = true,
        sourceLanguage: TranslationLanguage = .autoDetect,
        hintedSourceLanguage: Locale.Language? = nil,
        maxBlocks: Int = 120
    ) async -> [CameraTextBlock] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInteractive).async {
                let blocks = performOCR(
                    cgImage: cgImage,
                    orientation: orientation,
                    accurate: accurate,
                    sourceLanguage: sourceLanguage,
                    hintedSourceLanguage: hintedSourceLanguage,
                    maxBlocks: maxBlocks
                )
                continuation.resume(returning: blocks)
            }
        }
    }

    static func recognizeBlocks(
        from image: UIImage,
        accurate: Bool = true,
        sourceLanguage: TranslationLanguage = .autoDetect,
        hintedSourceLanguage: Locale.Language? = nil,
        maxBlocks: Int = 18
    ) async -> [CameraTextBlock] {
        let maxDim: CGFloat = accurate ? 1024 : 800
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInteractive).async {
                let targetCG: CGImage?
                if image.imageOrientation == .up, let rawCG = image.cgImage {
                    let longest = max(CGFloat(rawCG.width), CGFloat(rawCG.height))
                    if longest <= maxDim {
                        targetCG = rawCG
                    } else {
                        // GPU-accelerated downscale avoids CPU UIGraphicsImageRenderer overhead.
                        let scale = maxDim / longest
                        let ci = CIImage(cgImage: rawCG)
                            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                        targetCG = sharedCIContext.createCGImage(ci, from: ci.extent) ?? rawCG
                    }
                } else {
                    targetCG = image.tersoNormalizedUpright(maxDimension: maxDim).cgImage
                }
                guard let cgImage = targetCG else {
                    continuation.resume(returning: [])
                    return
                }
                let blocks = performOCR(
                    cgImage: cgImage,
                    orientation: .up,
                    accurate: accurate,
                    sourceLanguage: sourceLanguage,
                    hintedSourceLanguage: hintedSourceLanguage,
                    maxBlocks: maxBlocks
                )
                continuation.resume(returning: blocks)
            }
        }
    }

    static func recognizeBlocks(
        from pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        sourceLanguage: TranslationLanguage = .autoDetect,
        hintedSourceLanguage: Locale.Language? = nil,
        maxBlocks: Int = 18
    ) -> [CameraTextBlock] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.022
        if !sourceLanguage.isAutoDetect {
            request.recognitionLanguages = [sourceLanguage.code]
            request.automaticallyDetectsLanguage = false
        } else if let hint = hintedSourceLanguage {
            request.recognitionLanguages = hintedRecognitionLanguages(for: hint)
            request.automaticallyDetectsLanguage = false
        } else {
            request.automaticallyDetectsLanguage = true
        }

        // Hardware-downscale live video frames (> 780px) to 720px on GPU (< 2ms), cutting pixel area 44% vs 960px.
        let bufW = CVPixelBufferGetWidth(pixelBuffer)
        let bufH = CVPixelBufferGetHeight(pixelBuffer)
        let longest = max(bufW, bufH)
        let handler: VNImageRequestHandler
        if longest > 780 {
            let scale = 720.0 / CGFloat(longest)
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            if let scaledCG = sharedCIContext.createCGImage(ciImage, from: ciImage.extent) {
                handler = VNImageRequestHandler(cgImage: scaledCG, orientation: orientation, options: [:])
            } else {
                handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
            }
        } else {
            handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        }

        do {
            try handler.perform([request])
            let observations = Array((request.results ?? []).prefix(maxBlocks))
            return observations.enumerated().compactMap { index, obs in
                guard let candidate = obs.topCandidates(1).first else { return nil }
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                let bb = obs.boundingBox
                // Convert Vision bottom-left normalized coordinates to UIKit top-left normalized coordinates.
                let topLeftRect = CGRect(
                    x: bb.origin.x,
                    y: max(0, 1.0 - bb.origin.y - bb.size.height),
                    width: bb.size.width,
                    height: bb.size.height
                )
                return CameraTextBlock(
                    id: "\(index)-\(text.prefix(12))",
                    sourceText: text,
                    translatedText: text,
                    normalizedRect: topLeftRect,
                    backgroundRed: 0.95,
                    backgroundGreen: 0.94,
                    backgroundBlue: 0.91,
                    usesLightText: false
                )
            }
        } catch {
            return []
        }
    }

    private static func hintedRecognitionLanguages(for hint: Locale.Language) -> [String] {
        let code = hint.minimalIdentifier
        if code.lowercased().hasPrefix("en") {
            return ["en-US"]
        }
        return [code, "en-US"]
    }

    private static func makeOCRRequest(
        accurate: Bool,
        sourceLanguage: TranslationLanguage,
        hintedSourceLanguage: Locale.Language?
    ) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.011
        if !sourceLanguage.isAutoDetect {
            request.recognitionLanguages = [sourceLanguage.code]
            request.automaticallyDetectsLanguage = false
        } else if let hint = hintedSourceLanguage {
            request.recognitionLanguages = hintedRecognitionLanguages(for: hint)
            request.automaticallyDetectsLanguage = false
        } else {
            request.automaticallyDetectsLanguage = true
        }
        return request
    }

    private static func performOCR(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation,
        accurate: Bool,
        sourceLanguage: TranslationLanguage,
        hintedSourceLanguage: Locale.Language?,
        maxBlocks: Int
    ) -> [CameraTextBlock] {
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        do {
            let primaryRequest = makeOCRRequest(
                accurate: accurate,
                sourceLanguage: sourceLanguage,
                hintedSourceLanguage: hintedSourceLanguage
            )
            try handler.perform([primaryRequest])
            var rawResults = primaryRequest.results ?? []

            // Safety fallback: if a live-camera hint locked the wrong language (e.g. user snapped a different sign),
            // automatically rerun once with full auto-detection whenever fewer than 2 text blocks were found.
            if sourceLanguage.isAutoDetect, hintedSourceLanguage != nil, rawResults.count < 2 {
                let fallbackRequest = makeOCRRequest(
                    accurate: accurate,
                    sourceLanguage: .autoDetect,
                    hintedSourceLanguage: nil
                )
                try handler.perform([fallbackRequest])
                if let fallbackResults = fallbackRequest.results, fallbackResults.count > rawResults.count {
                    rawResults = fallbackResults
                }
            }

            let observations = Array(rawResults.prefix(maxBlocks))
            // Render the full photo ONCE into a compact <= 256px RGBA buffer so all 100+ OCR boxes
            // sample perimeter background colors in O(1) memory reads (~3ms total instead of 100 CGContexts).
            let sampler = SharedBackgroundSampler(cgImage: cgImage, maxDimension: 256)
            return observations.enumerated().compactMap { index, obs in
                guard let candidate = obs.topCandidates(1).first else { return nil }
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                let bb = obs.boundingBox
                let topLeftRect = CGRect(
                    x: bb.origin.x,
                    y: max(0, 1.0 - bb.origin.y - bb.size.height),
                    width: bb.size.width,
                    height: bb.size.height
                )
                let (r, g, b, lightText) = sampler?.sample(normalizedTopLeftRect: topLeftRect) ?? (0.95, 0.94, 0.91, false)
                return CameraTextBlock(
                    id: "\(index)-\(text.prefix(12))",
                    sourceText: text,
                    translatedText: text,
                    normalizedRect: topLeftRect,
                    backgroundRed: r,
                    backgroundGreen: g,
                    backgroundBlue: b,
                    usesLightText: lightText
                )
            }
        } catch {
            return []
        }
    }

    /// Single-pass downscaled RGBA bitmap buffer enabling O(1) perimeter background sampling across all OCR blocks.
    private struct SharedBackgroundSampler {
        let width: Int
        let height: Int
        let pixels: [UInt8]

        init?(cgImage: CGImage, maxDimension: CGFloat = 256) {
            let srcW = CGFloat(cgImage.width)
            let srcH = CGFloat(cgImage.height)
            guard srcW > 0, srcH > 0 else { return nil }
            let longest = max(srcW, srcH)
            let scale = longest > maxDimension ? (maxDimension / longest) : 1.0
            let w = max(8, Int((srcW * scale).rounded()))
            let h = max(8, Int((srcH * scale).rounded()))

            var buffer = [UInt8](repeating: 0, count: w * h * 4)
            guard let context = CGContext(
                data: &buffer,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

            self.width = w
            self.height = h
            self.pixels = buffer
        }

        func sample(normalizedTopLeftRect rect: CGRect) -> (Double, Double, Double, Bool) {
            let minX = max(0, min(width - 1, Int(floor(rect.minX * CGFloat(width))) - 1))
            let maxX = max(minX, min(width - 1, Int(ceil(rect.maxX * CGFloat(width))) + 1))
            let minY = max(0, min(height - 1, Int(floor(rect.minY * CGFloat(height))) - 1))
            let maxY = max(minY, min(height - 1, Int(ceil(rect.maxY * CGFloat(height))) + 1))

            var borderSamples: [(lum: Double, r: Double, g: Double, b: Double)] = []
            let spanX = max(1, maxX - minX)
            let spanY = max(1, maxY - minY)
            let stepX = max(1, spanX / 16)
            let stepY = max(1, spanY / 8)
            borderSamples.reserveCapacity(48)

            func appendPixel(x: Int, y: Int) {
                let offset = (y * width + x) * 4
                let r = Double(pixels[offset]) / 255.0
                let g = Double(pixels[offset + 1]) / 255.0
                let b = Double(pixels[offset + 2]) / 255.0
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                borderSamples.append((lum, r, g, b))
            }

            // Top and bottom perimeter edges
            var x = minX
            while x <= maxX {
                appendPixel(x: x, y: minY)
                if maxY != minY {
                    appendPixel(x: x, y: maxY)
                }
                x += stepX
            }
            // Left and right perimeter edges
            var y = minY + stepY
            while y < maxY {
                appendPixel(x: minX, y: y)
                if maxX != minX {
                    appendPixel(x: maxX, y: y)
                }
                y += stepY
            }

            guard !borderSamples.isEmpty else {
                return (0.95, 0.94, 0.91, false)
            }

            borderSamples.sort { $0.lum < $1.lum }
            // Interquartile mean (25%..75% by luminance) rejects stray ink strokes touching any edge.
            let lo = borderSamples.count / 4
            let hi = max(lo + 1, (borderSamples.count * 3) / 4)
            let slice = borderSamples[lo..<hi]
            let count = Double(slice.count)
            let r = slice.reduce(0.0) { $0 + $1.r } / count
            let g = slice.reduce(0.0) { $0 + $1.g } / count
            let b = slice.reduce(0.0) { $0 + $1.b } / count
            let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
            return (r, g, b, luminance < 0.46)
        }
    }
}
