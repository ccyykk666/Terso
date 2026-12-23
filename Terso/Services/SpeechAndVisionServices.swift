import AVFoundation
import CoreGraphics
import Speech
import SwiftUI
import UIKit
import Vision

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

    func toggleRecording(
        locale: Locale,
        tag: String,
        onPartialResult: @escaping @MainActor (String) -> Void
    ) {
        if isRecording {
            stopRecording()
            return
        }
        Task {
            await startRecording(locale: locale, tag: tag, onPartialResult: onPartialResult)
        }
    }

    private func startRecording(
        locale: Locale,
        tag: String,
        onPartialResult: @escaping @MainActor (String) -> Void
    ) async {
        let speechStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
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

        stopRecording()

        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true

            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else {
                permissionDenied = false
                return
            }
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }

            engine.prepare()
            try engine.start()

            self.audioEngine = engine
            self.recognitionRequest = request
            self.isRecording = true
            self.activeTag = tag
            self.permissionDenied = false

            self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                if let result {
                    let transcript = result.bestTranscription.formattedString
                    Task { @MainActor in
                        onPartialResult(transcript)
                    }
                }
                if error != nil || (result?.isFinal ?? false) {
                    Task { @MainActor in
                        self?.stopRecording()
                    }
                }
            }
        } catch {
            stopRecording()
        }
    }

    func stopRecording() {
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
        isRecording = false
        activeTag = nil
    }
}

nonisolated enum VisionOCRService {
    static func recognizeText(from image: UIImage) async -> String? {
        let blocks = await recognizeBlocks(from: image, accurate: true, maxBlocks: 40)
        let joined = blocks.map(\.sourceText).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    static func recognizeBlocks(
        from image: UIImage,
        accurate: Bool = true,
        maxBlocks: Int = 18
    ) async -> [CameraTextBlock] {
        let upright = image.tersoNormalizedUpright(maxDimension: accurate ? 1600 : 1080)
        guard let cgImage = upright.cgImage else { return [] }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let blocks = performOCR(cgImage: cgImage, orientation: .up, accurate: accurate, maxBlocks: maxBlocks)
                continuation.resume(returning: blocks)
            }
        }
    }

    static func recognizeBlocks(
        from pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        maxBlocks: Int = 18
    ) -> [CameraTextBlock] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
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

    private static func performOCR(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation,
        accurate: Bool,
        maxBlocks: Int
    ) -> [CameraTextBlock] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        do {
            try handler.perform([request])
            let observations = Array((request.results ?? []).prefix(maxBlocks))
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
                let (r, g, b, lightText) = sampleBackgroundColor(in: cgImage, normalizedTopLeftRect: topLeftRect)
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

    /// Samples a small border strip around the recognized box to blend translated overlays naturally.
    private static func sampleBackgroundColor(
        in cgImage: CGImage,
        normalizedTopLeftRect rect: CGRect
    ) -> (Double, Double, Double, Bool) {
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        let sampleRect = CGRect(
            x: max(0, min(width - 2, rect.minX * width)),
            y: max(0, min(height - 2, rect.minY * height)),
            width: max(2, min(width - rect.minX * width, rect.width * width)),
            height: max(2, min(height - rect.minY * height, rect.height * height))
        ).integral

        guard let cropped = cgImage.cropping(to: sampleRect) else {
            return (0.95, 0.94, 0.91, false)
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (0.95, 0.94, 0.91, false)
        }
        context.interpolationQuality = .low
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))

        let r = Double(pixel[0]) / 255.0
        let g = Double(pixel[1]) / 255.0
        let b = Double(pixel[2]) / 255.0
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return (r, g, b, luminance < 0.52)
    }
}
