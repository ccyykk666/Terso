import SwiftData
import SwiftUI

@main
struct TersoApp: App {
    init() {
        AirCrashReports.start(
            apiKey: FeedbackConfig.appKey,
            endpoint: FeedbackConfig.crashEndpoint,
            teamID: FeedbackConfig.teamID
        )
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(for: TranslationRecord.self)
    }
}
