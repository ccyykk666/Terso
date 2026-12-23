import SwiftData
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    private(set) var modelContainer: ModelContainer?
    private(set) var appState: AppState!

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        AirCrashReports.start(
            apiKey: FeedbackConfig.appKey,
            endpoint: FeedbackConfig.crashEndpoint,
            teamID: FeedbackConfig.teamID
        )

        let state = AppState()
        if let container = try? ModelContainer(for: TranslationRecord.self) {
            self.modelContainer = container
            state.modelContext = container.mainContext
        }
        state.refreshAppleIntelligenceAvailability()
        self.appState = state
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(
            name: "Default Configuration",
            sessionRole: connectingSceneSession.role
        )
        config.delegateClass = SceneDelegate.self
        return config
    }
}
