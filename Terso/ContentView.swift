import SwiftData
import SwiftUI
import Translation
import UIKit

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var appState = AppState()

    private var translateSymbolName: String {
        UIImage(systemName: "translate") != nil ? "translate" : "character.bubble"
    }

    var body: some View {
        TabView(selection: $appState.selectedTab) {
            Tab("翻译", systemImage: translateSymbolName, value: TersoTab.translate) {
                TranslateCanvasView(appState: appState)
            }

            Tab("对话", systemImage: "bubble.left.and.bubble.right", value: TersoTab.conversation) {
                ConversationView(appState: appState)
            }

            Tab("词句本", systemImage: "star", value: TersoTab.phrasebook) {
                PhrasebookView(appState: appState)
            }
        }
        .tint(TersoTheme.cobalt)
        .sheet(isPresented: $appState.isSettingsPresented) {
            SettingsSheetView(appState: appState)
        }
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
        .onAppear {
            appState.modelContext = modelContext
            appState.refreshAppleIntelligenceAvailability()
        }
    }
}

#Preview {
    ContentView()
        .modelContainer(for: TranslationRecord.self, inMemory: true)
}
