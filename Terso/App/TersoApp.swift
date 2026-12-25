import Observation
import SwiftData
import SwiftUI
import Translation
import UIKit

/// Reusable @MainActor observation driver that bridges Swift `@Observable` state
/// cleanly into UIKit view controllers without retaining cycles.
@MainActor
final class StateObserver {
    private var isActive = false

    func start(observe: @escaping @MainActor () -> Void) {
        stop()
        isActive = true
        runLoop(observe: observe)
    }

    func stop() {
        isActive = false
    }

    private func runLoop(observe: @escaping @MainActor () -> Void) {
        guard isActive else { return }
        withObservationTracking {
            observe()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.runLoop(observe: observe)
            }
        }
    }
}

/// Shared translation tasks using Apple's `.translationTask` modifier (SwiftUI-only API)
/// into the UIKit root hierarchy for both single-text fallback and batch camera OCR.
private struct SystemTranslationBridgeView: View {
    @Bindable var appState: AppState

    var body: some View {
        ZStack {
            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .translationTask(appState.systemTranslationConfiguration) { session in
                    guard let job = appState.takePendingSystemTranslationJob() else {
                        return
                    }
                    nonisolated(unsafe) let translationSession = session
                    do {
                        let response = try await translationSession.translate(job.text)
                        appState.completeSystemTranslation(job: job, targetText: response.targetText)
                    } catch is CancellationError {
                        return
                    } catch {
                        appState.failSystemTranslation(job: job)
                    }
                }

            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .translationTask(appState.cameraSystemTranslationConfiguration) { session in
                    guard let texts = appState.takePendingCameraBatchTexts() else {
                        return
                    }
                    nonisolated(unsafe) let translationSession = session
                    let translated = await Self.translateBatch(texts, using: translationSession)
                    appState.completeCameraBatchTranslation(translated)
                }
        }
    }

    private nonisolated static func translateBatch(
        _ texts: [String],
        using session: TranslationSession
    ) async -> [String]? {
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
            return output
        } catch {
            return nil
        }
    }
}

@main
struct TersoApp: App {
    @State private var state: AppState
    private let container: ModelContainer?
    @Environment(\.scenePhase) private var phase

    init() {
        AirCrashReports.start(apiKey: FeedbackConfig.appKey, endpoint: FeedbackConfig.crashEndpoint,
                              teamID: FeedbackConfig.teamID)
        let state = AppState()
        container = try? ModelContainer(for: TranslationRecord.self)
        state.modelContext = container?.mainContext
        _state = State(initialValue: state)
    }

    var body: some Scene {
        WindowGroup {
            TersoRoot(state: state)
                .onChange(of: phase, initial: true) {
                    if phase == .active { state.refreshAppleIntelligenceAvailability() }
                    if phase == .background { state.speechRecognizer.stopRecording() }
                }
        }
    }
}

struct TersoRoot: View {
    @Bindable var state: AppState

    var body: some View {
        @Bindable var recognizer = state.speechRecognizer
        TabView(selection: $state.selectedTab) {
            Tab("翻译", systemImage: "translate", value: TersoTab.translate) {
                NavigationStack { TranslateScreen(appState: state) }
            }
            Tab("相机", systemImage: "text.viewfinder", value: TersoTab.camera) {
                CameraScreen(state: state)
            }
            Tab("对话", systemImage: "bubble.left.and.bubble.right", value: TersoTab.conversation) {
                NavigationStack { ConversationScreen(state: state) }
            }
            Tab("历史", systemImage: "clock", value: TersoTab.history) {
                NavigationStack { HistoryScreen(state: state) }
            }
        }
        .tint(state.selectedTab == .camera ? .white : TersoTheme.accent)
        .background { SystemTranslationBridgeView(appState: state).allowsHitTesting(false) }
        .onChange(of: state.selectedTab) {
            state.speechRecognizer.stopRecording()
            state.speechSynthesizer.stop()
        }
        .sheet(isPresented: $state.isSettingsPresented) {
            SettingsScreen(state: state).tint(TersoTheme.accent)
        }
        .alert("需要麦克风与语音识别权限", isPresented: $recognizer.permissionDenied) {
            Button("打开设置") { state.openSystemSettings() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("允许访问后即可使用语音输入。你也可以继续输入文字。")
        }
    }
}

struct SettingsButton: View {
    let state: AppState
    var body: some View {
        Button("设置", systemImage: "gearshape") {
            state.speechRecognizer.stopRecording()
            state.isSettingsPresented = true
        }
        .accessibilityIdentifier("terso.settingsButton")
    }
}
