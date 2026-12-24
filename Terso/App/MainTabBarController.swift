import Observation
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

/// Hidden SwiftUI host bridging Apple's `.translationTask` modifier (SwiftUI-only API)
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

/// Native UIKit root `UITabBarController` managing 4 native Liquid Glass tabs:
/// 翻译 | 相机 | 对话 | 历史
final class MainTabBarController: UITabBarController, UITabBarControllerDelegate {
    private let appState: AppState
    private let observer = StateObserver()
    private var translationBridgeHost: UIHostingController<SystemTranslationBridgeView>?

    init(appState: AppState) {
        self.appState = appState
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var childForStatusBarStyle: UIViewController? {
        selectedViewController
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        view.tintColor = TersoTheme.uiAccent
        setupTabs()
        installSystemTranslationBridge()
        bindState()
        appState.refreshExchangeRatesIfNeeded()
        schedulePostLaunchWarmup()
    }

    /// Delays neural-engine & network pre-warming by 0.8s so first-frame launch rendering stays instant,
    /// then truly warms Vision ANE, installed `translationd` NMT weights, and primary cloud TLS connections.
    private func schedulePostLaunchWarmup() {
        let cameraTarget = appState.cameraTargetLanguage
        let homeTarget = appState.targetLanguage
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self else { return }
            Task.detached(priority: .utility) {
                VisionOCRService.warmupIfNeeded()
                await LocalTranslationRuntimeCache.shared.warmupCommonLanguages(target: cameraTarget)
                if homeTarget != cameraTarget {
                    await LocalTranslationRuntimeCache.shared.warmupCommonLanguages(target: homeTarget)
                }
            }
            let creds = await self.appState.resolveOrderedAICredentials()
            if let first = creds.first {
                Task.detached(priority: .utility) {
                    await TersoFastNetworkSession.prewarmConnection(for: first)
                }
            }
        }
    }

    private func setupTabs() {
        let translateSymbol = UIImage(systemName: "translate") != nil ? "translate" : "character.bubble"

        let translateVC = TranslateViewController(appState: appState)
        let translateNav = UINavigationController(rootViewController: translateVC)
        translateNav.navigationBar.prefersLargeTitles = true
        let translateItem = UITabBarItem(
            title: "翻译",
            image: UIImage(systemName: translateSymbol),
            selectedImage: UIImage(systemName: translateSymbol)
        )
        translateItem.tag = TersoTab.translate.rawValue
        translateNav.tabBarItem = translateItem

        let cameraVC = CameraTranslateViewController(appState: appState)
        let cameraNav = UINavigationController(rootViewController: cameraVC)
        cameraNav.overrideUserInterfaceStyle = .dark
        cameraNav.setNavigationBarHidden(true, animated: false)
        let cameraItem = UITabBarItem(
            title: "相机",
            image: UIImage(systemName: "text.viewfinder"),
            selectedImage: UIImage(systemName: "text.viewfinder")
        )
        cameraItem.tag = TersoTab.camera.rawValue
        cameraNav.tabBarItem = cameraItem

        let conversationVC = ConversationViewController(appState: appState)
        let conversationNav = UINavigationController(rootViewController: conversationVC)
        conversationNav.navigationBar.prefersLargeTitles = false
        let convItem = UITabBarItem(
            title: "对话",
            image: UIImage(systemName: "bubble.left.and.bubble.right"),
            selectedImage: UIImage(systemName: "bubble.left.and.bubble.right.fill")
        )
        convItem.tag = TersoTab.conversation.rawValue
        conversationNav.tabBarItem = convItem

        let historyVC = PhrasebookViewController(appState: appState)
        let historyNav = UINavigationController(rootViewController: historyVC)
        historyNav.navigationBar.prefersLargeTitles = true
        let historyItem = UITabBarItem(
            title: "历史",
            image: UIImage(systemName: "clock"),
            selectedImage: UIImage(systemName: "clock.fill")
        )
        historyItem.tag = TersoTab.history.rawValue
        historyNav.tabBarItem = historyItem

        viewControllers = [translateNav, cameraNav, conversationNav, historyNav]
        selectedIndex = appState.selectedTab.rawValue
        syncTabBarAppearanceForSelectedTab()
    }

    private func syncTabBarAppearanceForSelectedTab(for index: Int? = nil) {
        let activeIndex = index ?? selectedIndex
        let isCameraTab = (activeIndex == TersoTab.camera.rawValue)
        // Override appearance on BOTH UITabBarController and tabBar so iOS 26's
        // floating Liquid Glass tab pill renders true dark translucent glass with white icons over the camera.
        overrideUserInterfaceStyle = isCameraTab ? .dark : .unspecified
        tabBar.overrideUserInterfaceStyle = isCameraTab ? .dark : .unspecified
        tabBar.tintColor = isCameraTab ? TersoTheme.uiConversationTeal : TersoTheme.uiAccent
        tabBar.unselectedItemTintColor = isCameraTab ? UIColor.white.withAlphaComponent(0.76) : nil
        view.tintColor = isCameraTab ? TersoTheme.uiConversationTeal : TersoTheme.uiAccent
        updateTraitsIfNeeded()
        tabBar.setNeedsLayout()
        setNeedsStatusBarAppearanceUpdate()
    }

    private func installSystemTranslationBridge() {
        let host = UIHostingController(rootView: SystemTranslationBridgeView(appState: appState))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.widthAnchor.constraint(equalToConstant: 1),
            host.view.heightAnchor.constraint(equalToConstant: 1),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
        ])
        host.didMove(toParent: self)
        translationBridgeHost = host
    }

    private func bindState() {
        observer.start { [weak self] in
            guard let self else { return }
            let desiredTab = self.appState.selectedTab.rawValue
            if self.selectedIndex != desiredTab {
                self.selectedIndex = desiredTab
                self.syncTabBarAppearanceForSelectedTab()
            }

            if self.appState.isSettingsPresented {
                self.presentSettingsIfNeeded()
            } else if let presented = self.presentedViewController as? UINavigationController,
                      presented.viewControllers.first is SettingsViewController {
                presented.dismiss(animated: true)
            }
        }
    }

    private func presentSettingsIfNeeded() {
        guard presentedViewController == nil else { return }
        let settingsVC = SettingsViewController(appState: appState)
        let nav = UINavigationController(rootViewController: settingsVC)
        nav.overrideUserInterfaceStyle = view.window?.traitCollection.userInterfaceStyle ?? .unspecified
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = false
        }
        nav.presentationController?.delegate = settingsVC
        present(nav, animated: true)
    }

    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        if let idx = viewControllers?.firstIndex(of: viewController) {
            syncTabBarAppearanceForSelectedTab(for: idx)
        }
        return true
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        if let tab = TersoTab(rawValue: selectedIndex) {
            appState.selectedTab = tab
        }
        syncTabBarAppearanceForSelectedTab()
    }
}
