import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let appState = (UIApplication.shared.delegate as? AppDelegate)?.appState ?? AppState()

        let window = UIWindow(windowScene: windowScene)
        window.tintColor = TersoTheme.uiCobalt
        window.rootViewController = MainTabBarController(appState: appState)
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        (UIApplication.shared.delegate as? AppDelegate)?.appState?.refreshAppleIntelligenceAvailability()
    }
}
