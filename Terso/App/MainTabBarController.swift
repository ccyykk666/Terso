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
/// into the UIKit root hierarchy.
private struct SystemTranslationBridgeView: View {
    @Bindable var appState: AppState

    var body: some View {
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
    }
}

/// Native UIKit root `UITabBarController` managing three `UINavigationController` tabs,
/// modal Settings presentation, and the hidden Apple Translation framework bridge.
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

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        view.tintColor = TersoTheme.uiCobalt
        setupTabs()
        installSystemTranslationBridge()
        bindState()
    }

    private func setupTabs() {
        let translateIconName = UIImage(systemName: "translate") != nil ? "translate" : "character.bubble"

        let translateVC = TranslateViewController(appState: appState)
        let translateNav = UINavigationController(rootViewController: translateVC)
        translateNav.navigationBar.prefersLargeTitles = true
        translateNav.tabBarItem = UITabBarItem(
            title: "翻译",
            image: UIImage(systemName: translateIconName),
            tag: TersoTab.translate.rawValue
        )

        let conversationVC = ConversationViewController(appState: appState)
        let conversationNav = UINavigationController(rootViewController: conversationVC)
        conversationNav.navigationBar.prefersLargeTitles = false
        conversationNav.tabBarItem = UITabBarItem(
            title: "对话",
            image: UIImage(systemName: "bubble.left.and.bubble.right"),
            tag: TersoTab.conversation.rawValue
        )

        let phrasebookVC = PhrasebookViewController(appState: appState)
        let phrasebookNav = UINavigationController(rootViewController: phrasebookVC)
        phrasebookNav.navigationBar.prefersLargeTitles = true
        phrasebookNav.tabBarItem = UITabBarItem(
            title: "词句本",
            image: UIImage(systemName: "star"),
            tag: TersoTab.phrasebook.rawValue
        )

        viewControllers = [translateNav, conversationNav, phrasebookNav]
        selectedIndex = appState.selectedTab.rawValue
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
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = false
        }
        nav.presentationController?.delegate = settingsVC
        present(nav, animated: true)
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        if let tab = TersoTab(rawValue: selectedIndex) {
            appState.selectedTab = tab
        }
    }
}
